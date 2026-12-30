import Foundation
import MolIO
import MolCompute

/// A calculation sent to a cluster (jobs.json). It outlives VibeView: at the next start it is listed and asked about again.
struct ClusterJob: Codable, Sendable, Equatable {
    var id: String
    var clusterId: String
    var clusterName: String
    /// Number in the queue; nil while the submission is unconfirmed.
    var remoteId: String?
    /// The job's folder on the cluster (a path; in jobs of 0.9.0 a name within the cluster's working folder), and its folder
    /// on this computer.
    var folder: String
    var directory: String
    var program: String
    var task: String
    var title: String
    var baseName: String
    var inputFile: String
    var outputFile: String
    var companions: [String]
    var state: ClusterJobState
    var reason: String = ""
    var sent: Date
    var checked: Date?
    var started: Date?
    var ended: Date?
    var fetched = false
    var cancelAsked = false
    /// The end of the queue system's own log.
    var log: String = ""

    /// For CalcJobResults.collect.
    var plan: CalcJobPlan? {
        guard let p = QCProgram(rawValue: program) else { return nil }
        return CalcJobPlan(readingResultsOf: p, baseName: baseName, inputFileName: inputFile, outputFileName: outputFile, companionFileNames: companions)
    }

    var json: JSON {
        func date(_ d: Date?) -> JSON { d.map { .number(($0.timeIntervalSince1970 * 1000).rounded()) } ?? .null }
        return obj(["jobId": id, "clusterId": clusterId, "clusterName": clusterName, "remoteId": remoteId, "folder": folder,
                    "directory": ProgramPaths.nativePath(directory), "program": program, "task": task, "title": title, "inputFile": inputFile,
                    "outputFile": outputFile, "state": state.rawValue, "active": state.isActive, "reason": reason, "sent": date(sent),
                    "checked": date(checked), "started": date(started), "ended": date(ended), "fetched": fetched, "cancelAsked": cancelAsked, "log": log])
    }
}

/// The clusters, their jobs, and the connections to them. Every engine has one; the self-test gives it a made-up server.
actor ClusterService {
    private var clusters: [ClusterConfig] = []
    private var jobs: [ClusterJob] = []
    private var isLoaded = false
    private var folderOverride: URL?
    private var transport: SSHClient.Transport?
    /// Keys shown to the user and not yet accepted, by fingerprint.
    private var offered: [String: SSHHostKey] = [:]
    private var polling: Set<String> = []
    /// Of the outputs that are being followed: bytes seen, and the start of a line still to be completed.
    private var seen: [String: (offset: Int, rest: Data)] = [:]
    /// How often in a row nothing knew a job any more.
    private var missed: [String: Int] = [:]

    /// The self-test: a folder and a server of its own. Starts from the files, as a new VibeView would.
    func use(folder: URL, transport t: @escaping SSHClient.Transport) {
        folderOverride = folder; transport = t
        isLoaded = false; clusters = []; jobs = []; offered = [:]; polling = []; seen = [:]; missed = [:]
    }

    // MARK: Files

    /// Development builds only: another ssh program, ssh config or folder, for tests. A setting could be changed by a file or an agent.
    private static func override(_ name: String) -> String? {
        #if DEBUG
        return ProcessInfo.processInfo.environment[name].flatMap { $0.isEmpty ? nil : $0 }
        #else
        return nil
        #endif
    }

    private var folder: URL {
        if let f = folderOverride { return f }
        if let s = UserFolders.sandbox { return s.appendingPathComponent("Clusters", isDirectory: true) }
        if let d = Self.override("VIBEVIEW_CLUSTERS_DIR") { return URL(fileURLWithPath: d, isDirectory: true) }
        return ProgramLocator.managedDirectory.appendingPathComponent("Clusters", isDirectory: true)
    }
    private var knownHosts: URL { folder.appendingPathComponent("known_hosts") }

    private func load() {
        guard !isLoaded else { return }
        isLoaded = true
        clusters = read("clusters.json") ?? []
        // Fetched long ago: the results are in their folders.
        jobs = (read("jobs.json") ?? []).filter { !($0.fetched && ($0.ended ?? $0.sent) < Date(timeIntervalSinceNow: -30 * 86400)) }
    }

    private func read<T: Decodable>(_ name: String) -> T? {
        let u = folder.appendingPathComponent(name)
        guard let d = try? Data(contentsOf: u) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        do { return try dec.decode(T.self, from: d) } catch {
            Log.error("\(name) can't be read (kept as \(name).bad): \(error)")
            let bad = u.appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: bad)
            try? FileManager.default.moveItem(at: u, to: bad)
            return nil
        }
    }

    private func write<T: Encodable>(_ v: T, _ name: String) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try enc.encode(v).write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch { throw RPCError.io("Couldn't save \(name): \(error.localizedDescription)") }
    }
    private func saveJobs() throws { try write(jobs, "jobs.json") }

    // MARK: Connection

    private func client() -> SSHClient {
        let t: SSHClient.Transport
        if let transport { t = transport }
        else if UserFolders.sandbox != nil { t = { _, _, _, _ in throw SSHClient.missingProgram } }   // the self-test never reaches a real host
        else { t = SSHClient.process(Self.override("VIBEVIEW_SSH").map { URL(fileURLWithPath: $0) } ?? SSHClient.systemProgram) }
        return SSHClient(knownHosts: knownHosts, configFile: Self.override("VIBEVIEW_SSH_CONFIG"), transport: t)
    }

    /// Names in the user's ssh config, to choose from.
    func hosts() -> [String] {
        let file: URL
        if let c = Self.override("VIBEVIEW_SSH_CONFIG") { file = URL(fileURLWithPath: c) }
        else if UserFolders.sandbox != nil || folderOverride != nil { return [] }
        else { file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config") }
        guard let h = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 1 << 20) else { return [] }
        return SSHClient.aliases(inConfig: String(decoding: d, as: UTF8.self))
    }

    // MARK: Clusters

    func all() -> (clusters: [ClusterConfig], jobs: [ClusterJob]) { load(); return (clusters, jobs) }

    func cluster(_ id: String) throws -> ClusterConfig {
        load()
        guard let c = clusters.first(where: { $0.id == id }) else { throw RPCError.notFound("that cluster is no longer set up") }
        return c
    }
    func job(_ id: String) throws -> ClusterJob {
        load()
        guard let j = jobs.first(where: { $0.id == id }) else { throw RPCError.notFound("that job is no longer in the list") }
        return j
    }

    func save(_ c0: ClusterConfig) throws -> ClusterConfig {
        load()
        var c = c0
        c.name = c.name.trimmingCharacters(in: .whitespaces)
        if let p = c.problems.first { throw RPCError.badRequest(p) }
        if clusters.contains(where: { $0.id != c.id && $0.name.lowercased() == c.name.lowercased() }) { throw RPCError.badRequest("There is already a cluster named \(c.name).") }
        if let i = clusters.firstIndex(where: { $0.id == c.id }) {
            let old = clusters[i]
            let running = jobs.filter { $0.clusterId == c.id && $0.state.isActive }.count
            if running > 0, old.folder != c.folder || old.scheduler != c.scheduler {
                throw RPCError.badRequest("The working folder and the scheduler can't be changed while jobs are in the queue (\(running)).")
            }
            clusters[i] = c
        } else {
            c.id = "k-" + UUID().uuidString.lowercased().prefix(8)
            clusters.append(c)
        }
        try write(clusters, "clusters.json")
        return c
    }

    func delete(_ id: String) throws {
        let c = try cluster(id)
        let running = jobs.filter { $0.clusterId == id && $0.state.isActive }.count
        if running > 0 { throw RPCError.badRequest("\(running) job\(running == 1 ? " is" : "s are") still in the queue of \(c.name). Cancel or remove \(running == 1 ? "it" : "them") in Jobs first.") }
        clusters.removeAll { $0.id == id }
        try write(clusters, "clusters.json")
        try removeKeys(c.hostKeyNames.filter { n in !clusters.contains { $0.hostKeyNames.contains(n) } })
    }

    // MARK: Host keys

    /// The key of a host that ssh doesn't know, to be shown.
    private func offer(_ c: ClusterConfig) async throws -> SSHHostKey? {
        guard let k = try await client().hostKey(c) else { return nil }
        if offered.count > 50 { offered = [:] }
        offered[k.fingerprint] = k
        return k
    }

    /// Only a key that was shown can be accepted. Returns the names it is kept under.
    func acceptKey(_ fingerprint: String) throws -> String {
        guard let k = offered[fingerprint] else { throw RPCError.badRequest("that host key was not shown; test the connection again") }
        let old = (try? String(contentsOf: knownHosts, encoding: .utf8)) ?? ""
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try SSHClient.addingKey(k, to: old).write(to: knownHosts, atomically: true, encoding: .utf8)
        } catch { throw RPCError.io("Couldn't save the host key: \(error.localizedDescription)") }
        offered[fingerprint] = nil
        return k.names
    }

    func removeKeys(_ names: [String]) throws {
        guard !names.isEmpty, let old = try? String(contentsOf: knownHosts, encoding: .utf8) else { return }
        let new = SSHClient.removingKeys(names, from: old)
        if new != old { do { try new.write(to: knownHosts, atomically: true, encoding: .utf8) } catch { throw RPCError.io("Couldn't change the list of host keys: \(error.localizedDescription)") } }
    }

    // MARK: Test

    struct TestStep: Sendable { var name: String; var ok: Bool; var text: String }
    struct TestResult: Sendable {
        var steps: [TestStep] = []
        var code: String?
        var scheduler: ClusterScheduler?
        var key: SSHHostKey?
    }

    func test(_ c: ClusterConfig) async throws -> TestResult {
        if let p = c.connectionProblems.first { throw RPCError.badRequest(p) }
        guard ClusterRules.isRemoteFolder(c.folder), c.binPath.isEmpty || ClusterRules.isRemoteFolder(c.binPath) else { throw RPCError.badRequest(c.problems.first ?? "a folder can't be used") }
        var r = TestResult()
        do {
            let a = try await client().run(c, .test(c), timeout: 90)
            let user = ServerText.line(a.first("user")?.text ?? "", max: 80)
            r.steps.append(.init(name: "login", ok: true, text: user.isEmpty ? "Logged in" : "Logged in as \(user)"))
            let lines = (a.first("scheduler")?.text ?? "").split(whereSeparator: \.isNewline).map(String.init)
            r.scheduler = lines.compactMap { ClusterScheduler(rawValue: $0.trimmingCharacters(in: .whitespaces)) }.first
            if let s = r.scheduler {
                let version = ServerText.line(lines.dropFirst().first ?? "", max: 80)
                let same = s == c.scheduler
                r.steps.append(.init(name: "scheduler", ok: same, text: (same ? "\(s.displayName) found" : "This cluster uses \(s.displayName), not \(c.scheduler.displayName)") + (version.isEmpty ? "" : " (\(version))")))
            } else {
                r.steps.append(.init(name: "scheduler", ok: false, text: "Neither sbatch nor qsub was found. If you know their folder, give it under \"Folder of sbatch / qsub\"."))
            }
            if let w = a.first("writable") {
                r.steps.append(.init(name: "folder", ok: true, text: "\(ServerText.line(w.text, max: 200)) can be written"))
            } else {
                let why = ServerText.line(a.first("folder")?.text ?? "", max: 200)
                r.steps.append(.init(name: "folder", ok: false, text: "\(c.folder) can't be written" + (why.isEmpty ? "" : ": \(why)")))
            }
        } catch let e as ClusterError {
            r.code = e.code
            if e.code == "host_key_unknown", let k = try await offer(c) { r.key = k }
            r.steps.append(.init(name: "login", ok: false, text: e.message))
        }
        return r
    }

    struct Listing: Sendable { var path: String; var parent: String?; var folders: [String]; var places: [String]; var writable: Bool; var more: Bool; var left: Int }

    /// The folders in a folder of the cluster. Names that a job's folder can't have are only counted.
    func browse(_ clusterId: String, path: String) async throws -> Listing {
        let c = try cluster(clusterId)
        let r = try await client().run(c, ClusterScript.browse(c, path: path), timeout: 60)
        guard let here = r.first("here") else { throw ClusterError("remote_folder", "\(path) is not on \(c.name), or you may not open it.") }
        let at = here.text.trimmingCharacters(in: .newlines)
        func usable(_ s: String) -> Bool { s == "/" || s == "~" || ClusterRules.isRemoteFolder(s) }
        guard usable(at) else { throw ClusterError("remote_folder", "This folder's path has characters that a job's folder can't have: \(ServerText.line(at))") }
        func lines(_ name: String) -> [String] { (r.first(name)?.text ?? "").split(separator: "\n").map(String.init) }
        let up = lines("parent").first ?? at
        let all = lines("folders"), good = all.filter { !$0.contains("/") && ClusterRules.isRemoteFolder((at == "/" ? "" : at) + "/" + $0) }
        var places = ["~"]
        for p in lines("places") where ClusterRules.isRemoteFolder(p) && !places.contains(p) { places.append(p) }
        return Listing(path: at, parent: up != at && usable(up) ? up : nil, folders: good.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, places: places,
                       writable: r.first("writable") != nil, more: r.first("more") != nil, left: all.count - good.count)
    }

    // MARK: Jobs

    /// Sends the files and submits. The job is written down before anything is sent; when the connection breaks at a
    /// moment that leaves its fate open, it stays in the list and the next check finds out. It is never sent twice.
    func submit(_ job: ClusterJob, files: [ClusterScript.Upload]) async throws -> ClusterJob {
        let c = try cluster(job.clusterId)
        if jobs.contains(where: { $0.clusterId == c.id && $0.state.isActive && $0.folder == job.folder }) {
            throw RPCError.badRequest("Another job is still running in \(job.folder). Choose another folder.")
        }
        let script = try ClusterScript.submit(c, folder: job.folder, files: files, outputs: Self.wanted(job).map(\.name), key: job.id)
        jobs.append(job)
        do { try saveJobs() } catch { jobs.removeAll { $0.id == job.id }; throw error }   // not written down: not sent
        func drop(_ e: Error) throws -> Never {
            jobs.removeAll { $0.id == job.id }
            do { try saveJobs() } catch { Log.error(RPCError.from(error).message) }   // `e` says what went wrong
            throw e
        }
        let reply: ClusterReplyReader.Reply
        do { reply = try await client().run(c, script, timeout: 300) } catch let e as ClusterError {
            // Refused or not reached: nothing was sent.
            if ["host_key_unknown", "host_key_changed", "host_key_other", "login_refused", "unreachable", "ssh_config", "not_installed", "bad_request"].contains(e.code) { try drop(e) }
            return change(job.id) { $0.reason = "The connection was lost while the job was being sent. VibeView will look whether it arrived." } ?? job
        } catch {
            return change(job.id) { $0.reason = "Interrupted while the job was being sent. VibeView will look whether it arrived." } ?? job
        }
        if let f = reply.first("failed") {
            let why = ServerText.line(reply.first("begin")?.text ?? "", max: 300)
            let what = f.text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch what {
            case _ where what.hasPrefix("exists "):
                try drop(ClusterError("remote_exists", "\(job.folder) on \(c.name) already has a file named \(ServerText.line(String(what.dropFirst(7)), max: 80)). Nothing was changed: choose another folder, or a new one in it."))
            case "scheduler": try drop(ClusterError("no_scheduler", "\(c.scheduler.submitProgram) was not found on \(c.name). Test the connection in Settings ▸ Clusters."))
            case "folder": try drop(ClusterError("remote_folder", "The job's folder \(job.folder) can't be made on \(c.name)" + (why.isEmpty ? "." : ": \(why)")))
            default: try drop(ClusterError("remote_write", "The files could not be written on \(c.name). Is the disk or your quota full?" + (why.isEmpty ? "" : " (\(why))")))
            }
        }
        guard let s = reply.first("submitted"), let code = s.int(1) else { try drop(ClusterError("bad_answer", "\(c.name) gave an answer that doesn't make sense.")) }
        if code != 0 { try drop(ClusterError("submit_refused", "\(c.scheduler.displayName) refused the job: \(ServerText.line(s.text, max: 400))")) }
        guard let id = ClusterQueue.jobId(s.text, c.scheduler) else {
            return change(job.id) { $0.state = .lost; $0.reason = "Submitted, but the cluster's answer has no job number: \(ServerText.line(s.text))" } ?? job
        }
        return change(job.id) { $0.remoteId = id; $0.state = .queued; $0.reason = ""; $0.checked = Date() } ?? job
    }

    @discardableResult
    private func change(_ id: String, _ f: (inout ClusterJob) -> Void) -> ClusterJob? {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return nil }
        f(&jobs[i])
        do { try saveJobs() } catch { Log.error(RPCError.from(error).message) }
        return jobs[i]
    }

    struct News: Sendable {
        var jobs: [ClusterJob]
        /// New lines of the outputs.
        var lines: [(jobId: String, file: String, lines: [String])] = []
        var trouble: String?
    }

    /// One connection for all jobs of the cluster.
    func poll(_ clusterId: String) async throws -> News {
        let c = try cluster(clusterId)
        let mine = Array(jobs.filter { $0.clusterId == clusterId && $0.state.isActive }.prefix(200))
        guard !mine.isEmpty, polling.insert(clusterId).inserted else { return News(jobs: jobs.filter { $0.clusterId == clusterId }) }
        defer { polling.remove(clusterId) }
        let watches = mine.map { ClusterScript.Watch(folder: $0.folder, remoteId: $0.remoteId, outputName: $0.outputFile, offset: seen[$0.id]?.offset, key: $0.remoteId == nil && $0.folder.contains("/") ? $0.id : "") }
        let reply = try await client().run(c, ClusterScript.poll(c, watches))
        let asked = mine.map { m in jobs.first { $0.id == m.id }?.cancelAsked ?? false }   // may have been cancelled meanwhile
        let (polls, trouble) = ClusterQueue.readPoll(reply, watches, c.scheduler, asked: asked)
        var news = News(jobs: [], trouble: trouble)
        let now = Date()
        for (m, p) in zip(mine, polls) {
            guard let i = jobs.firstIndex(where: { $0.id == m.id }) else { continue }   // removed from the list meanwhile
            jobs[i].checked = now
            if !p.log.isEmpty { jobs[i].log = p.log }
            var status = p.status
            if m.remoteId == nil {
                if let id = p.remoteId { jobs[i].remoteId = id; status = .init(.queued) }
                else if p.folderMissing || p.folderHere {
                    // Its files may still be on their way, or sbatch still running.
                    missed[m.id, default: 0] += 1
                    if missed[m.id]! >= 2, now.timeIntervalSince(m.sent) > 120 || p.folderMissing {
                        status = .init(.failed, p.folderMissing ? "it never reached the cluster: send it again" : "it was not submitted: send it again")
                    }
                }
            } else if status?.state == .lost {
                missed[m.id, default: 0] += 1
                if missed[m.id]! < 2 { status = nil }
            } else if status != nil { missed[m.id] = nil }
            if let s = status {
                if m.cancelAsked, s.state.isActive { jobs[i].reason = "being cancelled" } else { jobs[i].reason = s.reason }
                jobs[i].state = s.state
                if s.state == .running, jobs[i].started == nil { jobs[i].started = now }
                if !s.state.isActive { jobs[i].ended = now }
            }
            let l = newLines(m.id, p)
            if !l.isEmpty { news.lines.append((m.id, m.outputFile, l)) }
            if !jobs[i].state.isActive { seen[m.id] = nil; missed[m.id] = nil }
        }
        try saveJobs()
        news.jobs = jobs.filter { $0.clusterId == clusterId }
        return news
    }

    /// Complete lines of the output's new part.
    private func newLines(_ id: String, _ p: ClusterQueue.Poll) -> [String] {
        guard !p.tail.isEmpty else { return [] }
        var data = p.tail
        var out: [String] = []
        if let s = seen[id], s.offset == p.tailStart { data = s.rest + data } else if p.tailStart > 0 {
            // Not from the start, or a part is missing: from the first whole line on.
            data = data.firstIndex(of: 10).map { Data(data[data.index(after: $0)...]) } ?? Data()
            out.append("… (the \(p.tailStart / 1024) KB before this are on the cluster)")
        }
        let end = data.lastIndex(of: 10)
        var rest = end.map { Data(data[data.index(after: $0)...]) } ?? data
        if rest.count > 64_000 { rest = Data() }
        seen[id] = (p.tailStart + p.tail.count, rest)
        if let e = end {
            out += String(decoding: data[data.startIndex..<e], as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map { ServerText.outputLine($0) }
        }
        return out
    }

    func cancel(_ id: String) async throws -> ClusterJob {
        let j = try job(id)
        guard j.state.isActive else { throw RPCError.badRequest("the job has already ended") }
        guard let remote = j.remoteId else { throw RPCError.badRequest("the job's number in the queue is not known yet; check again in a moment") }
        let c = try cluster(j.clusterId)
        let r = try await client().run(c, ClusterScript.cancel(c, remoteId: remote), timeout: 90)
        guard let s = r.first("cancelled"), let code = s.int(1) else { throw ClusterError("bad_answer", "\(c.name) gave an answer that doesn't make sense.") }
        if code != 0 {
            let gone = ["already comple", "invalid job id", "unknown job", "job has finished", "invalid state"].contains { s.text.range(of: $0, options: .caseInsensitive) != nil }
            throw ClusterError("cancel_failed", gone ? "The job is no longer in the queue." : "\(c.name) did not cancel the job: \(ServerText.line(s.text, max: 300))")
        }
        return change(id) { $0.cancelAsked = true; if $0.state.isActive { $0.reason = "being cancelled" } } ?? j
    }

    struct Fetched: Sendable {
        var job: ClusterJob
        var files: [String]
        /// Too large to be fetched.
        var left: [(name: String, size: Int)]
    }

    /// Files a job may have left that VibeView can use, each up to a size. The rest stays on the cluster.
    static func wanted(_ j: ClusterJob) -> [ClusterScript.Wanted] {
        let big = 1 << 30, small = 16 << 20
        var names = j.plan.map(CalcJobResults.outputFileCandidates) ?? [j.outputFile]
        names += j.companions.filter { !$0.hasSuffix(".gbw") }
        if j.program == QCProgram.orca.rawValue { names.append(j.baseName + ".finalensemble.xyz") }
        var out: [ClusterScript.Wanted] = []
        for n in names where ClusterRules.isFileName(n) && !out.contains(where: { $0.name == n }) { out.append(.init(n, limit: big)) }
        for n in [j.baseName + ".stderr.txt", ClusterTemplate.logName, ClusterTemplate.exitName] where ClusterRules.isFileName(n) { out.append(.init(n, limit: small)) }
        return out
    }

    func fetch(_ id: String) async throws -> Fetched {
        let j = try job(id)
        let c = try cluster(j.clusterId)
        let list = Self.wanted(j)
        let script = try ClusterScript.fetch(c, folder: j.folder, files: list)
        let dir = URL(fileURLWithPath: j.directory, isDirectory: true)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch { throw RPCError.io("Couldn't make \(j.directory): \(error.localizedDescription)") }
        let writer = FetchWriter(folder: dir, files: list)
        defer { writer.abandon() }
        let r = try await client().run(c, script, timeout: 3 * 3600) { writer.take($0) }
        if let e = writer.failure { throw RPCError.io("Couldn't write the results: \(e)") }
        if r.first("missing") != nil { throw ClusterError("no_output", "The job's folder is no longer on \(c.name).") }
        let left = r.sections.filter { $0.name == "large" }.compactMap { s -> (name: String, size: Int)? in
            guard let i = s.int(1), let n = s.int(2), list.indices.contains(i) else { return nil }
            return (list[i].name, n)
        }
        let done = change(id) { if !$0.state.isActive { $0.fetched = true } } ?? j
        return Fetched(job: done, files: writer.finished, left: left)
    }

    /// Takes a job off the list. Nothing is deleted, here or on the cluster, and it isn't cancelled.
    func forget(_ id: String) throws {
        _ = try job(id)
        jobs.removeAll { $0.id == id }
        seen[id] = nil; missed[id] = nil
        try saveJobs()
    }
}

/// Writes fetched files as they arrive: first under a name ending in ".part", so that a broken connection never leaves
/// half a result behind. The names are the ones that were asked for.
private final class FetchWriter: @unchecked Sendable {   // guarded by `lock`
    private let lock = NSLock()
    private let folder: URL
    private let files: [ClusterScript.Wanted]
    private var current: (index: Int, handle: FileHandle, left: Int)?
    private var names: [String] = []
    private var error: String?

    init(folder: URL, files: [ClusterScript.Wanted]) { self.folder = folder; self.files = files }
    var finished: [String] { lock.withLock { names } }
    var failure: String? { lock.withLock { error } }

    private func part(_ i: Int) -> URL { folder.appendingPathComponent(files[i].name + ".part") }

    func take(_ e: ClusterReplyReader.FileEvent) {
        lock.lock(); defer { lock.unlock() }
        guard error == nil else { return }
        do {
            switch e {
            case .begin(let i, let size):
                guard files.indices.contains(i), size <= files[i].limit, !names.contains(files[i].name) else { error = "the cluster sent something that was not asked for"; return }
                try Data().write(to: part(i))
                current = (i, try FileHandle(forWritingTo: part(i)), size)
            case .data(let d):
                try current?.handle.write(contentsOf: d)
                current?.left -= d.count
            case .end:
                guard let c = current else { return }
                current = nil
                try c.handle.close()
                guard c.left == 0 else { return }
                let to = folder.appendingPathComponent(files[c.index].name)
                if FileManager.default.fileExists(atPath: to.path) { try FileManager.default.removeItem(at: to) }
                try FileManager.default.moveItem(at: part(c.index), to: to)
                names.append(files[c.index].name)
            }
        } catch { self.error = error.localizedDescription }
    }

    func abandon() {
        lock.lock(); defer { lock.unlock() }
        guard let c = current else { return }
        current = nil
        try? c.handle.close()
        try? FileManager.default.removeItem(at: part(c.index))
    }
}
