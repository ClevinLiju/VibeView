import Foundation

/// Where a job on a cluster stands.
public enum ClusterJobState: String, Codable, Sendable {
    /// Sent, but the connection was lost before the cluster answered with a job number.
    case unconfirmed
    case queued, running
    case finished, failed, cancelled
    /// The queue, the accounting and the job's folder know nothing of its end.
    case lost

    public var isActive: Bool { self == .unconfirmed || self == .queued || self == .running }
}

public struct ClusterJobStatus: Sendable, Equatable {
    public var state: ClusterJobState
    /// Why it waits, or how it ended, in words for the user; "" when there is nothing to add.
    public var reason: String
    public init(_ state: ClusterJobState, _ reason: String = "") { self.state = state; self.reason = reason }
}

/// Reads what the queue systems print. Job state codes: squeue(1), sacct(1) "JOB STATE CODES"; PBS Professional
/// "Job States" and its exit codes (src/include/job.h, JOB_EXEC_*); Torque "Job exit status".
public enum ClusterQueue {
    /// The job number in the answer of sbatch --parsable ("65541" or "65541;cluster") or qsub ("123.server"). Sites
    /// print other lines around it.
    public static func jobId(_ text: String, _ scheduler: ClusterScheduler) -> String? {
        for l in text.split(whereSeparator: \.isNewline).reversed() {
            var s = l.trimmingCharacters(in: .whitespaces)
            if scheduler == .slurm {
                if let r = s.range(of: "Submitted batch job ") { s = String(s[r.upperBound...]) }
                s = String(s.prefix(while: { $0 != ";" && $0 != " " }))
            }
            if ClusterRules.isJobId(s, scheduler) { return s }
        }
        return nil
    }

    // MARK: Slurm

    /// `squeue -o '%i|%T|%M|%r'`: {job: (state, reason)}.
    public static func squeue(_ text: String) -> [String: (state: String, reason: String)] {
        var out: [String: (state: String, reason: String)] = [:]
        for l in text.split(whereSeparator: \.isNewline).prefix(20_000) {
            let f = l.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count == 4, ClusterRules.isJobId(f[0], .slurm), isStateWord(f[1]) else { continue }
            out[f[0]] = (f[1], f[3])
        }
        return out
    }

    /// `sacct -n -P --format=JobIDRaw,State,ExitCode,Elapsed`. The job's own line counts; its steps ("65541.batch") only
    /// tell that memory ran out, which the job's line of older versions doesn't.
    public static func sacct(_ text: String) -> [String: (state: String, exit: Int, signal: Int)] {
        var out: [String: (state: String, exit: Int, signal: Int)] = [:]
        var memory = Set<String>()
        for l in text.split(whereSeparator: \.isNewline).prefix(20_000) {
            let f = l.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count >= 3 else { continue }
            let id = f[0].split(separator: ".", maxSplits: 1).map(String.init)
            // "CANCELLED by 1000"
            guard let job = id.first, ClusterRules.isJobId(job, .slurm), let word = f[1].split(separator: " ").first.map(String.init), isStateWord(word) else { continue }
            if word == "OUT_OF_MEMORY" { memory.insert(job) }
            guard id.count == 1 else { continue }
            let code = f[2].split(separator: ":").map { Int($0) ?? 0 }
            out[job] = (word, code.first ?? 0, code.count > 1 ? code[1] : 0)
        }
        for j in memory where out[j]?.state == "FAILED" { out[j]?.state = "OUT_OF_MEMORY" }
        return out
    }

    private static func isStateWord(_ s: String) -> Bool { (2...30).contains(s.utf8.count) && s.utf8.allSatisfy { (65...90).contains($0) || $0 == 95 } }

    static func slurm(_ state: String, reason: String, exit: Int = 0, signal: Int = 0) -> ClusterJobStatus? {
        switch state {
        case "PENDING": return .init(.queued, waiting(reason))
        case "CONFIGURING": return .init(.queued, "the nodes are being prepared")
        case "REQUEUED", "REQUEUE_FED": return .init(.queued, "put back into the queue")
        case "REQUEUE_HOLD", "SPECIAL_EXIT", "RESV_DEL_HOLD": return .init(.queued, "put back into the queue and held")
        case "RUNNING", "RESIZING", "SIGNALING": return .init(.running)
        case "SUSPENDED", "STOPPED": return .init(.running, "suspended by the cluster")
        case "COMPLETING", "STAGE_OUT": return .init(.running, "ending")
        case "COMPLETED": return .init(.finished)
        case "FAILED": return .init(.failed, signal > 0 ? "stopped by signal \(signal)" : "ended with exit code \(exit)")
        case "TIMEOUT": return .init(.failed, "stopped at its wall time")
        case "OUT_OF_MEMORY": return .init(.failed, "stopped because it used more memory than it asked for")
        case "CANCELLED": return .init(.cancelled)
        case "NODE_FAIL": return .init(.failed, "a node of the cluster failed")
        case "BOOT_FAIL": return .init(.failed, "a node of the cluster did not start")
        case "DEADLINE": return .init(.failed, "stopped at its deadline")
        case "PREEMPTED": return .init(.failed, "stopped to make room for another job")
        case "REVOKED": return .init(.failed, "withdrawn: another cluster started it")
        default: return nil
        }
    }

    /// The common pending reasons in words, with Slurm's own word (squeue(1) "JOB REASON CODES").
    static func waiting(_ reason: String) -> String {
        let words: [String: String] = [
            "Priority": "other jobs come first", "Resources": "waiting for free nodes", "Dependency": "waiting for another job",
            "BeginTime": "its start time has not come", "JobHeldUser": "held by you", "JobHeldAdmin": "held by an administrator",
            "PartitionTimeLimit": "asks for more time than the partition allows", "PartitionNodeLimit": "asks for more nodes than the partition allows",
            "ReqNodeNotAvail": "the nodes it needs are not available", "PartitionDown": "the partition is down", "PartitionInactive": "the partition is inactive",
            "BadConstraints": "no node can satisfy it", "QOSMaxJobsPerUserLimit": "you have as many jobs running as allowed",
        ]
        let r = ServerText.line(reason, max: 160)
        let key = String(r.prefix(while: { $0 != "," && $0 != " " }))
        if key.isEmpty || key == "None" { return "" }
        return words[key].map { "\($0) (\(key))" } ?? r
    }

    // MARK: PBS

    /// `qstat -f`: {job: attributes}. Long values go on in lines that start with a tab.
    public static func qstat(_ text: String) -> [String: [String: String]] {
        var out: [String: [String: String]] = [:]
        var job: String?, key: String?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(400_000) {
            let l = raw.hasSuffix("\r") ? raw.dropLast() : raw
            if l.hasPrefix("Job Id:") {
                let id = l.dropFirst(7).trimmingCharacters(in: .whitespaces)
                job = ClusterRules.isJobId(id, .pbspro) ? id : nil
                key = nil
                if let j = job { out[j] = [:] }
            } else if let j = job {
                if l.hasPrefix("\t") {
                    if let k = key, let v = out[j]?[k], v.utf8.count < 4000 { out[j]?[k] = v + l.dropFirst() }
                } else if l.hasPrefix(" "), let eq = l.range(of: " = ") {
                    let k = l[..<eq.lowerBound].trimmingCharacters(in: .whitespaces)
                    // Variable_List and the like are long and not needed.
                    key = ["job_state", "Exit_status", "exit_status", "comment", "substate"].contains(k) ? k : nil
                    if let k = key { out[j]?[k] = String(l[eq.upperBound...]) }
                } else { key = nil }
            }
        }
        return out
    }

    /// The entry of a job; qsub and qstat may name the server differently, the number is the same.
    static func entry(_ all: [String: [String: String]], _ id: String) -> [String: String]? {
        if let e = all[id] { return e }
        let n = id.prefix(while: { $0 != "." })
        let same = all.filter { $0.key.prefix(while: { $0 != "." }) == n }
        return same.count == 1 ? same.first?.value : nil
    }

    static func pbs(_ a: [String: String], torque: Bool) -> ClusterJobStatus? {
        let comment = ServerText.line(a["comment"] ?? "", max: 200)
        switch a["job_state"]?.trimmingCharacters(in: .whitespaces) {
        case "Q": return .init(.queued, comment)
        case "H": return .init(.queued, comment.isEmpty ? "held" : "held: \(comment)")
        case "W": return .init(.queued, comment.isEmpty ? "its start time has not come" : comment)
        case "T": return .init(.queued, "being moved to another queue")
        case "M": return .init(.queued, "moved to another server")
        case "R", "B": return .init(.running)
        case "S", "U": return .init(.running, "suspended by the cluster")
        case "E": return .init(.running, "ending")
        case "F", "C", "X":
            guard let text = a["Exit_status"] ?? a["exit_status"], let code = Int(text.trimmingCharacters(in: .whitespaces)) else {
                // Deleted before it ran: no exit status.
                return .init(.cancelled, "it never ran")
            }
            return ended(code, torque: torque)
        default: return nil
        }
    }

    static func ended(_ code: Int, torque: Bool) -> ClusterJobStatus {
        if code == 0 { return .init(.finished) }
        if code < 0 {
            let limits: [Int: String] = torque
                ? [-10: "stopped because it used more memory than it asked for", -11: "stopped at its wall time", -12: "stopped at its processor time"]
                : [-24: "stopped because it used more cores than it asked for", -25: "stopped because it used more cores than it asked for",
                   -26: "stopped because it used more memory than it asked for", -27: "stopped because it used more memory than it asked for",
                   -28: "stopped at its processor time", -29: "stopped at its wall time"]
            return .init(.failed, limits[code] ?? "the queue system could not run it (code \(code))")
        }
        // 128 + n or 256 + n: ended by signal n.
        if code > 256 { return .init(.failed, "stopped by signal \(code - 256)") }
        if code > 128, code < 193 { return .init(.failed, "stopped by signal \(code - 128)") }
        return .init(.failed, "ended with exit code \(code)")
    }

    // MARK: A job

    public struct Seen: Sendable, Equatable {
        /// What the queue or the accounting says; nil: it doesn't know the job.
        public var queue: ClusterJobStatus?
        /// The queue system could not be asked: nothing follows from its silence.
        public var queueSilent: Bool
        public var exitCode: Int?
        public var folderMissing: Bool
        public var log: String
        public init(queue: ClusterJobStatus?, queueSilent: Bool = false, exitCode: Int? = nil, folderMissing: Bool = false, log: String = "") {
            self.queue = queue; self.queueSilent = queueSilent; self.exitCode = exitCode; self.folderMissing = folderMissing; self.log = log
        }
    }

    /// Everything known about a job put together; nil: no news (keep the last state, ask again).
    public static func resolve(_ s: Seen, askedToCancel: Bool = false) -> ClusterJobStatus? {
        let why = limit(s.log)
        if var q = s.queue {
            if q.state == .failed, let why, q.reason.hasPrefix("stopped by signal") || q.reason.hasPrefix("ended with") { q.reason = why }
            else if q.state == .failed, askedToCancel, q.reason.hasPrefix("stopped by signal") { q = .init(.cancelled) }
            else if q.state == .cancelled, let why, !askedToCancel { q = .init(.failed, why) }
            return q
        }
        if let e = s.exitCode { return e == 0 ? .init(.finished) : .init(.failed, why ?? "ended with exit code \(e)") }
        if s.queueSilent { return nil }
        if askedToCancel { return .init(.cancelled) }
        if let why { return .init(.failed, why) }
        return .init(.lost, s.folderMissing ? "neither the queue nor the job's folder is there any more"
                     : "the queue has forgotten it, and it left no exit code: it was probably stopped from outside")
    }

    /// The reason the queue system wrote into the job's log: Slurm "slurmstepd: error: *** JOB 7 ON n1 CANCELLED AT … DUE TO
    /// TIME LIMIT ***", "Detected 1 oom_kill event"; PBS "=>> PBS: job killed: walltime 3610 exceeded limit 3600".
    static func limit(_ log: String) -> String? {
        for l in log.split(whereSeparator: \.isNewline).reversed() {
            let t = l.lowercased()
            if t.contains("slurm") && t.contains("due to time limit") || t.contains("pbs: job killed: walltime") { return "stopped at its wall time" }
            if t.contains("slurm") && (t.contains("oom-kill") || t.contains("oom_kill")) || t.contains("pbs: job killed: mem")
                || t.contains("pbs: job killed: vmem") || t.contains("pbs: job killed: pmem") { return "stopped because it used more memory than it asked for" }
            if t.contains("slurm") && t.contains("due to preemption") { return "stopped to make room for another job" }
        }
        return nil
    }

    public struct Poll: Sendable, Equatable {
        public var status: ClusterJobStatus?
        public var remoteId: String?
        /// Bytes of the output and where they start in the file.
        public var tail: Data
        public var tailStart: Int
        public var folderMissing: Bool
        public var folderHere: Bool
        public var log: String
    }

    /// The answer to ClusterScript.poll, for each of its jobs. `asked`: whether the user cancelled job i.
    public static func readPoll(_ r: ClusterReplyReader.Reply, _ jobs: [ClusterScript.Watch], _ scheduler: ClusterScheduler, asked: [Bool]) -> (jobs: [Poll], trouble: String?) {
        var trouble: String?
        var known: [String: ClusterJobStatus] = [:]
        var silent = false
        switch scheduler {
        case .slurm:
            if let q = r.first("squeue") {
                // "Invalid job id specified": the only job asked about has left the queue.
                if q.int(1) != 0, q.text.range(of: "invalid job id", options: .caseInsensitive) == nil { silent = true; trouble = ServerText.line(q.text) }
                for (id, v) in squeue(q.text) { known[id] = slurm(v.state, reason: v.reason) }
            }
            if let a = r.first("sacct") {
                for (id, v) in sacct(a.text) where !(known[id]?.state.isActive ?? false) {
                    // The accounting may lag behind: a job it still calls running, but that squeue doesn't list, is on its way out.
                    if let s = slurm(v.state, reason: "", exit: v.exit, signal: v.signal) { known[id] = s.state.isActive ? .init(.running, "ending") : s }
                }
            }
        case .pbspro, .torque:
            if let q = r.first("qstat") {
                let all = qstat(q.text)
                for id in jobs.compactMap(\.remoteId) { if let e = entry(all, id) { known[id] = pbs(e, torque: scheduler == .torque) } }
                let gone = ["unknown job", "job has finished", "history"].contains { q.text.range(of: $0, options: .caseInsensitive) != nil }
                if q.int(1) != 0, all.isEmpty, !gone { silent = true; trouble = ServerText.line(q.text) }
            }
        }
        let out = jobs.indices.map { i -> Poll in
            let head = r.first("job", i)?.text ?? ""
            let missing = head.contains("folder=missing")
            var code: Int?
            for l in head.split(separator: "\n") where l.hasPrefix("exit=") { code = Int(l.dropFirst(5).trimmingCharacters(in: .whitespaces)) }
            let log = r.first("log", i)?.text ?? ""
            let id = jobs[i].remoteId ?? r.first("id", i).flatMap { jobId($0.text, scheduler) }
            var status: ClusterJobStatus?
            if let id = jobs[i].remoteId {
                status = resolve(Seen(queue: known[id], queueSilent: silent, exitCode: code, folderMissing: missing, log: log), askedToCancel: asked[i])
            }
            let tail = r.first("tail", i)
            return Poll(status: status, remoteId: id, tail: tail?.body ?? Data(), tailStart: tail?.int(2) ?? 0, folderMissing: missing,
                        folderHere: head.contains("folder=here"), log: ServerText.clean(log, max: 4000))
        }
        return (out, trouble)
    }
}
