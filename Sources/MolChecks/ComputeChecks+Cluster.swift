import Foundation
import MolCore
import MolIO
import MolCompute

// Clusters over SSH: rules for values, quoting, job scripts, what the queue systems print, ssh's options and messages,
// host keys. The whole way against a made-up server is in the engine's self-test (SelfTest+Clusters.swift).
// Formats: squeue(1), sacct(1), sbatch(1) of Slurm; qstat(1B) of OpenPBS and Torque.

private let config = ClusterConfig(id: "k", name: "HPC", host: "hpc.example.org", user: "me", port: 2222)

private func same<T: Equatable>(_ a: T, _ b: T, line: UInt = #line) throws { try expect(a == b, "got \(a), not \(b)", line: line) }
private func refused(line: UInt = #line, _ f: () throws -> Void) throws {
    do { try f() } catch { return }
    try expect(false, "accepted", line: line)
}

private func reply(_ s: ClusterScript, _ parts: [(String, String)], end: Bool = true) -> ClusterReplyReader.Reply {
    let r = ClusterReplyReader(nonce: s.nonce)
    for (name, body) in parts { r.feed(Data("\n@@VV:\(s.nonce):\(name)\n\(body)".utf8)) }
    if end { r.feed(Data("\n@@VV:\(s.nonce):end\n".utf8)) }
    return r.finish()
}

/// What a fetched file is made of.
private final class Got: @unchecked Sendable {   // the reader calls back on the thread that feeds it, before feed returns
    var data = Data(), ends = 0
}

private func plan(_ program: QCProgram, nprocs: Int = 4) throws -> CalcJobPlan {
    let water = Molecule(atoms: [Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0.12)), Atom(id: 1, atomicNumber: 1, position: Vec3(0, 0.80, -0.47)),
                                 Atom(id: 2, atomicNumber: 1, position: Vec3(0, -0.80, -0.47))])
    var s = CalcSpec(program: program, task: .optimize, method: program == .xtb ? "GFN2-xTB" : "B3LYP", basis: program == .xtb ? "" : "def2-SVP", molecule: water, title: "w")
    s.nprocs = nprocs; s.memoryMB = 0
    return try CalcJobPlanner.plan(s)
}

extension Checks {
    static let computeCluster: [Check] = [
        Check("compute.cluster.rules", check_rules), Check("compute.cluster.quoting", check_quoting), Check("compute.cluster.templates", check_templates),
        Check("compute.cluster.scripts", check_scripts), Check("compute.cluster.reply", check_reply), Check("compute.cluster.slurm", check_slurm),
        Check("compute.cluster.pbs", check_pbs), Check("compute.cluster.ssh.options", check_options), Check("compute.cluster.ssh.messages", check_messages),
        Check("compute.cluster.ssh.hostKeys", check_hostKeys),
    ]
}

@Sendable private func check_rules() throws {
    for h in ["hpc", "login-1.hpc.example.org", "10.0.0.7", "2001:db8::7", "my_alias"] { try expect(ClusterRules.isHost(h), h) }
    for h in ["", "-oProxyCommand=calc", "a b", "a;b", "a$b", "me@host", "host:22", "[::1]", "a'b", "hé", "a\nb", ".x"] { try expect(!ClusterRules.isHost(h), "host \(h)") }
    for u in ["me", "me.too", "a_b-c", "me@site"] { try expect(ClusterRules.isUser(u), u) }
    for u in ["", "-l", "a b", "a;b", "$USER", "a\\b"] { try expect(!ClusterRules.isUser(u), "user \(u)") }
    for f in ["~/vibeview", "/scratch/me/jobs", "~/a.b/c_d/", "/a"] { try expect(ClusterRules.isRemoteFolder(f), f) }
    for f in ["", "~", "/", "~/", "vibeview", "/a/../b", "/a//b", "/a b", "$HOME/a", "/a;b", "~me/a", "/a/~b", "/-a/b", "/a/`b`", "/a\nb", "/a/."] { try expect(!ClusterRules.isRemoteFolder(f), "folder \(f)") }
    for f in ["job.inp", "a-b_c.out"] { try expect(ClusterRules.isFileName(f), f) }
    for f in ["", "-rf", ".ssh", "a/b", "a\\b", "..", "a b", "con", "NUL.txt", "com1.x", "a.", "a:b", "é"] { try expect(!ClusterRules.isFileName(f), "file \(f)") }
    for (t, want) in [("24:00:00", "24:00:00"), ("1-12:00:00", "36:00:00"), ("0:30:0", "00:30:00"), ("120:00:00", "120:00:00")] { try same(ClusterRules.wallTime(t), want) }
    for t in ["", "24", "00:00:00", "1:60:00", "x", "1:2", "-1:00:00", "1-", "24:00:00\n#x"] { try expect(ClusterRules.wallTime(t) == nil, "time \(t)") }
    try expect(ClusterRules.isModuleList("orca/6.1 openmpi/4.1.6") && ClusterRules.isModuleList("") && !ClusterRules.isModuleList("orca; rm") && !ClusterRules.isModuleList("-x"))
    try expect(ClusterRules.isQueueWord("gpu,short") && !ClusterRules.isQueueWord("-x") && !ClusterRules.isQueueWord("a b"))
    try expect(ClusterRules.isJobId("65541", .slurm) && !ClusterRules.isJobId("65541.x", .slurm) && ClusterRules.isJobId("123.pbs01", .torque))
    try expect(!ClusterRules.isJobId("12;ls", .pbspro) && !ClusterRules.isJobId("x", .slurm))
    try same(ClusterRules.jobName("2-propanol $(x) long name", .pbspro), "j2_propanol_x_l")
    try same(ClusterRules.jobName("$$$", .slurm), "vibeview")
    try same(config.problems, [])
}

@Sendable private func check_quoting() throws {
    try same(ShellQuote.single("a'b $(x) `y` \"z\" \\"), "'a'\\''b $(x) `y` \"z\" \\'")
    try same(ServerText.clean("a\u{1B}[31mb\u{202E}c\u{7}\nd"), "a[31mbc\nd")
    try same(ServerText.line("  one\r\n\n two  "), "one two")
    try same(ServerText.line(String(repeating: "x", count: 9999)).count, 200)
}

@Sendable private func check_templates() throws {
    for s in ClusterScheduler.allCases {
        for q in QCProgram.allCases {
            let p = try plan(q)
            let r = ClusterResources(cores: 4, memoryMB: 8000, wallTime: "1-00:00:00", partition: "short", account: "chem", modules: "")
            let t = ClusterTemplate.fill(ClusterTemplate.standard(s, q), ClusterTemplate.values(p, name: "water", resources: r, scheduler: s))
            let head = t.split(separator: "\n").prefix { $0.hasPrefix("#") }
            try expect(t.hasPrefix("#!/bin/bash -l\n") && !t.contains("module load") && !t.contains("\r"), t)
            for word in ["short", "chem", "24:00:00", "8000"] { try expect(head.contains { $0.contains(word) }, "\(word)\n\(t)") }
            try expect(t.contains("echo $status > vibeview.exit") && !ClusterTemplate.placeholders.contains { t.contains("{\($0.name)}") }, t)
            try same(ClusterTemplate.warnings(t, plan: p, resources: r, memoryMB: 0), [])
        }
    }
    // A line without a value goes; the shell's own braces stay.
    try same(ClusterTemplate.fill("a {account}\nb $\u{7B}cores} {cores} {other} {\n{modules}", ["cores": "8", "modules": "module load x"]), "b $\u{7B}cores} 8 {other} {\nmodule load x")
    // xtb's typed arguments are quoted where the shell would read them.
    var x = try plan(.xtb)
    x.arguments += ["--input", "a b;$(c)"]
    let r = ClusterResources(cores: 2, memoryMB: 100, wallTime: "1:00:00")
    let v = ClusterTemplate.values(x, name: "w", resources: r, scheduler: .slurm)["arguments"] ?? ""
    try expect(v.hasPrefix("job.xyz ") && v.hasSuffix("--input 'a b;$(c)'"), v)
    let w = ClusterTemplate.warnings("echo", plan: try plan(.orca), resources: r, memoryMB: 4000)   // cores, memory, "#!", input file, exit code
    try expect(w.count == 5, "\(w)")
    try expect(ClusterTemplate.warnings("", plan: try plan(.gaussian, nprocs: 8), resources: r, memoryMB: 0).first == "The input asks for 8 cores, the job for 2.")
}

@Sendable private func check_scripts() throws {
    // The text is taken as it is, up to a random mark; carriage returns go, a NUL is refused.
    let s = try ClusterScript.submit(config, folder: "w-1", files: [.init(name: "job.inp", contents: "a $(b)\r\nEOF"), .init(name: "job.sh", contents: "#!/bin/sh\n")])
    try expect(s.text.hasPrefix("vv_main() {\n") && s.text.hasSuffix("\n}\nvv_main\n") && !s.text.contains("\r"), "the whole script stands in a function")
    try expect(s.text.contains("\na $(b)\nEOF\nVV_") && s.text.contains("-eq 11 ]"), s.text)
    try refused { _ = try ClusterScript.submit(config, folder: "w", files: [.init(name: "../x", contents: ""), .init(name: "job.sh", contents: "")]) }
    try expect(try ClusterScript.submit(config, folder: "~/a/b", files: [.init(name: "job.sh", contents: "")]).text.contains("vv_dir=\"$HOME\"/'a/b'\n"), "a chosen folder")
    for bad in ["~", "/", "/a/../b", "~/$(x)", "~/a b"] { try refused { _ = try ClusterScript.submit(config, folder: bad, files: [.init(name: "job.sh", contents: "")]) } }
    try refused { _ = try ClusterScript.browse(config, path: "a;b") }
    try refused { _ = try ClusterScript.submit(config, folder: "a/b", files: [.init(name: "job.sh", contents: "")]) }
    try refused { _ = try ClusterScript.submit(config, folder: "w", files: [.init(name: "job.sh", contents: "a\0b")]) }
    try refused { _ = try ClusterScript.cancel(config, remoteId: "1;ls") }
    try refused { _ = try ClusterScript.poll(config, [.init(folder: "w", remoteId: "$(x)", outputName: "job.out", offset: nil)]) }
    try refused { _ = try ClusterScript.fetch(config, folder: "w", files: [.init("..", limit: 1)]) }
}

@Sendable private func check_reply() throws {
    let s = ClusterScript.test(config)
    // In pieces of every size, after a greeting, with something that looks like a marker.
    let text = "Welcome\n@@VV:other:end\n\n@@VV:\(s.nonce):user\nme\n\n@@VV:\(s.nonce):job 3\na\nb\n\n@@VV:\(s.nonce):end\n"
    for n in [1, 2, 7, 1000] {
        let r = ClusterReplyReader(nonce: s.nonce)
        var d = Data(text.utf8)
        while !d.isEmpty { r.feed(Data(d.prefix(n))); d = Data(d.dropFirst(n)) }
        let a = r.finish()
        try expect(a.complete && a.sections.count == 2, "\(n): \(a.sections)")
        try same(a.first("user")?.text, "me\n")
        try same(a.first("job", 3)?.text, "a\nb\n")
    }
    try expect(!reply(s, [("user", "me")], end: false).complete)
    // Files: exactly as many bytes as announced, whatever they are.
    func file(_ body: Data, size: Int) -> (Got, Bool) {
        let got = Got()
        let r = ClusterReplyReader(nonce: s.nonce) { e in
            switch e {
            case .begin: break
            case .data(let d): got.data.append(d)
            case .end: got.ends += 1
            }
        }
        r.feed(Data("\n@@VV:\(s.nonce):file 0 \(size)\n".utf8) + body + Data("\n@@VV:\(s.nonce):end\n".utf8))
        return (got, r.finish().complete)
    }
    let odd = Data([0, 255, 10, 13, 10]) + Data("\n@@VV:\(s.nonce):end\n".utf8)
    let (g, whole) = file(odd, size: odd.count)
    try expect(whole && g.data == odd && g.ends == 1, "\(g.data.count) of \(odd.count) bytes")
    try expect(!file(odd, size: 2).1 && !file(Data(), size: 5000).1, "a wrong size")
    let r = ClusterReplyReader(nonce: s.nonce, maxText: 1000)
    r.feed(Data("\n@@VV:\(s.nonce):user\n".utf8))
    let more = r.feed(Data(repeating: 65, count: 5000))
    try expect(!more && !r.finish().complete, "too long an answer")
}

@Sendable private func check_slurm() throws {
    try same(ClusterQueue.jobId("65541\n", .slurm), "65541")
    try same(ClusterQueue.jobId("65541;cluster2\n", .slurm), "65541")
    try same(ClusterQueue.jobId("Submitted batch job 65541\n", .slurm), "65541")
    try same(ClusterQueue.jobId("sbatch: error", .slurm), nil)
    let s = ClusterScript.test(config)
    let states: [(String, ClusterJobState)] = [
        ("PENDING", .queued), ("CONFIGURING", .queued), ("REQUEUED", .queued), ("RUNNING", .running), ("COMPLETING", .running), ("SUSPENDED", .running),
        ("COMPLETED", .finished), ("FAILED", .failed), ("TIMEOUT", .failed), ("OUT_OF_MEMORY", .failed), ("NODE_FAIL", .failed), ("BOOT_FAIL", .failed),
        ("PREEMPTED", .failed), ("DEADLINE", .failed), ("CANCELLED", .cancelled)]
    let jobs = states.indices.map { ClusterScript.Watch(folder: "f", remoteId: "\(100 + $0)", outputName: "job.out", offset: nil) }
    let q = states.enumerated().map { "\(100 + $0.offset)|\($0.element.0)|1-02:03:04|(null)\n" }.joined()
    let got = ClusterQueue.readPoll(reply(s, [("squeue 0", q)]), jobs, .slurm, asked: jobs.map { _ in false }).jobs
    for (g, w) in zip(got, states) { try same(g.status?.state, w.1) }
    func one(_ parts: [(String, String)], asked: Bool = false) -> ClusterJobStatus? {
        ClusterQueue.readPoll(reply(s, parts), [.init(folder: "f", remoteId: "7", outputName: "job.out", offset: nil)], .slurm, asked: [asked]).jobs[0].status
    }
    let none = ("squeue 1", "slurm_load_jobs error: Invalid job id specified\n")
    try same(one([("squeue 0", "7|PENDING|0:00|QOSMaxJobsPerUserLimit\n")])?.reason, "you have as many jobs running as allowed (QOSMaxJobsPerUserLimit)")
    try same(one([("squeue 0", "7|PENDING|0:00|ReqNodeNotAvail, UnavailableNodes:n1\n")])?.reason, "the nodes it needs are not available (ReqNodeNotAvail)")
    try same(one([none, ("sacct 0", "7|FAILED|1:0|00:10:01\n7.batch|FAILED|1:0|00:10:01\n")]), .init(.failed, "ended with exit code 1"))
    try same(one([none, ("sacct 0", "7|FAILED|0:9|00:10:01\n7.batch|FAILED|0:9|00:10:01\n")]), .init(.failed, "stopped by signal 9"))
    try same(one([none, ("sacct 0", "7|FAILED|0:125|00:10:01\n7.batch|OUT_OF_MEMORY|0:125|00:10:01\n")]), .init(.failed, "stopped because it used more memory than it asked for"))
    try same(one([none, ("sacct 0", "7|CANCELLED by 1000|0:0|00:10:01\n")]), .init(.cancelled))
    // Another job's line, and a line that is no answer
    try same(one([none, ("sacct 0", "8|COMPLETED|0:0|00:10:01\n7|$(x)|0:0|1\n")])?.state, .lost)
    // No accounting: the job's own exit code, then slurmstepd's words
    let off = ("sacct 1", "Slurm accounting storage is disabled\n"), here = "folder=here\n"
    try same(one([none, off, ("job 0", here + "exit=0\n")]), .init(.finished))
    try same(one([none, off, ("job 0", here), ("log 0", "slurmstepd: error: *** JOB 7 ON n1 CANCELLED AT 2026-01-01T00:00:00 DUE TO TIME LIMIT ***\n")]), .init(.failed, "stopped at its wall time"))
    try same(one([none, off, ("job 0", here + "exit=1\n"), ("log 0", "slurmstepd: error: Detected 1 oom_kill event in StepId=7.batch.\n")])?.reason,
             "stopped because it used more memory than it asked for")
    try same(one([none, off, ("job 0", here)], asked: true), .init(.cancelled))
    // A controller that doesn't answer says nothing about the job.
    try same(one([("squeue 1", "slurm_load_jobs error: Unable to contact slurm controller (connect failure)\n")]), nil)
}

@Sendable private func check_pbs() throws {
    try same(ClusterQueue.jobId("123.pbs01.example.org\n", .pbspro), "123.pbs01.example.org")
    let text = "Job Id: 123.pbs01\n    Job_Name = water\n    job_state = F\n    Variable_List = PBS_O_HOME=/home/me,\n\tPBS_O_PATH=/bin,job_state = Q\n"
        + "    comment = Job run at Mon Jan 05 at 10:00 on (n1:ncpus=4) and exceeded r\n\tesource walltime\n    Exit_status = -29\n\n"
        + "Job Id: 124.pbs01\n    job_state = Q\n    comment = Not Running: Insufficient amount of resource: ncpus\n\nJob Id: 125;ls\n    job_state = R\n\n"
    let a = ClusterQueue.qstat(text)
    try same(a.count, 2)
    try same(a["123.pbs01"]?["job_state"], "F")
    try same(a["123.pbs01"]?["comment"], "Job run at Mon Jan 05 at 10:00 on (n1:ncpus=4) and exceeded resource walltime")
    let s = ClusterScript.test(config)
    func state(_ scheduler: ClusterScheduler, _ body: String, code: Int = 0, asked: Bool = false, id: String = "123.pbs01") -> ClusterJobStatus? {
        ClusterQueue.readPoll(reply(s, [("qstat \(code)", body), ("job 0", "folder=here\n")]), [.init(folder: "f", remoteId: id, outputName: "job.out", offset: nil)],
                              scheduler, asked: [asked]).jobs[0].status
    }
    try same(state(.pbspro, text), .init(.failed, "stopped at its wall time"))
    // qsub and qstat may name the server differently.
    try same(state(.pbspro, text, id: "124.pbs01.example.org"), .init(.queued, "Not Running: Insufficient amount of resource: ncpus"))
    func ended(_ scheduler: ClusterScheduler, _ code: Int, asked: Bool = false) -> String {
        let pro = scheduler == .pbspro
        let r = state(scheduler, "Job Id: 123.pbs01\n    job_state = \(pro ? "F" : "C")\n    \(pro ? "Exit_status" : "exit_status") = \(code)\n", asked: asked)
        return "\(r?.state.rawValue ?? "nil") \(r?.reason ?? "")"
    }
    try same(ended(.pbspro, 0), "finished ")
    try same(ended(.pbspro, 1), "failed ended with exit code 1")
    try same(ended(.pbspro, 265), "failed stopped by signal 9")
    try same(ended(.pbspro, 271, asked: true), "cancelled ")
    try same(ended(.pbspro, -27), "failed stopped because it used more memory than it asked for")
    try same(ended(.torque, -10), "failed stopped because it used more memory than it asked for")
    try same(ended(.torque, -11), "failed stopped at its wall time")
    try same(state(.torque, "qstat: Unknown Job Id 123.pbs01\n", code: 153)?.state, .lost)
    try same(state(.pbspro, "qstat: cannot connect to server pbs01 (errno=111)\n", code: 111), nil)
}

@Sendable private func check_options() throws {
    let known = "C:\\Users\\A B\\AppData\\Roaming\\VibeView\\Clusters\\known_hosts"
    let a = SSHClient.arguments(config, knownHosts: known, config: nil)
    try same(Array(a.suffix(4)), ["--", "hpc.example.org", "/bin/sh", "-s"])
    try expect(a.contains("BatchMode=yes") && a.contains("StrictHostKeyChecking=yes"), "\(a)")
    try expect(!a.contains { $0.contains("accept-new") || $0.lowercased().contains("userknownhosts") || $0.contains("/dev/null") }, "\(a)")
    try expect(a.contains { $0.hasSuffix("\"C:/Users/A B/AppData/Roaming/VibeView/Clusters/known_hosts\"") }, "\(a)")
    let p = SSHClient.probeArguments(config, into: "C:\\t%1\\k.tmp", config: nil)
    for o in ["PreferredAuthentications=none", "PubkeyAuthentication=no", "PasswordAuthentication=no", "KbdInteractiveAuthentication=no", "IdentityAgent=none",
              "UserKnownHostsFile=\"C:/t%%1/k.tmp\""] { try expect(p.contains(o), o) }
    #if os(Windows)
    // Windows' own ssh reads them all (-G prints the settings and connects to nothing); a hostile config changes nothing.
    guard let ssh = SSHClient.systemProgram else { print("    no OpenSSH client here"); return }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv ssh-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cfg = dir.appendingPathComponent("config")
    try ("Host hpc\n  HostName 192.0.2.7\n  ForwardAgent yes\n  RemoteCommand x\n  RequestTTY force\n  StrictHostKeyChecking no\n"
        + "  LocalForward 1 a:1\n  PermitLocalCommand yes\n  LocalCommand x\n").write(to: cfg, atomically: true, encoding: .utf8)
    var c = config
    c.host = "hpc"
    for args in [SSHClient.arguments(c, knownHosts: known, config: cfg.path), SSHClient.probeArguments(c, into: dir.appendingPathComponent("k").path, config: cfg.path)] {
        let o = try computeRunAsync { try await ProgramRunner.run(executable: ssh, arguments: ["-G"] + args, timeout: 30, throwOnFailure: false) }
        let s = o.stdout.lowercased().replacingOccurrences(of: "\r\n", with: "\n")
        try expect(o.exitCode == 0, o.stderr)
        for l in ["hostname 192.0.2.7", "user me", "port 2222", "batchmode yes", "forwardagent no", "requesttty false", "permitlocalcommand no", "clearallforwardings yes"] {
            try expect(s.contains(l + "\n"), "\(l)\n\(s)")
        }
        try expect(!s.contains("stricthostkeychecking false") && !s.contains("remotecommand x"), s)
    }
    #endif
}

@Sendable private func check_messages() throws {
    for (text, code) in [
        ("No ED25519 host key is known for hpc and you have requested strict checking.\r\nHost key verification failed.\r\n", "host_key_unknown"),
        ("@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @\r\nHost key for hpc has changed and you have requested strict checking.\r\nHost key verification failed.\r\n", "host_key_changed"),
        ("@       WARNING: REVOKED HOST KEY DETECTED!               @\r\n", "host_key_changed"), ("Host key verification failed.\r\n", "host_key_other"),
        ("me@hpc: Permission denied (publickey,password).\r\n", "login_refused"), ("ssh: Could not resolve hostname hpc: No such host is known. \r\n", "unreachable"),
        ("ssh: connect to host hpc port 22: Connection refused\r\n", "unreachable"), ("ssh: connect to host hpc port 22: Connection timed out\r\n", "unreachable"),
        ("client_loop: send disconnect: Connection reset by peer\r\n", "connection_lost"), ("Read from remote host hpc: Connection timed out\r\n", "connection_lost"),
        ("Timeout, server hpc not responding.\r\n", "connection_lost"), ("x/config: line 3: Bad configuration option: foo\r\n", "ssh_config"), ("something else", "connection_failed"),
    ] { try same(SSHClient.explain(text, config).code, code) }
    try same(SSHClient.aliases(inConfig: "# Host no\nHost hpc hpc2 *.x !y\n  HostName secret.example.org\nhost=\"other\"\n\tHOST -bad ok # note\nMatch host z\nHostKeyAlias q\n"),
             ["hpc", "hpc2", "other", "ok"])
}

@Sendable private func check_hostKeys() throws {
    let ed = "AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"
    // Made up: exponent 65537, a modulus of 257 times 7
    let rsa = (Data([0, 0, 0, 7]) + Data("ssh-rsa".utf8) + Data([0, 0, 0, 3, 1, 0, 1, 0, 0, 1, 1]) + Data(repeating: 7, count: 257)).base64EncodedString()
    guard let k = SSHHostKey(line: "[hpc]:2222 ssh-ed25519 \(ed)"), let r = SSHHostKey(line: "hpc ssh-rsa \(rsa)") else { throw CheckFailure(description: "keys not read") }
    try same(k.fingerprint, "SHA256:ZkAslGjFiUHdGf/WUL8rQvkib4PTvQatUV0OUQSncCA")   // ssh-keygen -l
    try same(r.fingerprint, "SHA256:7xvhGQ0CvDeG5lNwlYzoLInhK45TzucwMUYaoahQ6W4")   // openssl sha256
    for bad in ["", "hpc ssh-ed25519", "hpc ssh-rsa \(ed)", "hpc ssh-dss \(ed)", "h*c ssh-ed25519 \(ed)", "@cert-authority hpc ssh-ed25519 \(ed)", "hpc ssh-ed25519 !!"] {
        try expect(SSHHostKey(line: bad) == nil, bad)
    }
    let one = SSHClient.addingKey(k, to: "other ssh-ed25519 X")
    try same(one, "other ssh-ed25519 X\n\(k.line)\n")
    try same(SSHClient.addingKey(k, to: one), one)
    try same(SSHClient.removingKeys(["[hpc]:2222"], from: one), "other ssh-ed25519 X\n")
}
