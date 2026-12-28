import Foundation
import MolIO
import MolCompute

// Clusters over SSH against the made-up server of SelfTest+FakeCluster.swift: host keys, submit → queued → running →
// finished → fetched, cancel, a new start, and what can go wrong, for Slurm, PBS Pro and Torque.
extension SelfTest {
    static func runClusters(check: (String, Bool, String) -> Void, err: (JSON) -> String, waterXYZ: String, dataDirectory: String?) async {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vv cluster-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        guard let fake = FakeCluster(root: root.appendingPathComponent("server")) else {
            print("  (clusters: no POSIX shell found, left out)")
            return
        }
        let sent = Collector()
        let writer = OutputWriter()
        writer.setSink { sent.add($0) }
        let engine = Engine(out: writer)
        let files = root.appendingPathComponent("VibeView")
        await engine.clusters.use(folder: files, transport: fake.transport)
        var id = 0
        func call(_ method: String, _ params: JSON = [:]) async -> JSON {
            id += 1
            let req: JSON = ["id": .number(Double(id)), "method": .string(method), "params": params]
            engine.handleLine(req.serialized())
            await engine.tracker.waitAll()
            return sent.all().reversed().lazy.compactMap { try? JSON.parse($0) }.first { $0["id"]?.intValue == id } ?? ["error": ["code": "internal", "message": "no response"]]
        }
        func code(_ r: JSON) -> String { r["error"]?["code"]?.stringValue ?? "" }
        func text(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .utf8)) ?? "" }
        func log(_ jobId: String) -> [String] {
            sent.all().compactMap { try? JSON.parse($0) }.filter { $0["event"]?.stringValue == "job.log" && $0["params"]?["jobId"]?.stringValue == jobId }
                .compactMap { $0["params"]?["line"]?.stringValue }
        }

        // Set up, with a key that is not known at first.
        do { try fake.install(.slurm) } catch { check("cluster fake server", false, "\(error)"); return }
        var cluster: [String: JSON] = ["name": "Test cluster", "host": "hpc", "user": "me", "port": 2222, "scheduler": "slurm", "folder": "~/vibeview",
                                       "partition": "short", "modules": ["orca": "orca/6.1"]]
        var bad: [String] = []
        for (k, v) in [("host", "-oProxyCommand=calc"), ("host", "a b"), ("user", "-x"), ("folder", "~/a;b"), ("folder", "/a/../b"), ("folder", "relative"), ("partition", "a b"),
                       ("wallTime", "soon"), ("name", " "), ("binPath", "$(x)")] {
            var c = cluster; c[k] = .string(v)
            let r = await call("cluster.save", ["cluster": .object(c)])
            if code(r) != "bad_request" { bad.append("\(k)=\(v)") }
        }
        check("cluster.save refuses what could change a command", bad.isEmpty, bad.joined(separator: ", "))
        let unknown = await call("cluster.test", ["cluster": .object(cluster)])
        let print1 = unknown["result"]?["hostKey"]?["fingerprint"]?.stringValue ?? ""
        check("cluster.test unknown host key", unknown["result"]?["code"]?.stringValue == "host_key_unknown" && print1.hasPrefix("SHA256:") && print1.count == 50
              && unknown["result"]?["ok"]?.boolValue == false, "\(print1) \(err(unknown))")
        let wrong = await call("cluster.acceptHostKey", ["fingerprint": "SHA256:something-else"])
        let still = await call("cluster.test", ["cluster": .object(cluster)])
        check("cluster host key only as shown", code(wrong) == "bad_request" && still["result"]?["ok"]?.boolValue == false, "")
        let accepted = await call("cluster.acceptHostKey", ["fingerprint": .string(print1)])
        check("cluster.acceptHostKey", accepted["result"]?["name"]?.stringValue == "[hpc]:2222"
              && text(files.appendingPathComponent("known_hosts")) == "[hpc]:2222 ssh-ed25519 \(FakeCluster.keys[0])\n", err(accepted))
        cluster["hostKeyNames"] = ["[hpc]:2222"]
        func steps(_ mode: String, _ c: [String: JSON]? = nil) async -> (ok: Bool, text: String, code: String, scheduler: String) {
            fake.mode(mode)
            let r = await call("cluster.test", ["cluster": .object(c ?? cluster)])
            fake.mode("")
            let s = r["result"]?["steps"]?.arrayValue ?? []
            return (r["result"]?["ok"]?.boolValue == true, s.map { ($0["ok"]?.boolValue == true ? "+" : "-") + ($0["text"]?.stringValue ?? "") }.joined(separator: " | "),
                    r["result"]?["code"]?.stringValue ?? "", r["result"]?["scheduler"]?.stringValue ?? "")
        }
        var t = await steps("greeting")
        check("cluster.test all well, also after a login script that prints", t.ok && t.scheduler == "slurm" && t.text.contains("slurm 23.11.4") && t.text.contains("/home/vibeview can be written"), t.text)
        t = await steps("noscheduler")
        check("cluster.test no scheduler", !t.ok && t.text.contains("-Neither sbatch nor qsub") && t.text.contains("+Logged in"), t.text)
        var pbs = cluster; pbs["scheduler"] = "pbspro"
        t = await steps("", pbs)
        check("cluster.test other scheduler", !t.ok && t.scheduler == "slurm" && t.text.contains("This cluster uses Slurm, not PBS"), t.text)
        t = await steps("refused")
        check("cluster.test login refused", t.code == "login_refused" && t.text.contains("never asks for a password"), t.text)
        t = await steps("unreachable")
        check("cluster.test unreachable", t.code == "unreachable", t.text)
        t = await steps("revoked")
        check("cluster.test revoked key", t.code == "host_key_changed" && t.text.contains("revoked"), t.text)

        let saved = await call("cluster.save", ["cluster": .object(cluster)])
        let cid = saved["result"]?["cluster"]?["id"]?.stringValue ?? ""
        check("cluster.save", cid.hasPrefix("k-"), err(saved))
        let twice = await call("cluster.save", ["cluster": .object(cluster)])
        check("cluster.save same name", code(twice) == "bad_request", err(twice))

        // A document whose name would be a command, and an input with everything a shell likes.
        let doc = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "water.xyz", "title": "water"])
        let docId = doc["result"]?["docId"]?.stringValue ?? ""
        let spec: JSON = ["program": "orca", "task": "optimizeAndFrequencies", "method": "B3LYP", "basis": "def2-SVP", "nprocs": 8, "memoryMB": 16000]
        var request: [String: JSON] = ["clusterId": .string(cid), "docId": .string(docId), "spec": spec]
        let prepared = await call("cluster.prepare", .object(request))
        let script = prepared["result"]?["script"]?.stringValue ?? ""
        check("cluster.prepare", ["#SBATCH --ntasks=8\n", "#SBATCH --mem=20000M\n", "#SBATCH --time=24:00:00\n", "#SBATCH --partition=short\n", "module load orca/6.1\n",
                                  "\"$(command -v orca)\" job.inp > job.out"].allSatisfy(script.contains) && !script.contains("--account") && !script.contains("{"),
              prepared["result"]?["warnings"]?.serialized() ?? err(prepared))
        var small = request; small["resources"] = ["cores": 4, "memoryMB": 1000]
        let warned = await call("cluster.prepare", .object(small))
        check("cluster.prepare warnings", warned["result"]?["warnings"]?.arrayValue?.count == 2, warned["result"]?["warnings"]?.serialized() ?? "")
        request["script"] = .string(script)
        let nasty = "! B3LYP def2-SVP\n# $(touch pwned) `touch pwned` 'VV_0' \"$HOME\" \\ é\n* xyz 0 1\nO 0 0 0\nH 0 0 0.96\nH 0 0.93 -0.24\n*\n"
        request["inputText"] = .string(nasty)

        func submit(_ mode: String = "", _ more: [String: JSON] = [:]) async -> JSON {
            fake.mode(mode)
            let r = await call("cluster.submit", .object(request.merging(more) { $1 }))
            fake.mode("")
            return r
        }
        func jobs() async -> [JSON] { await call("cluster.list")["result"]?["jobs"]?.arrayValue ?? [] }
        func poll(_ mode: String = "") async -> JSON {
            fake.mode(mode)
            let r = await call("cluster.poll", ["clusterId": .string(cid)])
            fake.mode("")
            return r
        }
        func state(_ r: JSON, _ jobId: String) -> String {
            let j = r["result"]?["jobs"]?.arrayValue?.first { $0["jobId"]?.stringValue == jobId }
            return (j?["state"]?.stringValue ?? "?") + "|" + (j?["reason"]?.stringValue ?? "")
        }

        // Nothing is sent when it can't be; nothing stays in the list or on this computer.
        var problems: [String] = []
        for (mode, want) in [("refused", "login_refused"), ("unreachable", "unreachable"), ("noscheduler", "no_scheduler"), ("full", "remote_write"), ("quota", "remote_write"), ("badpartition", "submit_refused")] {
            let r = await submit(mode)
            if code(r) != want { problems.append("\(mode): \(err(r))") }
        }
        let folders = (try? fm.contentsOfDirectory(atPath: CalcFolders.root.path)) ?? []
        let after = await jobs()
        check("cluster.submit refused", problems.isEmpty && after.isEmpty && fake.submitted == 0 && !folders.contains { $0.contains("orca") && $0.hasPrefix("water") }, "\(problems) \(after.count) \(folders)")
        fake.hostKey(1)
        let changed = await submit()
        fake.hostKey(0)
        check("cluster.submit changed host key", code(changed) == "host_key_changed" && fake.submitted == 0, err(changed))
        let asks = await submit("", ["inputText": .string(nasty.replacingOccurrences(of: "* xyz", with: "%method\n ProgExt \"/tmp/x\"\nend\n* xyz"))])
        check("cluster.submit input that starts a program", code(asks) == "needs_approval" && fake.submitted == 0, err(asks))

        // submit → queued → running → finished → fetched
        let s1 = await submit()
        let j1 = s1["result"]?["job"]
        let id1 = j1?["jobId"]?.stringValue ?? "", remoteFolder = fake.jobFolder(j1?["folder"]?.stringValue ?? "?")
        check("cluster.submit", j1?["remoteId"]?.stringValue == "4101" && j1?["state"]?.stringValue == "queued", err(s1))
        check("cluster: what was shown is what was sent", text(remoteFolder.appendingPathComponent("job.inp")) == nasty && text(remoteFolder.appendingPathComponent("job.sh")) == script
              && !fm.fileExists(atPath: remoteFolder.appendingPathComponent("pwned").path) && !fm.fileExists(atPath: fake.home.appendingPathComponent("pwned").path), "")
        var p = await poll()
        check("cluster.poll queued", state(p, id1) == "queued|other jobs come first (Priority)", state(p, id1) + err(p))
        let sample = dataDirectory.map { text(URL(fileURLWithPath: $0).appendingPathComponent("io/orca/water_optfreq.out")).replacingOccurrences(of: "\r\n", with: "\n") } ?? ""
        let output = sample.isEmpty ? (0..<9000).map { "line \($0)\n" }.joined() : sample
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let part = String(output.utf8.prefix(20_000)) ?? ""
        try? Data(part.utf8).write(to: remoteFolder.appendingPathComponent("job.out"))
        fake.job("4101", "RUNNING")
        p = await poll()
        let whole = part.split(separator: "\n", omittingEmptySubsequences: false).count - 1
        check("cluster.poll running with its output", state(p, id1) == "running|" && log(id1) == Array(lines.prefix(whole)), "\(log(id1).count) lines \(err(p))")
        let quiet = await poll()
        check("cluster.poll nothing new", state(quiet, id1) == "running|" && log(id1).count == whole, "\(log(id1).count)")
        let broken = await poll("lost-mid")
        let down = await poll("slurmdown")
        check("cluster.poll trouble changes nothing", code(broken) == "connection_lost" && state(down, id1) == "running|" && down["result"]?["trouble"]?.stringValue?.contains("Unable to contact") == true,
              "\(err(broken)) \(down["result"]?["trouble"]?.stringValue ?? "")")

        // A new start of VibeView: the job is listed and asked about again.
        await engine.clusters.use(folder: files, transport: fake.transport)
        let again = await jobs()
        check("cluster jobs survive a new start", again.count == 1 && again[0]["state"]?.stringValue == "running" && again[0]["remoteId"]?.stringValue == "4101", "\(again.count)")
        try? Data(output.utf8).write(to: remoteFolder.appendingPathComponent("job.out"))
        fake.job("4101", "COMPLETED", gone: true)   // squeue has forgotten it, sacct has not
        p = await poll()
        check("cluster.poll finished", state(p, id1) == "finished|" && log(id1).last == lines.dropLast().last, state(p, id1) + err(p))
        fake.mode("lost-mid")
        let half = await call("cluster.fetch", ["jobId": .string(id1)])
        fake.mode("")
        let local = URL(fileURLWithPath: j1?["directory"]?.stringValue ?? "/none")
        let names = ((try? fm.contentsOfDirectory(atPath: local.path)) ?? []).sorted()
        check("cluster.fetch broken off leaves no half file", code(half) == "connection_lost" && names == ["job.inp", "job.sh"], "\(names) \(err(half))")
        try? Data([0, 255, 10, 13, 64, 64]).write(to: remoteFolder.appendingPathComponent("job.hess.tmp"))   // not asked for
        let f = await call("cluster.fetch", ["jobId": .string(id1)])
        let docs = f["result"]?["summary"]
        check("cluster.fetch", text(local.appendingPathComponent("job.out")) == output && f["result"]?["files"]?.arrayValue?.compactMap(\.stringValue).contains("job.out") == true
              && !fm.fileExists(atPath: local.appendingPathComponent("job.hess.tmp").path), "\(f["result"]?["files"]?.serialized() ?? "") \(err(f))")
        if !sample.isEmpty {
            check("cluster.fetch opens the result", f["result"]?["ok"]?.boolValue == true && docs?["atomCount"]?.intValue == 3 && (docs?["modeCount"]?.intValue ?? 0) > 0, docs?["title"]?.stringValue ?? "")
        }

        // The folder: chosen by the user, never with anything overwritten in it.
        let mine = fake.home.appendingPathComponent("project/water"), list = fake.home.appendingPathComponent("project")
        try? fm.createDirectory(at: mine, withIntermediateDirectories: true)
        for n in ["B2", "B10", "a b", ".hidden"] { try? fm.createDirectory(at: list.appendingPathComponent(n), withIntermediateDirectories: true) }
        try? Data("x".utf8).write(to: list.appendingPathComponent("file.txt"))
        let b1 = await call("cluster.browse", ["clusterId": .string(cid), "path": "~/project"])["result"]
        let at = b1?["path"]?.stringValue ?? ""
        check("cluster.browse", b1?["folders"]?.arrayValue?.compactMap(\.stringValue) == ["B2", "B10", "water"] && b1?["left"]?.intValue == 1 && at == "~/project" && b1?["parent"]?.stringValue == "~"
              && b1?["writable"]?.boolValue == true && b1?["more"]?.boolValue == false && b1?["places"]?.arrayValue?.first?.stringValue == "~", b1?.serialized() ?? "")
        let b2 = await call("cluster.browse", ["clusterId": .string(cid), "path": .string(at + "/water")])
        let b3 = await call("cluster.browse", ["clusterId": .string(cid), "path": "~/nowhere"]), b4 = await call("cluster.browse", ["clusterId": .string(cid), "path": "~/$(x)"])
        let b5 = await call("cluster.browse", ["clusterId": .string(cid), "path": "/usr"]), b6 = await call("cluster.browse", ["clusterId": .string(cid), "path": "/"]), b7 = await call("cluster.browse", ["clusterId": .string(cid)])
        check("cluster.browse outside the home folder", b5["result"]?["path"]?.stringValue == "/usr" && b5["result"]?["parent"]?.stringValue == "/" && b5["result"]?["folders"]?.arrayValue?.contains("bin") == true
              && b6["result"]?["path"]?.stringValue == "/" && b6["result"]?["parent"]?.stringValue == nil && b7["result"]?["path"]?.stringValue == "~", "\(b5.serialized()) \(b6.serialized())")
        check("cluster.browse an empty folder, a missing one, a command", b2["result"]?["folders"]?.arrayValue?.isEmpty == true && code(b3) == "remote_folder" && code(b4) == "bad_request", "\(err(b2)) \(err(b3)) \(err(b4))")
        let suggested = await call("cluster.prepare", .object(request))["result"]?["folder"]?.stringValue ?? ""
        let wantedFolder = await call("cluster.prepare", .object(request.merging(["folder": "~/project/water/"]) { $1 }))["result"]?["folder"]?.stringValue ?? ""
        check("cluster.prepare folder", suggested.hasPrefix("~/vibeview/water-orca-") && wantedFolder == "~/project/water", "\(suggested) \(wantedFolder)")
        try? Data("mine".utf8).write(to: mine.appendingPathComponent("notes.txt"))
        let before = fake.submitted
        var bads: [String] = []
        for f in ["water", "/", "/a/../b", "~/a b", "~/$(x)", "~/a;b"] where code(await submit("", ["folder": .string(f)])) != "bad_request" { bads.append(f) }
        for m in ["quota", "badpartition"] { _ = await submit(m, ["folder": "~/project/water"]); _ = await submit(m, ["folder": "~/project/new"]) }
        let left = ((try? fm.contentsOfDirectory(atPath: mine.path)) ?? []).sorted()
        check("cluster.submit refused leaves the chosen folder as it was", bads.isEmpty && fake.submitted == before && left == ["notes.txt"] && !fm.fileExists(atPath: list.appendingPathComponent("new").path), "\(bads) \(left)")
        let own = await submit("", ["folder": "~/project/water/"])
        let ownJob = own["result"]?["job"], ownId = ownJob?["jobId"]?.stringValue ?? ""
        check("cluster.submit into a chosen folder", ownJob?["folder"]?.stringValue == "~/project/water" && text(mine.appendingPathComponent("job.inp")) == nasty && text(mine.appendingPathComponent("notes.txt")) == "mine", err(own))
        let second = await submit("", ["folder": "~/project/water"])
        try? Data("0\n".utf8).write(to: mine.appendingPathComponent("vibeview.exit"))
        try? Data(output.utf8).write(to: mine.appendingPathComponent("job.out"))
        fake.job(ownJob?["remoteId"]?.stringValue ?? "", "COMPLETED")
        p = await poll()
        let third = await submit("", ["folder": "~/project/water"])
        let got = await call("cluster.fetch", ["jobId": .string(ownId)])
        check("cluster.submit never overwrites", code(second) == "bad_request" && code(third) == "remote_exists" && fake.submitted == before + 1 && text(mine.appendingPathComponent("job.out")) == output, "\(err(second)) \(err(third))")
        check("cluster.fetch from a chosen folder", state(p, ownId) == "finished|" && text(URL(fileURLWithPath: ownJob?["directory"]?.stringValue ?? "/none").appendingPathComponent("job.out")) == output, state(p, ownId) + err(got))
        // The connection breaks before the job arrives in a folder with an older job: that job's files aren't taken for it.
        let ghost = await submit("lost-before", ["folder": "~/project/water"])["result"]?["job"]?["jobId"]?.stringValue ?? "?"
        let deep = await submit("lost-before", ["folder": "~/not/there/yet"])["result"]?["job"]?["jobId"]?.stringValue ?? "?"
        _ = await poll(); p = await poll()
        let ghostNumber = p["result"]?["jobs"]?.arrayValue?.first { $0["jobId"]?.stringValue == ghost }?["remoteId"]?.stringValue
        check("cluster.poll an older job in the folder", state(p, ghost).hasPrefix("unconfirmed") && ghostNumber == nil && log(ghost).isEmpty && state(p, deep).hasPrefix("failed|it never reached"), state(p, ghost) + " " + state(p, deep))
        _ = await call("cluster.forget", ["jobId": .string(ghost)])

        // Cancelled, stopped by the queue, vanished
        func started() async -> (id: String, number: String, folder: URL) {
            let j = await submit()["result"]?["job"]
            return (j?["jobId"]?.stringValue ?? "", j?["remoteId"]?.stringValue ?? "", fake.jobFolder(j?["folder"]?.stringValue ?? "?"))
        }
        let a = await started()
        let c1 = await call("cluster.cancel", ["jobId": .string(a.id)])
        p = await poll()
        check("cluster.cancel", c1["result"]?["job"]?["cancelAsked"]?.boolValue == true && fake.state(a.number) == "CANCELLED" && state(p, a.id) == "cancelled|", state(p, a.id) + err(c1))
        let c2 = await call("cluster.cancel", ["jobId": .string(a.id)])
        check("cluster.cancel an ended job", code(c2) == "bad_request", err(c2))
        let w = await started(), m = await started(), g = await started(), e = await started()
        fake.job(w.number, "TIMEOUT", gone: true); fake.job(m.number, "OOMSTEP", gone: true); fake.forget(g.number); fake.forget(e.number)
        try? "3\n".write(to: e.folder.appendingPathComponent("vibeview.exit"), atomically: true, encoding: .utf8)
        let logins = fake.logins
        p = await poll()
        check("cluster.poll asks about all jobs in one connection", fake.logins == logins + 1, "\(fake.logins - logins)")
        check("cluster.poll wall time and memory", state(p, w.id) == "failed|stopped at its wall time" && state(p, m.id) == "failed|stopped because it used more memory than it asked for",
              state(p, w.id) + " " + state(p, m.id))
        check("cluster.poll forgotten by the queue", state(p, g.id).hasPrefix("queued") && state(p, e.id) == "failed|ended with exit code 3", state(p, g.id) + " " + state(p, e.id))
        p = await poll()
        check("cluster.poll vanished", state(p, g.id).hasPrefix("lost|the queue has forgotten it"), state(p, g.id))

        // The connection breaks while a job is sent: found again, or reported as never arrived; never sent twice.
        let n0 = fake.submitted
        let l1 = await submit("lost-after"), l2 = await submit("lost-before"), l3 = await submit("lost-half")
        func jid(_ r: JSON) -> String { r["result"]?["job"]?["jobId"]?.stringValue ?? "?" }
        check("cluster.submit connection lost", [l1, l2, l3].allSatisfy { $0["result"]?["job"]?["state"]?.stringValue == "unconfirmed" } && fake.submitted == n0 + 1, "\(fake.submitted - n0) \(err(l1))")
        p = await poll()
        let found = state(p, jid(l1)), first = state(p, jid(l2))
        p = await poll()
        check("cluster.poll finds out what became of it", found == "queued|" && first.hasPrefix("unconfirmed") && state(p, jid(l2)).hasPrefix("failed|it never reached") && state(p, jid(l3)).hasPrefix("failed|it never reached")
              && fake.submitted == n0 + 1, "\(found) \(state(p, jid(l2)))")
        let busy = await call("cluster.delete", ["clusterId": .string(cid)])
        _ = await call("cluster.forget", ["jobId": .string(jid(l1))])
        let gone = await call("cluster.delete", ["clusterId": .string(cid)])
        check("cluster.delete", code(busy) == "bad_request" && gone["result"] != nil && text(files.appendingPathComponent("known_hosts")).isEmpty, err(gone))

        // PBS Pro and Torque
        for flavour in [ClusterScheduler.pbspro, .torque] {
            do { try fake.install(flavour) } catch { check("cluster fake \(flavour.rawValue)", false, "\(error)"); continue }
            let server = "4", pro = flavour == .pbspro
            cluster["scheduler"] = .string(flavour.rawValue)
            let u = await call("cluster.test", ["cluster": .object(cluster)])
            _ = await call("cluster.acceptHostKey", ["fingerprint": u["result"]?["hostKey"]?["fingerprint"] ?? ""])
            t = await steps("")
            let id = await call("cluster.save", ["cluster": .object(cluster)])["result"]?["cluster"]?["id"]?.stringValue ?? ""
            request["clusterId"] = .string(id); request["script"] = nil
            let pre = await call("cluster.prepare", .object(request))
            request["script"] = pre["result"]?["script"]
            let made = pre["result"]?["script"]?.stringValue ?? ""
            check("cluster \(flavour.rawValue) test and script", t.ok && t.scheduler == flavour.rawValue
                  && made.contains(pro ? "#PBS -l select=1:ncpus=8:mpiprocs=8:mem=20000mb\n" : "#PBS -l nodes=1:ppn=8\n#PBS -l mem=20000mb\n") && made.contains("#PBS -q short\n"), t.text)
            func ask() async -> JSON { await call("cluster.poll", ["clusterId": .string(id)]) }
            let x = await started(), y = await started(), z = await started(), v = await started()
            check("cluster \(flavour.rawValue) submit", x.number.hasPrefix(server) && x.number.hasSuffix(".pbs01.example.org"), x.number)
            p = await ask()
            let queued = state(p, x.id)
            fake.job(x.number, "R", reason: "Job run at Mon"); fake.job(y.number, "R")
            p = await ask()
            let running = state(p, x.id)
            fake.job(x.number, pro ? "F" : "C", exit: "0"); fake.job(z.number, pro ? "F" : "C", exit: pro ? "-29" : "-11")
            let stop = await call("cluster.cancel", ["jobId": .string(y.id)])
            fake.forget(v.number)
            _ = await ask()
            p = await ask()
            check("cluster \(flavour.rawValue) queued, running, finished", queued == "queued|Not Running: Insufficient amount of resource: ncpus" && running == "running|" && state(p, x.id) == "finished|",
                  "\(queued) \(running) \(state(p, x.id))")
            check("cluster \(flavour.rawValue) cancelled, wall time, vanished", state(p, y.id) == "cancelled|" && state(p, z.id) == "failed|stopped at its wall time" && state(p, v.id).hasPrefix("lost|"),
                  "\(state(p, y.id)) \(state(p, z.id)) \(state(p, v.id)) \(err(stop))")
            _ = await call("cluster.delete", ["clusterId": .string(id)])
        }
    }
}
