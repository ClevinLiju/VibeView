import Foundation
import MolIO

/// Finds the programs VibeView runs (Gaussian, ORCA, Q-Chem, xtb, and helpers such as formchk, orca_2mkl, mpirun) and
/// the environment to start them in. One place for the app, the job queue and the runners: a path set in Settings ▸
/// Programs comes first, then the program's own variables, PATH, Homebrew, conda/mamba environments and the usual
/// install folders.
public enum ProgramLocator {
    /// Where an older VibeView installer put the xtb it downloaded.
    public static var managedDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VibeView")
    }

    /// UserDefaults key of the path set in Settings ▸ Programs ("" = find it automatically).
    public static func settingKey(_ p: QCProgram) -> String {
        switch p {
        case .gaussian: "vibeview.gaussianExecutablePath"
        case .orca: "vibeview.orcaExecutablePath"
        case .qchem: "vibeview.qchemExecutablePath"
        case .xtb: "vibeview.xtbExecutablePath"
        }
    }

    public static func savedPath(_ p: QCProgram) -> String? { UserDefaults.standard.string(forKey: settingKey(p)) }

    static let extraPathDirs = ["/opt/homebrew/bin", "/usr/local/bin"]
    static let condaRoots = ["miniconda3", "miniforge3", "mambaforge", "anaconda3", "micromamba"]

    /// PATH (from `env`) plus Homebrew's folders, without duplicates.
    public static func pathDirs(env: [String: String]) -> [String] {
        let fromEnv = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>(), out: [String] = []
        for d in fromEnv + extraPathDirs where !d.isEmpty && seen.insert(d).inserted { out.append(d) }
        return out
    }

    /// Folders searched for a helper program by name: PATH, conda/mamba environments, Homebrew, the managed xtb.
    public static func searchDirectories(for name: String = "") -> [String] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var dirs = pathDirs(env: ProcessInfo.processInfo.environment)
        for root in condaRoots {
            let envs = "\(home)/\(root)/envs"
            if let subs = try? fm.contentsOfDirectory(atPath: envs) { dirs += subs.sorted().map { "\(envs)/\($0)/bin" } }
            dirs.append("\(home)/\(root)/bin")
        }
        dirs.append(managedDirectory.appendingPathComponent("xtb/bin").path)
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// A helper program by name (an absolute path is checked as given).
    public static func find(_ name: String, extraDirectories: [String] = []) -> URL? {
        if name.contains("/") { return isExecutableFile(name) ? URL(fileURLWithPath: name) : nil }
        for d in extraDirectories + searchDirectories(for: name) {
            let p = (d as NSString).appendingPathComponent(name)
            if isExecutableFile(p) { return URL(fileURLWithPath: p) }
        }
        return nil
    }

    private static func globDirs(in parent: String, prefix: String, exe: String) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: parent) else { return [] }
        return names.filter { $0.lowercased().hasPrefix(prefix) }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { "\(parent)/\($0)/\(exe)" }
    }

    /// Where `p` is looked for, in order.
    public static func candidatePaths(_ p: QCProgram, settingsPath: String?, env: [String: String]) -> [String] {
        var c: [String] = []
        if let s = settingsPath?.trimmingCharacters(in: .whitespaces), !s.isEmpty { c.append((s as NSString).expandingTildeInPath) }
        let home = NSHomeDirectory()
        switch p {
        case .gaussian:
            if let d = env["GAUSS_EXEDIR"], !d.isEmpty { for part in d.split(separator: ":") { c += ["\(part)/g16", "\(part)/g09"] } }
            if let r = env["g16root"], !r.isEmpty { c.append("\(r)/g16/g16") }
            if let r = env["g09root"], !r.isEmpty { c.append("\(r)/g09/g09") }
            for d in pathDirs(env: env) { c += ["\(d)/g16", "\(d)/g09"] }
            c += ["/usr/local/g16/g16", "/opt/g16/g16", "/Applications/g16/g16"]
        case .orca:
            for d in pathDirs(env: env) { c.append("\(d)/orca") }
            c += globDirs(in: "\(home)/Library", prefix: "orca", exe: "orca")
            c += globDirs(in: "/Applications", prefix: "orca", exe: "orca")
            c += globDirs(in: "/opt", prefix: "orca", exe: "orca")
        case .qchem:
            if let q = env["QC"], !q.isEmpty { c.append("\(q)/bin/qchem") }
            for d in pathDirs(env: env) { c.append("\(d)/qchem") }
            c += ["/opt/qchem/bin/qchem", "/usr/local/qchem/bin/qchem"]
        case .xtb:
            if let x = env["VIBEVIEW_XTB"], !x.isEmpty { c.append(x) }
            if let x = env["XTBHOME"], !x.isEmpty { c += ["\(x)/bin/xtb", "\(x)/xtb"] }
            for d in pathDirs(env: env) { c.append("\(d)/xtb") }
            for m in condaRoots {
                c.append("\(home)/\(m)/bin/xtb")
                // Named conda environments, e.g. ~/miniconda3/envs/science/bin/xtb
                let envs = "\(home)/\(m)/envs"
                for e in ((try? FileManager.default.contentsOfDirectory(atPath: envs)) ?? []).sorted() { c.append("\(envs)/\(e)/bin/xtb") }
            }
            c.append(managedDirectory.appendingPathComponent("xtb/bin/xtb").path)
        }
        var seen = Set<String>()
        return c.filter { seen.insert($0).inserted }
    }

    static func isExecutableFile(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }

    /// The program's executable: the Settings path if it is one, else the first that exists.
    public static func locate(_ p: QCProgram, settingsPath: String? = nil, env: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let s = settingsPath ?? savedPath(p)
        for c in candidatePaths(p, settingsPath: s, env: env) where isExecutableFile(c) { return URL(fileURLWithPath: c) }
        return nil
    }

    /// Every place looked at, and whether the program is there (Settings ▸ Programs shows this).
    public static func candidates(_ p: QCProgram, settingsPath: String? = nil,
                                  env: [String: String] = ProcessInfo.processInfo.environment) -> [(path: String, found: Bool)] {
        candidatePaths(p, settingsPath: settingsPath ?? savedPath(p), env: env).map { ($0, isExecutableFile($0)) }
    }

    /// mpirun for parallel ORCA: next to ORCA first, then PATH.
    public static func mpirun(env: [String: String] = ProcessInfo.processInfo.environment, orca: URL? = nil) -> URL? {
        var dirs = pathDirs(env: env)
        if let o = orca { dirs.insert(o.deletingLastPathComponent().path, at: 0) }
        for d in dirs where isExecutableFile("\(d)/mpirun") { return URL(fileURLWithPath: "\(d)/mpirun") }
        return nil
    }

    public static func notFoundMessage(_ p: QCProgram) -> String { "\(p.title) not found \u{2014} set its path in Settings" }

    // MARK: Environments

    /// Base environment for GUI-launched children: a usable PATH.
    public static func baseEnvironment(extraDirs: [String] = []) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (extraDirs + pathDirs(env: env) + ["/usr/bin", "/bin"]).joined(separator: ":")
        return env
    }

    /// Gaussian's variables (GAUSS_EXEDIR, g16root/g09root, GAUSS_SCRDIR) filled in from the executable's location.
    public static func gaussianEnvironment(exe: URL, scratchSetting: String?, jobDirectory: URL) -> [String: String] {
        var env = baseEnvironment()
        let exeDir = exe.deletingLastPathComponent()
        if (env["GAUSS_EXEDIR"] ?? "").isEmpty { env["GAUSS_EXEDIR"] = exeDir.path }
        let name = exeDir.lastPathComponent
        if name == "g16", (env["g16root"] ?? "").isEmpty { env["g16root"] = exeDir.deletingLastPathComponent().path }
        if name == "g09", (env["g09root"] ?? "").isEmpty { env["g09root"] = exeDir.deletingLastPathComponent().path }
        if let s = scratchSetting?.trimmingCharacters(in: .whitespaces), !s.isEmpty {
            let p = (s as NSString).expandingTildeInPath
            try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
            env["GAUSS_SCRDIR"] = p
        } else if (env["GAUSS_SCRDIR"] ?? "").isEmpty {
            env["GAUSS_SCRDIR"] = jobDirectory.path
        }
        return env
    }
}

public struct ProcessOutput: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
}

public enum ProgramRunner {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var out = Data(), err = Data()
        var cancelled = false, timedOut = false
        func withLock<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    }

    public static func run(executable: URL, arguments: [String], workingDirectory: URL? = nil,
                           environment: [String: String]? = nil, stdin: String? = nil,
                           timeout: TimeInterval? = nil, throwOnFailure: Bool = true) async throws -> ProcessOutput {
        try await runStreaming(executable: executable, arguments: arguments, workingDirectory: workingDirectory,
                               environment: environment, stdin: stdin, timeout: timeout,
                               throwOnFailure: throwOnFailure, onOutput: { _ in })
    }

    /// `onOutput` receives chunks of stdout and stderr as they arrive.
    public static func runStreaming(executable: URL, arguments: [String], workingDirectory: URL? = nil,
                                    environment: [String: String]? = nil, stdin: String? = nil,
                                    timeout: TimeInterval? = nil, throwOnFailure: Bool = true,
                                    onOutput: @escaping @Sendable (String) -> Void) async throws -> ProcessOutput {
        try await runCore(executable: executable, arguments: arguments, workingDirectory: workingDirectory,
                          environment: environment, stdin: stdin, timeout: timeout, throwOnFailure: throwOnFailure,
                          onChunk: { _, d in if let s = String(data: d, encoding: .utf8) { onOutput(s) } })
    }

    /// Core runner: `onChunk(isStdout, data)` is called on a background queue for every chunk read.
    static func runCore(executable: URL, arguments: [String], workingDirectory: URL?,
                        environment: [String: String]?, stdin: String?,
                        timeout: TimeInterval?, throwOnFailure: Bool,
                        onStart: (@Sendable () -> Void)? = nil,
                        onChunk: @escaping @Sendable (Bool, Data) -> Void) async throws -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        if let environment { process.environment = environment }
        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = inPipe
        let state = State()

        // Stops the whole process tree: programs such as ORCA (and plain shells) start children that inherit
        // the output pipes, so signalling only the top process would leave them running and the pipes open.
        func kill(_ p: Process) {
            guard p.isRunning else { return }
            ProcessTree.terminate(root: p.processIdentifier)
        }

        let output: ProcessOutput = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessOutput, Error>) in
                let group = DispatchGroup()
                func reader(_ pipe: Pipe, isOut: Bool) {
                    group.enter()
                    DispatchQueue.global().async {
                        let h = pipe.fileHandleForReading
                        while true {
                            let d = h.availableData
                            if d.isEmpty { break }
                            state.withLock { if isOut { state.out.append(d) } else { state.err.append(d) } }
                            onChunk(isOut, d)
                        }
                        group.leave()
                    }
                }
                // Exit is observed through terminationHandler (called on a Foundation background queue) instead of
                // waitUntilExit(), which spins the calling thread's run loop; nothing here needs the main thread.
                let exited = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in exited.signal() }
                do { try process.run() } catch {
                    cont.resume(throwing: ComputeError.processFailed(code: -1, stderr: error.localizedDescription))
                    return
                }
                onStart?()
                reader(outPipe, isOut: true)
                reader(errPipe, isOut: false)
                DispatchQueue.global().async {
                    if let stdin, let d = stdin.data(using: .utf8) { try? inPipe.fileHandleForWriting.write(contentsOf: d) }
                    try? inPipe.fileHandleForWriting.close()
                }
                if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        if process.isRunning { state.withLock { state.timedOut = true }; kill(process) }
                    }
                }
                // Cancellation may have fired before the process started.
                if Task.isCancelled { state.withLock { state.cancelled = true }; kill(process) }
                DispatchQueue.global().async {
                    exited.wait()
                    // Output normally ends when the process exits. A stopped run (or a leftover grandchild that
                    // still holds the pipe) must not hold the result back indefinitely.
                    let stopped = state.withLock { state.cancelled || state.timedOut }
                    _ = group.wait(timeout: .now() + (stopped ? 3 : 30))
                    let (o, e, c, t) = state.withLock { (state.out, state.err, state.cancelled, state.timedOut) }
                    if c { cont.resume(throwing: ComputeError.cancelled); return }
                    if t { cont.resume(throwing: ComputeError.timeout); return }
                    cont.resume(returning: ProcessOutput(exitCode: process.terminationStatus,
                                                         stdout: String(decoding: o, as: UTF8.self),
                                                         stderr: String(decoding: e, as: UTF8.self)))
                }
            }
        } onCancel: {
            state.withLock { state.cancelled = true }
            kill(process)
        }
        if throwOnFailure && output.exitCode != 0 {
            throw ComputeError.processFailed(code: output.exitCode, stderr: output.stderr.isEmpty ? output.stdout : output.stderr)
        }
        return output
    }
}

/// Child-process lookup for stopping a whole process tree.
public enum ProcessTree {
    /// Terminates `root` and everything it started. Each process is paused (SIGSTOP) as it is found, so
    /// nothing in the tree can start new children while it is being collected — otherwise a child forked
    /// at the moment of cancellation escapes as an orphan that keeps running and holds the output pipes.
    /// The tree then gets SIGTERM (with SIGCONT so it can act on it) and SIGKILL two seconds later.
    public static func terminate(root: pid_t) {
        var tree: [pid_t] = []
        var seen = Set<pid_t>()
        var frontier = [root]
        for pass in 0..<2 {
            if pass == 1 {
                usleep(20_000)                     // a fork in flight when its parent stopped lands now
                frontier = tree
            }
            while let p = frontier.popLast(), tree.count < 4096 {
                if seen.insert(p).inserted {
                    Foundation.kill(p, SIGSTOP)
                    tree.append(p)
                }
                frontier += children(of: p).filter { !seen.contains($0) }
            }
        }
        // Start times identify the processes: a pid that exited and was reused by another program within the
        // two seconds must not get the SIGKILL.
        let started = tree.map(startTime)
        for pid in tree { Foundation.kill(pid, SIGTERM); Foundation.kill(pid, SIGCONT) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            for (pid, t) in zip(tree, started) where t != nil && startTime(pid) == t { Foundation.kill(pid, SIGKILL) }
        }
    }

    /// When the process started (seconds and microseconds packed), nil when it no longer exists.
    static func startTime(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return UInt64(info.pbi_start_tvsec) << 20 | UInt64(info.pbi_start_tvusec)
    }

    static func children(of pid: pid_t) -> [pid_t] {
        var buf = [pid_t](repeating: 0, count: 256)
        let bytes = buf.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return [] }
        // proc_listchildpids returns the number of pids on recent systems and bytes on older ones.
        let n = min(Int(bytes) > buf.count ? Int(bytes) / MemoryLayout<pid_t>.size : Int(bytes), buf.count)
        return Array(buf.prefix(n)).filter { $0 > 0 }
    }
}
