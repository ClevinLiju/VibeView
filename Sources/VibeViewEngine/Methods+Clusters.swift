import Foundation
import MolCore
import MolIO
import MolCompute

// Calculations on a computing cluster over SSH (ClusterService.swift; MolCompute/ClusterConfig.swift lists the parts).
// Everything that connects is blocked by Settings ▸ General ▸ Never go online in the main process (ONLINE_METHODS), and
// no agent tool or console command leads here.
//
// cluster.list → {clusters: [ClusterConfig], jobs: [ClusterJob], sshInstalled, keyHint, placeholders: [{name, meaning}]}
// cluster.hosts → {hosts}                                 names in the user's ssh config, to choose from
// cluster.templates {scheduler} → {scripts: {program: script}}
// cluster.save {cluster} → {cluster};  cluster.delete {clusterId}
// cluster.test {cluster} → {ok, steps: [{name, ok, text}], scheduler, code, hostKey: {type, fingerprint, names}|null}
// cluster.acceptHostKey {fingerprint} → {name};  cluster.forgetHostKey {names}
// cluster.browse {clusterId, path} → {path, parent, folders, places, writable, more, left}      path: "~", "/" or a folder
// cluster.prepare {clusterId, …calc.run, resources?} → {script, resources, name, files, warnings, folder}      folder: suggested
// cluster.submit {clusterId, …calc.run, resources, script, folder?} → {job, warnings, repairs}
// cluster.poll {clusterId} → {jobs, trouble}              and job.log events with the new lines of the outputs
// cluster.cancel {jobId} → {job};  cluster.fetch {jobId} → {job, docId, summary, ok, error, files, left};  cluster.forget {jobId}

extension Engine {
    private func clusterParam(_ p: Params) throws -> ClusterConfig {
        guard let j = p["cluster"], var o = j.objectValue else { throw RPCError.badRequest("missing object parameter 'cluster'") }
        // Fields the dialog leaves out get their defaults.
        let defaults = try JSON.encode(ClusterConfig(id: "", name: "", host: "")).objectValue ?? [:]
        for (k, v) in defaults where o[k] == nil { o[k] = v }
        do { return try JSON.object(o).decode(ClusterConfig.self) } catch { throw RPCError.badRequest("the cluster's settings can't be read") }
    }

    func clusterList() async throws -> JSON {
        let all = await clusters.all()
        return obj(["clusters": JSON.array(try all.clusters.map { try JSON.encode($0) }), "jobs": JSON.array(all.jobs.map(\.json)),
                    "sshInstalled": SSHClient.systemProgram != nil, "sshMissing": SSHClient.missingProgram.message, "keyHint": SSHClient.keyHint,
                    "placeholders": JSON.array(ClusterTemplate.placeholders.map { obj(["name": $0.name, "meaning": $0.meaning]) })])
    }

    func clusterHosts() async -> JSON { obj(["hosts": await clusters.hosts()]) }

    func clusterTemplates(_ p: Params) throws -> JSON {
        guard let s = ClusterScheduler(rawValue: try p.string("scheduler")) else { throw RPCError.badRequest("unknown scheduler") }
        var o: [String: JSON] = [:]
        for q in QCProgram.allCases { o[q.rawValue] = .string(ClusterTemplate.standard(s, q)) }
        return ["scripts": .object(o)]
    }

    func clusterSave(_ p: Params) async throws -> JSON { ["cluster": try JSON.encode(try await clusters.save(try clusterParam(p)))] }

    func clusterDelete(_ p: Params) async throws -> JSON {
        try await clusters.delete(try p.string("clusterId"))
        return [:]
    }

    func clusterTest(_ p: Params) async throws -> JSON {
        let r = try await clusters.test(try clusterParam(p))
        let steps = JSON.array(r.steps.map { obj(["name": $0.name, "ok": $0.ok, "text": $0.text]) })
        let key: JSON = r.key.map { obj(["type": $0.typeName, "fingerprint": $0.fingerprint, "names": $0.names]) } ?? .null
        return obj(["ok": !r.steps.isEmpty && r.steps.allSatisfy(\.ok), "steps": steps, "scheduler": r.scheduler?.rawValue, "code": r.code, "hostKey": key])
    }

    func clusterAcceptHostKey(_ p: Params) async throws -> JSON { obj(["name": try await clusters.acceptKey(try p.string("fingerprint"))]) }

    func clusterForgetHostKey(_ p: Params) async throws -> JSON {
        try await clusters.removeKeys(p["names"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        return [:]
    }

    /// What the job asks the queue for: as given, or suggested from the cluster's defaults and the setup's cores and memory.
    private static func clusterResources(_ p: Params, _ c: ClusterConfig, _ spec: CalcSpec) throws -> ClusterResources {
        var r = c.resources
        r.modules = c.modules[spec.program.rawValue] ?? ""
        if spec.nprocs > 0 { r.cores = spec.nprocs }
        // The programs take somewhat more than they are told.
        if spec.memoryMB > 0 { r.memoryMB = (spec.memoryMB * 5 / 4 + 99) / 100 * 100 }
        if let o = p.optObject("resources") {
            if let n = o.optInt("cores") { r.cores = n }
            if let n = o.optInt("memoryMB") { r.memoryMB = n }
            if let s = o.optString("wallTime") { r.wallTime = s }
            if let s = o.optString("partition") { r.partition = s }
            if let s = o.optString("account") { r.account = s }
            if let s = o.optString("modules") { r.modules = s }
        }
        if let e = r.problems.first { throw RPCError.badRequest(e) }
        return r
    }

    /// The names go into the script and the remote shell: plain ones only.
    private static func checkNames(_ plan: CalcJobPlan) throws {
        for n in [plan.baseName, plan.outputFileName] + plan.files.map(\.name) where !ClusterRules.isFileName(n) {
            throw RPCError.badRequest("The file name '\(ServerText.line(n, max: 80))' can't be used on a cluster: only letters, digits and . _ -")
        }
    }

    /// "~/vibeview/water-orca-20261228-201500"
    private static func suggestedFolder(_ c: ClusterConfig, _ title: String, _ program: QCProgram) -> String {
        var base = c.folder
        while base.hasSuffix("/") { base.removeLast() }
        return "\(base)/\(CalcFolders.safeName(title))-\(program.rawValue)-\(CalcFolders.stamp())"
    }

    /// The folder that was asked for, or nil for the suggested one.
    private static func chosenFolder(_ p: Params) throws -> String? {
        var folder = (p.optString("folder") ?? "").trimmingCharacters(in: .whitespaces)
        if folder.isEmpty { return nil }
        while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
        guard ClusterRules.isRemoteFolder(folder) else {
            throw RPCError.badRequest("The folder on the cluster must be a path such as ~/water or /scratch/yourname/water, with only letters, digits and . _ - + = @ , (no spaces, variables or '..').")
        }
        return folder
    }

    func clusterBrowse(_ p: Params) async throws -> JSON {
        let l = try await clusters.browse(try p.string("clusterId"), path: p.optString("path") ?? "~")
        return obj(["path": l.path, "parent": l.parent, "folders": l.folders.json, "places": l.places.json, "writable": l.writable, "more": l.more, "left": l.left])
    }

    /// The job script as it would be sent.
    func clusterPrepare(_ p: Params) async throws -> JSON {
        let c = try await clusters.cluster(try p.string("clusterId"))
        var raw = p.raw
        raw["allowPrograms"] = true   // asked when it is submitted
        let calc = try await prepareCalculation(Params(.object(raw)), remote: true)
        try Self.checkNames(calc.plan)
        let r = try Self.clusterResources(p, c, calc.spec)
        let name = ClusterRules.jobName(CalcFolders.safeName(calc.title), c.scheduler)
        let template = c.templates[calc.spec.program.rawValue] ?? ClusterTemplate.standard(c.scheduler, calc.spec.program)
        let script = ClusterTemplate.fill(template, ClusterTemplate.values(calc.plan, name: name, resources: r, scheduler: c.scheduler))
        return obj(["script": script, "resources": try JSON.encode(r), "name": name, "files": calc.plan.files.map(\.name) + [ClusterTemplate.scriptName],
                    "folder": try Self.chosenFolder(p) ?? Self.suggestedFolder(c, calc.title, calc.spec.program),
                    "warnings": ClusterTemplate.warnings(p.optString("script") ?? script, plan: calc.plan, resources: r,
                                                         memoryMB: calc.editedText == nil || calc.spec.memoryMB > 0 ? calc.spec.memoryMB : 0)])
    }

    func clusterSubmit(_ p: Params) async throws -> JSON {
        let c = try await clusters.cluster(try p.string("clusterId"))
        let calc = try await prepareCalculation(p, remote: true)   // needs_approval as in calc.run
        try Self.checkNames(calc.plan)
        let script = try p.string("script").replacingOccurrences(of: "\r\n", with: "\n")
        guard script.utf8.count <= ClusterRules.maxScriptBytes, !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RPCError.badRequest("the job script is empty or too long")
        }
        let program = calc.spec.program
        let id = UUID().uuidString.lowercased()
        let folder = try Self.chosenFolder(p) ?? "\(Self.suggestedFolder(c, calc.title, program))-\(id.prefix(4))"
        let dir = Engine.defaultJobDirectory(name: calc.title, program: program.rawValue)
        var plan = calc.plan
        plan.files.append(CalcJobFile(name: ClusterTemplate.scriptName, contents: script))
        do { try plan.write(to: dir) } catch { throw RPCError.io("could not write job files to \(dir.path): \(error.localizedDescription)") }
        let job = ClusterJob(id: "c-" + id.prefix(12), clusterId: c.id, clusterName: c.name, remoteId: nil,
                             folder: folder, directory: dir.path, program: program.rawValue, task: calc.spec.task.rawValue, title: calc.title, baseName: plan.baseName,
                             inputFile: plan.inputFileName, outputFile: plan.outputFileName, companions: plan.companionFileNames, state: .unconfirmed, sent: Date())
        do {
            let sent = try await clusters.submit(job, files: plan.files.map { .init(name: $0.name, contents: $0.contents) })
            return obj(["job": sent.json, "warnings": calc.warnings, "repairs": calc.repairs])
        } catch {
            // Nothing arrived: the folder made just now holds only copies of what the dialog still shows.
            for f in plan.files { try? FileManager.default.removeItem(at: dir.appendingPathComponent(f.name)) }
            if (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.isEmpty == true { try? FileManager.default.removeItem(at: dir) }
            throw error
        }
    }

    func clusterPoll(_ p: Params) async throws -> JSON {
        let n = try await clusters.poll(try p.string("clusterId"))
        for l in n.lines {
            for text in l.lines { notify("job.log", obj(["jobId": l.jobId, "stream": "file", "file": l.file, "line": text])) }
        }
        return obj(["jobs": JSON.array(n.jobs.map(\.json)), "trouble": n.trouble])
    }

    func clusterCancel(_ p: Params) async throws -> JSON { ["job": try await clusters.cancel(try p.string("jobId")).json] }

    func clusterForget(_ p: Params) async throws -> JSON {
        try await clusters.forget(try p.string("jobId"))
        return [:]
    }

    /// Copies the results into the job's folder on this computer and opens them as a new document.
    func clusterFetch(_ p: Params) async throws -> JSON {
        let got = try await clusters.fetch(try p.string("jobId"))
        let job = got.job
        let dir = URL(fileURLWithPath: job.directory, isDirectory: true)
        var out: [String: JSON] = ["job": job.json, "files": got.files.json, "docId": .null, "summary": .null,
                                   "left": .array(got.left.map { obj(["name": $0.name, "size": $0.size]) })]
        var problem = job.state == .finished || job.state.isActive ? nil : (job.reason.isEmpty ? "the job was \(job.state.rawValue)" : job.reason)
        var normal = false
        if let plan = job.plan, let name = CalcJobResults.resolvedOutputFileName(plan, directory: dir) {
            do {
                let file = try CalcJobResults.collect(plan, directory: dir)
                normal = file.result?.normalTermination ?? (job.state == .finished)
                let id = await store.newId()
                var d = Preparation.document(id: id, file: file, path: dir.appendingPathComponent(name).path, fileName: name)
                d.displayTitle = "\(plan.program.displayName) \(job.task) – \(job.title)"
                let ensemble = dir.appendingPathComponent(job.baseName + ".finalensemble.xyz")
                if job.task == CalcTask.conformerSearch.rawValue, got.files.contains(ensemble.lastPathComponent), let e = try? MolecularFileLoader.load(url: ensemble) {
                    d = Preparation.document(id: id, file: e, path: ensemble.path, fileName: ensemble.lastPathComponent)
                    d.displayTitle = "Conformers (GOAT) – \(job.title)"
                }
                await store.insert(d)
                out["docId"] = .string(id); out["summary"] = d.summary()
            } catch { if problem == nil { problem = "the output can't be read: \(RPCError.from(error).message)" } }
            if !normal, !job.state.isActive, plan.program == .gaussian, let text = try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8),
               let why = GaussianInputCheck.failureReason(output: text) { problem = "Gaussian: \(why)" + (problem.map { " (\($0))" } ?? "") }
        } else {
            let large = got.left.contains { $0.name == job.outputFile }
            problem = [problem, large ? "\(job.outputFile) is too large to be fetched" : "the job has written no \(job.outputFile)"].compactMap { $0 }.joined(separator: "; ")
        }
        if !normal, problem == nil, !job.state.isActive { problem = "the program did not terminate normally" }
        out["ok"] = .bool(problem == nil && normal)
        out["error"] = problem.json
        return .object(out)
    }
}
