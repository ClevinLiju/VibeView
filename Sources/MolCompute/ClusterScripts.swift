import Foundation

// One connection does everything a step needs: a POSIX shell script goes to `/bin/sh -s` through standard input. The
// commands stand in a function that runs in the last line, so a script that arrives only in part does nothing at all.
// The answers come between marker lines ("@@VV:<random>:<what>") that text printed by a login script or a program's
// output can't imitate; a missing "end" marker means that the connection was lost on the way.

public struct ClusterScript: Sendable, Equatable {
    public var text: String
    /// Random part of the marker lines.
    public var nonce: String

    static func random(_ bytes: Int) -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    /// What every script starts with. sbatch and qsub are often on PATH only after the profile files have run, which a
    /// login without a terminal doesn't do.
    private static func wrap(_ c: ClusterConfig, scheduler: Bool = true, _ body: [String]) -> ClusterScript {
        let nonce = random(12)
        var l = ["vv_main() {", "vv_say() { printf '\\n@@VV:\(nonce):%s\\n' \"$*\"; }"]
        if scheduler {
            let need = c.scheduler.submitProgram
            if !c.binPath.isEmpty { l.append("PATH=\(ShellQuote.single(c.binPath)):\"$PATH\"") }
            // Tried in a shell of its own first: a profile that this shell can't read would end it.
            l += ["if ! command -v \(need) > /dev/null 2>&1 && ( . /etc/profile; command -v \(need) ) < /dev/null > /dev/null 2>&1; then . /etc/profile < /dev/null > /dev/null 2>&1; fi",
                  "if ! command -v \(need) > /dev/null 2>&1; then vv_p=$(bash -lc 'command -v \(need)' < /dev/null 2> /dev/null | tail -n 1)",
                  "case \"$vv_p\" in /*) [ -x \"$vv_p\" ] && PATH=\"$PATH:${vv_p%/*}\" ;; esac; fi",
                  "if ! command -v \(need) > /dev/null 2>&1; then",
                  "for p in /opt/slurm/bin /usr/local/slurm/bin /opt/slurm/current/bin /cm/shared/apps/slurm/current/bin /opt/pbs/bin /usr/local/pbs/bin /opt/torque/bin /usr/local/torque/bin; do",
                  "if [ -x \"$p/\(need)\" ]; then PATH=\"$PATH:$p\"; break; fi", "done", "fi", "export PATH"]
        }
        l.append("vv_say begin")
        l.append("vv_base=\(ShellQuote.folder(c.folder))")
        l += body
        l += ["vv_say end", "}", "vv_main", ""]
        return ClusterScript(text: l.joined(separator: "\n"), nonce: nonce)
    }

    /// Test connection: who logged in, which queue system answers, whether the working folder can be written.
    public static func test(_ c: ClusterConfig) -> ClusterScript {
        wrap(c, [
            "vv_say user", "id -un",
            "vv_say scheduler",
            "if command -v sbatch > /dev/null 2>&1; then echo slurm; sbatch --version 2>&1 | head -n 1",
            "elif command -v qsub > /dev/null 2>&1; then v=$(qstat --version 2>&1 | head -n 3)",
            "case \"$v\" in *pbs_version*|*PBSPro*|*openpbs*) echo pbspro ;; *) echo torque ;; esac; printf '%s\\n' \"$v\"; fi",
            "vv_say folder",
            "if mkdir -p \"$vv_base\" 2>&1 && ( umask 077; echo test > \"$vv_base/.vibeview-test\" ) 2>&1 && [ -s \"$vv_base/.vibeview-test\" ]; then",
            "rm -f \"$vv_base/.vibeview-test\"; vv_say writable; ( cd \"$vv_base\" && pwd ); fi",
        ])
    }

    public struct Upload: Sendable, Equatable {
        public var name: String
        public var contents: String
        public init(name: String, contents: String) { self.name = name; self.contents = contents }
    }

    /// Writes `files` into the job's folder and submits job.sh there. The job id is also written on the cluster, before it is
    /// answered, so that a connection lost at the wrong moment doesn't lose the job; `key` tells whose id it is.
    /// The folder may exist, but not with a file that this job sends or writes (`outputs`): nothing is ever overwritten.
    public static func submit(_ c: ClusterConfig, folder: String, files: [Upload], outputs: [String] = [], key: String = "") throws -> ClusterScript {
        guard ClusterRules.isJobFolder(folder), outputs.allSatisfy(ClusterRules.isFileName), key.isEmpty || ClusterRules.isFileName(key), files.contains(where: { $0.name == ClusterTemplate.scriptName }),
              Set(files.map(\.name)).count == files.count else { throw ClusterError("bad_request", "the job's folder or files have names that can't be used") }
        var b = ["trap '' HUP", "exec 2>&1", "umask 077", "vv_fail() { vv_say failed; echo \"$1\"; vv_say end; exit 0; }",
                 "command -v \(c.scheduler.submitProgram) > /dev/null 2>&1 || vv_fail scheduler",
                 "vv_dir=\(ShellQuote.jobFolder(folder))", "vv_new=; [ -d \"$vv_dir\" ] || vv_new=1", "mkdir -p \"$vv_dir\" || vv_fail folder", "cd \"$vv_dir\" || vv_fail folder"]
        var names: [String] = []
        for n in files.map(\.name) + outputs + [ClusterTemplate.exitName, ClusterTemplate.logName, jobIdName] where !names.contains(n) { names.append(n) }
        guard names.allSatisfy(ClusterRules.isFileName) else { throw ClusterError("bad_request", "the job has file names that can't be used on the cluster") }
        b += ["for vv_n in \(names.map(ShellQuote.single).joined(separator: " ")); do if [ -e \"$vv_n\" ] || [ -L \"$vv_n\" ]; then vv_fail \"exists $vv_n\"; fi; done"]
        // When it can't be sent after all, the files written so far go again (none was there before), so that it can be sent
        // to the same folder once the trouble is mended.
        b += ["vv_undo() { rm -f \(files.map { ShellQuote.single($0.name) }.joined(separator: " ")); if [ -n \"$vv_new\" ]; then cd / && rmdir \"$vv_dir\"; fi; } 2> /dev/null"]
        for f in files {
            guard ClusterRules.isFileName(f.name) else { throw ClusterError("bad_request", "'\(ServerText.line(f.name))' can't be used as a file name on the cluster") }
            var t = f.contents.replacingOccurrences(of: "\r\n", with: "\n")
            guard !t.unicodeScalars.contains("\0"), !t.unicodeScalars.contains("\r") else { throw ClusterError("bad_request", "\(f.name) has characters that can't be sent") }
            guard t.utf8.count <= 64 << 20 else { throw ClusterError("bad_request", "\(f.name) is too long to be sent") }
            if !t.hasSuffix("\n") { t += "\n" }
            // Quoted delimiter: the text is taken as it is. Random, so no line of the text can end it.
            let mark = "VV_" + random(16)
            // The size is compared as well: a full disk or quota doesn't always make cat fail.
            b += ["cat > \(ShellQuote.single(f.name)) << '\(mark)' || { vv_undo; vv_fail write; }", t + mark,
                  "[ \"$(( $(wc -c < \(ShellQuote.single(f.name))) ))\" -eq \(t.utf8.count) ] || { vv_undo; vv_fail write; }"]
        }
        let parsable = c.scheduler == .slurm ? "sbatch --parsable" : "qsub"
        b += ["vv_out=$(\(parsable) \(ClusterTemplate.scriptName) 2>&1 < /dev/null); vv_code=$?",
              "if [ \"$vv_code\" -eq 0 ]; then printf '%s\\n' \"$vv_out\"\(key.isEmpty ? "" : " 'for \(key)'") > \(jobIdName)",
              // After a time-out the queue may have taken the job all the same: then it needs its files.
              "else case \"$vv_out\" in *[Tt]'imed out'*) ;; *) vv_undo ;; esac; fi",
              "vv_say \"submitted $vv_code\"", "printf '%s\\n' \"$vv_out\" | head -c 4000"]
        return wrap(c, b)
    }
    static let jobIdName = "vibeview.jobid"

    public struct Watch: Sendable, Equatable {
        public var folder: String
        /// nil: the answer to the submission got lost; vibeview.jobid tells.
        public var remoteId: String?
        public var outputName: String
        /// Bytes of the output already seen; nil: only its end.
        public var offset: Int?
        /// Set while the submission is unconfirmed: what lies in the folder counts only when its vibeview.jobid names this
        /// key, since a folder the user chose may hold an older job.
        public var key: String
        public init(folder: String, remoteId: String?, outputName: String, offset: Int?, key: String = "") {
            self.folder = folder; self.remoteId = remoteId; self.outputName = outputName; self.offset = offset; self.key = key
        }
    }
    public static let maxTail = 192 << 10

    /// The state of all jobs of the cluster in one go, and what is new in their outputs.
    public static func poll(_ c: ClusterConfig, _ jobs: [Watch]) throws -> ClusterScript {
        for j in jobs {
            guard ClusterRules.isJobFolder(j.folder), ClusterRules.isFileName(j.outputName), j.key.isEmpty || ClusterRules.isFileName(j.key), j.remoteId.map({ ClusterRules.isJobId($0, c.scheduler) }) ?? true
            else { throw ClusterError("bad_request", "a job has a name or number that can't be used") }
        }
        let ids = jobs.compactMap(\.remoteId)
        var b: [String] = []
        if !ids.isEmpty {
            switch c.scheduler {
            case .slurm:
                // Finished jobs leave squeue after some minutes; sacct is asked only about those that aren't waiting or running.
                b += ["vv_q=$(squeue -h -t all -j \(ids.joined(separator: ",")) -o '%i|%T|%M|%r' 2>&1); vv_code=$?",
                      "vv_say \"squeue $vv_code\"", "printf '%s\\n' \"$vv_q\" | head -c 200000", "vv_rest=",
                      "for i in \(ids.joined(separator: " ")); do",
                      // What follows "<line break><number>|" up to the next "|"
                      "vv_s=\"\n$vv_q\"; case \"$vv_s\" in *\"\n$i|\"*) vv_s=${vv_s#*\"\n$i|\"}; vv_s=${vv_s%%|*} ;; *) vv_s= ;; esac",
                      "case \"$vv_s\" in PENDING|CONFIGURING|RUNNING|COMPLETING|SUSPENDED|STOPPED|SIGNALING|STAGE_OUT|RESIZING|REQUEUED|REQUEUE_HOLD|REQUEUE_FED|RESV_DEL_HOLD|SPECIAL_EXIT) ;; *) vv_rest=\"$vv_rest,$i\" ;; esac",
                      "done",
                      "if [ -n \"$vv_rest\" ]; then vv_q=$(sacct -n -P -j \"${vv_rest#,}\" --format=JobIDRaw,State,ExitCode,Elapsed 2>&1); vv_code=$?",
                      "vv_say \"sacct $vv_code\"; printf '%s\\n' \"$vv_q\" | head -c 200000; fi"]
            case .pbspro:
                // Without job history (-x) a finished job is unknown to qstat.
                let list = ids.joined(separator: " ")
                b += ["vv_q=$(qstat -x -f \(list) 2>&1); vv_code=$?",
                      "case \"$vv_q\" in *'Job Id:'*) ;; *'not configured to maintain job history'*) vv_q=$(qstat -f \(list) 2>&1); vv_code=$? ;; esac",
                      "vv_say \"qstat $vv_code\"", "printf '%s\\n' \"$vv_q\" | head -c 2000000"]
            case .torque:   // here -x would print XML
                b += ["vv_q=$(qstat -f \(ids.joined(separator: " ")) 2>&1); vv_code=$?", "vv_say \"qstat $vv_code\"", "printf '%s\\n' \"$vv_q\" | head -c 2000000"]
            }
        }
        b += ["vv_job() {", "vv_say \"job $1\"",
              // Missing only where the folder around it is there: otherwise the disk may just not be mounted. A job that may
              // never have arrived has perhaps no folder around it either.
              "cd \"$2\" 2> /dev/null || { vv_p=${2%/*}; if [ -n \"$5\" ]; then while [ -n \"$vv_p\" ] && [ ! -d \"$vv_p\" ]; do vv_p=${vv_p%/*}; done; fi",
              "[ -n \"$vv_p\" ] && [ -d \"$vv_p\" ] && echo folder=missing; return 0; }",
              "echo folder=here",
              "if [ -n \"$5\" ]; then grep -q -x \"for $5\" \(jobIdName) 2> /dev/null || return 0; fi",
              "if [ -f \(ClusterTemplate.exitName) ]; then echo \"exit=$(head -c 20 \(ClusterTemplate.exitName))\"; fi",
              "if [ -f \(jobIdName) ]; then vv_say \"id $1\"; head -c 400 \(jobIdName); fi",
              "if [ -f \(ClusterTemplate.logName) ]; then vv_say \"log $1\"; tail -n 12 \(ClusterTemplate.logName) | head -c 4000; fi",
              "if [ -f \"$3\" ]; then vv_size=$(( $(wc -c < \"$3\") )); vv_from=$4",
              // A first look, a file that was started over, or more than fits: only the end.
              "if [ \"$vv_from\" -lt 0 ] || [ \"$vv_from\" -gt \"$vv_size\" ] || [ $((vv_size - vv_from)) -gt \(maxTail) ]; then vv_from=$((vv_size - \(maxTail))); [ \"$vv_from\" -ge 0 ] || vv_from=0; fi",
              "if [ \"$vv_size\" -gt \"$vv_from\" ]; then vv_say \"tail $1 $vv_from\"; tail -c \"+$((vv_from + 1))\" \"$3\" | head -c \(maxTail); fi; fi", "}"]
        for (i, j) in jobs.enumerated() { b.append("vv_job \(i) \(ShellQuote.jobFolder(j.folder)) \(ShellQuote.single(j.outputName)) \(j.offset ?? -1) \(ShellQuote.single(j.key))") }
        return wrap(c, scheduler: !ids.isEmpty, b)
    }

    public static func cancel(_ c: ClusterConfig, remoteId: String) throws -> ClusterScript {
        guard ClusterRules.isJobId(remoteId, c.scheduler) else { throw ClusterError("bad_request", "not a job number of \(c.scheduler.displayName)") }
        let program = c.scheduler == .slurm ? "scancel" : "qdel"
        return wrap(c, ["vv_out=$(\(program) \(remoteId) 2>&1 < /dev/null); vv_code=$?", "vv_say \"cancelled $vv_code\"", "printf '%s\\n' \"$vv_out\" | head -c 4000"])
    }

    /// The folders in `path` ("~", "/", or a path), to choose one; only names, and nothing hidden.
    public static func browse(_ c: ClusterConfig, path: String) throws -> ClusterScript {
        guard path == "~" || path == "/" || ClusterRules.isRemoteFolder(path) else { throw ClusterError("bad_request", ClusterRules.folderHelp) }
        let place = path == "~" ? "\"$HOME\"" : path == "/" ? "/" : ShellQuote.folder(path)
        return wrap(c, scheduler: false, [
            "cd \(place) 2> /dev/null || { vv_say missing; vv_say end; return 0; }",
            "vv_short() { case \"$1\" in \"$HOME\") echo '~' ;; \"$HOME\"/*) printf '~%s\\n' \"${1#\"$HOME\"}\" ;; *) printf '%s\\n' \"$1\" ;; esac; }",
            "vv_say here", "vv_short \"$(pwd)\"", "vv_say parent", "vv_short \"$(cd .. && pwd)\"", "[ -w . ] && vv_say writable",
            // The usual names for the large disks are often set only by the profile files.
            "vv_say places",
            "bash -lc 'printf \"%s\\n\" \"$SCRATCH\" \"$WORK\" \"$WORKDIR\" \"$PROJECT\"' < /dev/null 2> /dev/null | grep '^/' | head -n 8",
            "vv_say folders", "vv_n=0",
            "for vv_d in */; do [ -d \"$vv_d\" ] || continue; printf '%s\\n' \"${vv_d%/}\"; vv_n=$((vv_n + 1)); if [ \"$vv_n\" -ge \(maxFolders) ]; then vv_say more; break; fi; done",
        ])
    }
    public static let maxFolders = 2000

    public struct Wanted: Sendable, Equatable {
        public var name: String
        public var limit: Int
        public init(_ name: String, limit: Int) { self.name = name; self.limit = limit }
    }

    /// Sends the wanted files, each after a marker with its number in the list and its size. The names are ours: what
    /// else lies in the folder is not looked at.
    public static func fetch(_ c: ClusterConfig, folder: String, files: [Wanted]) throws -> ClusterScript {
        guard ClusterRules.isJobFolder(folder), files.allSatisfy({ ClusterRules.isFileName($0.name) }) else {
            throw ClusterError("bad_request", "the job has file names that can't be used")
        }
        var b = ["cd \(ShellQuote.jobFolder(folder)) 2> /dev/null || { vv_say missing; vv_say end; return 0; }",
                 "vv_send() {", "[ -f \"$2\" ] || return 0", "vv_size=$(( $(wc -c < \"$2\") ))",
                 "if [ \"$vv_size\" -gt \"$3\" ]; then vv_say \"large $1 $vv_size\"; return 0; fi",
                 "vv_say \"file $1 $vv_size\"", "head -c \"$vv_size\" \"$2\"", "}"]
        for (i, f) in files.enumerated() { b.append("vv_send \(i) \(ShellQuote.single(f.name)) \(f.limit)") }
        return wrap(c, scheduler: false, b)
    }
}

/// Takes the answer apart as it arrives. Text sections are kept (each up to a limit); a "file <i> <size>" section is
/// handed on byte by byte, whatever its bytes look like.
public final class ClusterReplyReader: @unchecked Sendable {   // guarded by `lock`
    public struct Section: Sendable, Equatable {
        public var words: [String]
        public var body: Data
        public var name: String { words.first ?? "" }
        public var text: String { String(decoding: body, as: UTF8.self) }
        public func int(_ i: Int) -> Int? { words.indices.contains(i) ? Int(words[i]) : nil }
    }
    public enum FileEvent: Sendable { case begin(index: Int, size: Int), data(Data), end }

    private let lock = NSLock()
    private let marker: Data
    private let maxText: Int
    private let onFile: (@Sendable (FileEvent) -> Void)?
    private var sections: [Section] = []
    private var pending = Data()
    private var remaining = 0           // bytes of the current file still to come
    private var text = 0
    private var broken = false

    public init(nonce: String, maxText: Int = 8 << 20, onFile: (@Sendable (FileEvent) -> Void)? = nil) {
        marker = Data("\n@@VV:\(nonce):".utf8); self.maxText = maxText; self.onFile = onFile
        pending = Data("\n".utf8)   // a marker may be the very first line
    }

    /// False when the answer is longer than agreed, or a file's bytes are not followed by a marker: stop reading.
    @discardableResult
    public func feed(_ d: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !broken else { return false }
        pending.append(d)
        while true {
            if remaining > 0 {
                guard !pending.isEmpty else { return true }
                let part = Data(pending.prefix(remaining))
                pending = Data(pending.dropFirst(part.count)); remaining -= part.count
                onFile?(.data(part))
                if remaining > 0 { return true }
                onFile?(.end)
            }
            guard let r = pending.range(of: marker) else {
                // Keep what could be the start of a marker.
                let keep = min(marker.count - 1, pending.count)
                add(Data(pending.dropLast(keep))); pending = Data(pending.suffix(keep))
                return !broken
            }
            guard let nl = pending[r.upperBound...].firstIndex(of: 10) else {
                if pending.count - (r.upperBound - pending.startIndex) > 200 { broken = true }
                return !broken
            }
            add(Data(pending[pending.startIndex..<r.lowerBound]))
            let words = String(decoding: pending[r.upperBound..<nl], as: UTF8.self).split(separator: " ").map(String.init)
            // The line break of the marker may also start the next one.
            pending = Data(pending[nl...])
            sections.append(Section(words: words, body: Data()))
            if sections.count > 100_000 { broken = true; return false }
            if words.first == "file", let onFile {
                guard words.count == 3, let i = Int(words[1]), let n = Int(words[2]), i >= 0, n >= 0 else { broken = true; return false }
                pending = Data(pending.dropFirst())
                onFile(.begin(index: i, size: n))
                remaining = n
                if n == 0 { onFile(.end) }
            }
        }
    }

    private func add(_ d: Data) {
        guard !d.isEmpty, !sections.isEmpty else { return }   // before the first marker: a login script's greeting
        if sections[sections.count - 1].name == "file", onFile != nil { broken = true; return }   // more or fewer bytes than announced
        text += d.count
        if text > maxText { broken = true; return }
        sections[sections.count - 1].body.append(d)
    }

    public struct Reply: Sendable {
        public var sections: [Section]
        /// The script ran to its end.
        public var complete: Bool
        public func first(_ name: String) -> Section? { sections.first { $0.name == name } }
        public func first(_ name: String, _ index: Int) -> Section? { sections.first { $0.name == name && $0.int(1) == index } }
    }

    public func finish() -> Reply {
        lock.lock(); defer { lock.unlock() }
        if !broken, remaining == 0 { add(pending); pending = Data() }
        var out = sections.map { s -> Section in
            var s = s
            if s.body.first == 10 { s.body = Data(s.body.dropFirst()) }   // the line break after the marker
            return s
        }
        let complete = !broken && remaining == 0 && out.last?.name == "end"
        if complete { out.removeLast() }
        return Reply(sections: out, complete: complete)
    }
}
