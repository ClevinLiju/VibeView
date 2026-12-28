import Foundation
import MolCompute

/// A made-up cluster for the self-test (and, in development builds, for trying the user interface): it stands in for
/// ssh.exe, checks the options it is given, plays the server's side of the login, and runs the script it receives with a
/// real POSIX shell. sbatch, squeue, sacct, scancel, qsub, qstat and qdel are small scripts that answer in the formats
/// of the Slurm, OpenPBS and Torque manual pages. Nothing here connects to anything.
struct FakeCluster: Sendable {
    /// bin/ (the queue system's programs), home/, jobs/<number>/ (what the queue knows), and the files below.
    let root: URL
    let shell: URL

    /// Git for Windows brings one; nil: the tests that need it are left out.
    static var posixShell: URL? {
        #if os(Windows)
        let folders = [ProcessInfo.processInfo.environment["ProgramFiles"], "C:\\Program Files"].compactMap { $0 }
        let all = folders.map { URL(fileURLWithPath: $0).appendingPathComponent("Git/usr/bin/sh.exe") }
        #else
        let all = [URL(fileURLWithPath: "/bin/sh")]
        #endif
        return all.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    init?(root: URL) {
        guard let s = Self.posixShell else { return nil }
        self.root = root; shell = s
    }

    var home: URL { root.appendingPathComponent("home", isDirectory: true) }

    private func set(_ name: String, _ text: String) { try? text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
    private func get(_ name: String) -> String {
        ((try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What goes wrong: "" (nothing), refused, unreachable, revoked, lost-before (the script never arrives), lost-half (only its
    /// first half does), lost-after (it runs, the answer is lost), lost-mid (half of the answer is), greeting (a login script that prints),
    /// full (disk), quota (files come out short), noscheduler, badpartition, slurmdown.
    func mode(_ m: String) { set("mode", m) }

    static let keys = ["AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f", "AAAAC3NzaC1lZDI1NTE5AAAAICAhIiMkJSYnKCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/"]
    func hostKey(_ i: Int) { set("hostkey", Self.keys[i]) }

    /// `flavour`: slurm, pbspro, torque. `automatic`: jobs move on by one step each time the queue is asked.
    func install(_ flavour: ClusterScheduler, automatic: Bool = false, sample: String = "") throws {
        let fm = FileManager.default
        for d in ["home", "jobs", "full", "quota"] { try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
        try? fm.removeItem(at: root.appendingPathComponent("bin"))
        try fm.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        for name in flavour == .slurm ? ["sbatch", "squeue", "sacct", "scancel"] : ["qsub", "qstat", "qdel"] { set("bin/" + name, Self.queue) }
        set("full/cat", "#!/bin/sh\necho 'cat: write error: No space left on device' >&2\nexit 1\n")
        set("quota/cat", "#!/bin/sh\nexec head -c 20\n")
        set("flavour", flavour.rawValue)
        set("automatic", automatic ? "yes" : "")
        set("sample", sample)
        mode(""); hostKey(0)
    }

    /// Puts a job into a state of its queue system ("RUNNING", "TIMEOUT"; "R", "F"), with the attributes given.
    func job(_ id: String, _ state: String, exit: String = "0:0", reason: String = "None", gone: Bool = false) {
        let n = "jobs/" + id.prefix { $0 != "." } + "/"
        set(n + "state", state); set(n + "exit", exit); set(n + "reason", reason); set(n + "gone", gone ? "yes" : "")
    }
    /// Every accounting record is gone as well.
    func forget(_ id: String) { try? FileManager.default.removeItem(at: root.appendingPathComponent("jobs/" + id.prefix { $0 != "." })) }
    func state(_ id: String) -> String { get("jobs/" + id.prefix { $0 != "." } + "/state") }
    var submitted: Int { Int(get("count")) ?? 0 }
    var logins: Int { self.get("logins").count }

    /// "~/a/b", or a name within the working folder.
    func jobFolder(_ s: String) -> URL { s.hasPrefix("~/") ? home.appendingPathComponent(String(s.dropFirst(2))) : home.appendingPathComponent("vibeview").appendingPathComponent(s) }

    // MARK: The ssh side

    var transport: SSHClient.Transport { { a, input, timeout, onOutput in try await run(a, input, timeout, onOutput) } }

    func run(_ a: [String], _ input: String, _ timeout: TimeInterval, _ onOutput: @escaping @Sendable (Data) -> Bool) async throws -> SSHClient.Exit {
        func fail(_ s: String) -> SSHClient.Exit { .init(code: 255, stderr: s + "\r\n") }
        var options: [String: String] = [:], port = "22", rest: [String] = [], i = 0
        while i < a.count {
            switch a[i] {
            case "-o":
                let kv = a[i + 1].split(separator: "=", maxSplits: 1).map(String.init)
                if options[kv[0]] == nil { options[kv[0]] = kv[1] }
                i += 2
            case "-p": port = a[i + 1]; i += 2
            case "-l", "-F": i += 2
            case "-T": i += 1
            case "--": rest = Array(a[(i + 1)...]); i = a.count
            default: return fail("unknown option -- \(a[i])")
            }
        }
        guard let host = rest.first, options["BatchMode"] == "yes", options["ForwardAgent"] == "no", options["ClearAllForwardings"] == "yes" else { return fail("made-up ssh: options missing") }
        set("logins", get("logins") + "x")
        let mode = get("mode")
        if mode == "unreachable" { return fail("ssh: connect to host \(host) port \(port): Connection timed out") }
        let name = port == "22" ? host : "[\(host)]:\(port)", key = "ssh-ed25519 " + get("hostkey")
        func paths(_ s: String?) -> [String] { (s ?? "").split(separator: "\"").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
        switch options["StrictHostKeyChecking"] {
        case "accept-new":
            guard options["PubkeyAuthentication"] == "no", options["PreferredAuthentications"] == "none", let f = paths(options["UserKnownHostsFile"]).first else { return fail("made-up ssh: the key must be read without logging in") }
            try? (name + " " + key + "\n").write(toFile: f.replacingOccurrences(of: "%%", with: "%"), atomically: true, encoding: .utf8)
            return fail("nobody@\(host): Permission denied (publickey,password).")
        case "yes":
            let known = paths(options["GlobalKnownHostsFile"]).last.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
            let mine = known.split(separator: "\n").filter { $0.hasPrefix(name + " ") }
            if mode == "revoked" { return fail("@    WARNING: REVOKED HOST KEY DETECTED!    @\r\nHost key verification failed.") }
            if mine.isEmpty { return fail("No ED25519 host key is known for \(name) and you have requested strict checking.\r\nHost key verification failed.") }
            if !mine.contains(where: { $0 == name + " " + key }) {
                return fail("@@@@@@@@@@@@@@@@@@@@\r\n@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @\r\n@@@@@@@@@@@@@@@@@@@@\r\nHost key for \(name) has changed and you have requested strict checking.\r\nHost key verification failed.")
            }
        default: return fail("made-up ssh: host keys must be checked")
        }
        if mode == "refused" { return fail("me@\(host): Permission denied (publickey,gssapi-keyex,gssapi-with-mic,password).") }
        if mode == "lost-before" { return fail("Connection reset by 192.0.2.7 port \(port)") }
        guard rest.dropFirst().joined(separator: " ") == "/bin/sh -s" else { return fail("made-up ssh: unexpected command") }

        // The server: home, PATH and the queue system's state are the made-up ones; the script is run as it came.
        // Git's shell writes C:/a as /c/a; PATH can't hold a colon.
        let p = root.path, drive = p.dropFirst().first == ":"
        var setup = "FAKE='\(drive ? "/" + p.prefix(1).lowercased() + p.dropFirst(2) : p[...].description)'\n"
        let special = ["full", "quota"].contains(mode) ? "$FAKE/\(mode):" : ""
        setup += "HOME=\"$FAKE/home\"; PATH=\"\(special)\(mode == "noscheduler" ? "" : "$FAKE/bin:")/usr/bin:/bin\"; export FAKE HOME PATH; cd \"$HOME\"\n"
        if mode == "greeting" { setup += "echo 'Welcome to the made-up cluster'; echo '@@VV:guess:end'\n" }
        let script = mode == "lost-half" ? String(decoding: Array(input.utf8).prefix(input.utf8.count / 2), as: UTF8.self) : input
        let out = Bytes()
        let e = try await SSHClient.process(shell)(["-s"], setup + script, timeout) { d in out.add(d); return true }
        let all = out.data
        switch mode {
        case "lost-half", "lost-after": return fail("client_loop: send disconnect: Connection reset by peer")
        case "lost-mid": _ = onOutput(Data(all.prefix(all.count / 2))); return fail("client_loop: send disconnect: Connection reset by peer")
        default:
            // In odd pieces, as a network brings them.
            var at = 0
            while at < all.count { let n = min(all.count - at, at % 2 == 0 ? 7 : 4096); if !onOutput(Data(all[at..<(at + n)])) { break }; at += n }
            return .init(code: e.code, stderr: e.stderr)
        }
    }

    private final class Bytes: @unchecked Sendable {   // guarded by `lock`
        private let lock = NSLock()
        private var d = Data()
        func add(_ x: Data) { lock.withLock { d.append(x) } }
        var data: Data { lock.withLock { d } }
    }

    // MARK: The queue systems

    private static let queue = #"""
    #!/bin/sh
    # A made-up queue system: jobs/<number>/{state,exit,reason,gone,dir} hold what it knows. Built-in commands of the
    # shell only where possible: on Windows every program it starts takes long.
    me=${0##*/}; J=$FAKE/jobs
    get() { R=; [ -f "$1" ] && { read -r R < "$1" || :; }; }   # the first line of a file
    get "$FAKE/flavour"; flavour=$R; get "$FAKE/mode"; mode=$R; get "$FAKE/automatic"; automatic=$R
    ended() { get "$J/$1/state"; case $R in PENDING|RUNNING|Q|R|H|E|COMPLETING) return 1 ;; esac; return 0; }
    # Automatic: waits, runs with a part of its output written, ends.
    step() {
      [ "$automatic" = yes ] || return 0
      ended "$1" && return 0
      get "$J/$1/polls"; n=$(( ${R:-0} + 1 )); echo $n > "$J/$1/polls"; get "$J/$1/dir"; d=$R; get "$FAKE/sample"; s=$R; size=$(( $(wc -c < "$s") ))
      if [ $n -ge 5 ]; then
        cat "$s" > "$d/job.out"; echo 0 > "$d/vibeview.exit"
        case $flavour in slurm) echo COMPLETED ;; pbspro) echo F ;; *) echo C ;; esac > "$J/$1/state"
      elif [ $n -ge 2 ]; then
        head -c $((size * (n - 1) / 4)) "$s" > "$d/job.out"
        case $flavour in slurm) echo RUNNING ;; *) echo R ;; esac > "$J/$1/state"; echo None > "$J/$1/reason"
      fi
    }
    submit() {
      [ -f "$1" ] || { echo "$me: script file $1 not found" >&2; exit 1; }
      [ "$mode" = badpartition ] && { echo 'sbatch: error: invalid partition specified: nope' >&2; echo 'sbatch: error: Batch job submission failed: Invalid partition name specified' >&2; exit 1; }
      get "$FAKE/count"; n=$(( ${R:-0} + 1 )); echo $n > "$FAKE/count"; id=$((4100 + n))
      mkdir "$J/$id"; echo "$PWD" > "$J/$id/dir"; echo 0:0 > "$J/$id/exit"
      if [ "$flavour" = slurm ]; then echo PENDING > "$J/$id/state"; echo Priority > "$J/$id/reason"
      else echo Q > "$J/$id/state"; echo 'Not Running: Insufficient amount of resource: ncpus' > "$J/$id/reason"; fi
    }
    case $me in
    sbatch)
      if [ "$1" = --version ]; then echo 'slurm 23.11.4'; exit 0; fi
      [ "$1" = --parsable ] || exit 2
      submit "$2"; echo "$id" ;;
    squeue)
      [ "$mode" = slurmdown ] && { echo 'slurm_load_jobs error: Unable to contact slurm controller (connect failure)' >&2; exit 1; }
      ids=$5; found=0; [ "$1 $2 $3 $4 $6 $7" = '-h -t all -j -o %i|%T|%M|%r' ] || { echo "squeue: unexpected options $*" >&2; exit 2; }
      IFS=,
      for id in $ids; do
        [ -d "$J/$id" ] || continue
        step "$id"; get "$J/$id/gone"; [ "$R" = yes ] && continue
        found=1; get "$J/$id/state"; state=$R; get "$J/$id/reason"; echo "$id|$state|1:23|$R"
      done
      case $ids in *,*) ;; *) [ $found = 1 ] || { echo 'slurm_load_jobs error: Invalid job id specified' >&2; exit 1; } ;; esac ;;
    sacct)
      [ "$mode" = slurmdown ] && { echo 'sacct: error: Slurm accounting storage is disabled' >&2; exit 1; }
      ids=$4; IFS=,
      for id in $ids; do
        [ -d "$J/$id" ] || continue
        get "$J/$id/state"; s=$R; get "$J/$id/exit"
        case $s in
        OOMSTEP) echo "$id|FAILED|0:125|00:10:01"; echo "$id.batch|OUT_OF_MEMORY|0:125|00:10:01" ;;
        CANCELLED) echo "$id|CANCELLED by 1000|0:0|00:10:01"; echo "$id.batch|CANCELLED|0:15|00:10:02" ;;
        *) echo "$id|$s|$R|00:10:01"; echo "$id.batch|$s|$R|00:10:01"; echo "$id.extern|COMPLETED|0:0|00:10:01" ;;
        esac
      done ;;
    scancel)
      ended "$1" && { echo "scancel: error: Kill job error on job id $1: Job/step already completing or completed" >&2; exit 1; }
      echo CANCELLED > "$J/$1/state" ;;
    qsub) submit "$1"; echo "$id.pbs01.example.org" ;;
    qstat)
      if [ "$1" = --version ]; then [ "$flavour" = pbspro ] && echo 'pbs_version = 22.05.11' || { echo 'Version: 6.1.3'; echo 'Commit: 0'; } >&2; exit 0; fi
      if [ "$1" = -x ]; then [ "$flavour" = pbspro ] || { echo '<Data></Data>'; exit 0; }; shift; fi
      [ "$1" = -f ] || exit 2
      shift; code=0
      for full in "$@"; do
        id=${full%%.*}
        [ -d "$J/$id" ] && step "$id"
        get "$J/$id/gone"
        if [ ! -d "$J/$id" ] || [ "$R" = yes ]; then echo "qstat: Unknown Job Id $full" >&2; code=153; continue; fi
        get "$J/$id/state"; s=$R; echo "Job Id: $full"; echo '    Job_Name = water'; echo "    job_state = $s"
        printf '    Variable_List = PBS_O_HOME=/home/me,PBS_O_LANG=C,\n\tPBS_O_PATH=/usr/bin:/bin,job_state = X\n'
        get "$J/$id/reason"; echo "    comment = $R"; get "$J/$id/exit"
        case $s in F) echo "    Exit_status = $R" ;; C) echo "    exit_status = $R" ;; esac
        echo
      done; exit $code ;;
    qdel)
      id=${1%%.*}
      [ -d "$J/$id" ] || { echo "qdel: Unknown Job Id $1" >&2; exit 1; }
      ended "$id" && { echo "qdel: Job has finished $1" >&2; exit 1; }
      [ "$flavour" = pbspro ] && echo F > "$J/$id/state" || echo C > "$J/$id/state"
      echo 271 > "$J/$id/exit" ;;
    esac
    """# + "\n"
}
