import Foundation

public enum ProgramLocator {
    /// `~/Library/Application Support/VibeView/` (macOS) or `$XDG_DATA_HOME/VibeView` (Linux, default
    /// `~/.local/share/VibeView`): where the installer puts helper programs such as xtb.
    public static var managedDirectory: URL {
        #if os(Linux)
        if let xdg = ProcessInfo.processInfo.environment["XDG_DATA_HOME"], xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg).appendingPathComponent("VibeView")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/VibeView")
        #else
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VibeView")
        #endif
    }

    public static func searchDirectories(for name: String = "") -> [String] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var dirs: [String] = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        #if os(Linux)
        // Apps started from the desktop launcher don't read ~/.bashrc, where programs like ORCA are often
        // put on the PATH (export PATH="$HOME/orca_6_1_1:$PATH"); add the PATH of the user's shell too.
        dirs += UserShellPath.directories
        let condaRoots = ["\(home)/miniconda3", "\(home)/miniforge3", "\(home)/anaconda3", "\(home)/mambaforge",
                          "\(home)/micromamba", "\(home)/.conda", "\(home)/.local/share/mamba",
                          "/opt/conda", "/opt/miniconda3", "/opt/miniforge3", "/opt/anaconda3"]
        #else
        let condaRoots = ["miniconda3", "miniforge3", "anaconda3", "mambaforge", "micromamba"].map { "\(home)/\($0)" }
        #endif
        for root in condaRoots {
            let envs = "\(root)/envs"
            if let subs = try? fm.contentsOfDirectory(atPath: envs) {
                dirs += subs.sorted().map { "\(envs)/\($0)/bin" }
            }
            dirs.append("\(root)/bin")
        }
        #if os(Linux)
        dirs += ["\(home)/.local/bin", "\(home)/bin", "/usr/local/bin", "/usr/bin", "/opt/xtb/bin", "/opt/orca",
                 "/home/linuxbrew/.linuxbrew/bin", "/snap/bin"]
        // Program directories under /opt (e.g. /opt/xtb-6.7.1/bin, /opt/orca_6_0_1).
        if let subs = try? fm.contentsOfDirectory(atPath: "/opt") {
            for sub in subs.sorted() where !name.isEmpty ? sub.lowercased().hasPrefix(name.lowercased()) : true {
                dirs += ["/opt/\(sub)/bin", "/opt/\(sub)"]
            }
        }
        #else
        dirs += ["/opt/homebrew/bin", "/usr/local/bin"]
        #endif
        // Programs VibeView installed itself (scripts/install.sh puts xtb here when none was found).
        dirs.append(ProgramLocator.managedDirectory.appendingPathComponent("xtb/bin").path)
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public static func find(_ name: String, extraDirectories: [String] = []) -> URL? {
        let fm = FileManager.default
        if name.contains("/") { return fm.isExecutableFile(atPath: name) ? URL(fileURLWithPath: name) : nil }
        for d in extraDirectories + searchDirectories(for: name) {
            let p = (d as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue, fm.isExecutableFile(atPath: p) {
                return URL(fileURLWithPath: p)
            }
        }
        return nil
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
enum ProcessTree {
    /// Terminates `root` and everything it started. Each process is paused (SIGSTOP) as it is found, so
    /// nothing in the tree can start new children while it is being collected — otherwise a child forked
    /// at the moment of cancellation escapes as an orphan that keeps running and holds the output pipes.
    /// The tree then gets SIGTERM (with SIGCONT so it can act on it) and SIGKILL two seconds later.
    static func terminate(root: pid_t) {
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
        for pid in tree { Foundation.kill(pid, SIGTERM); Foundation.kill(pid, SIGCONT) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            for pid in tree where Foundation.kill(pid, 0) == 0 { Foundation.kill(pid, SIGKILL) }
        }
    }

    static func children(of pid: pid_t) -> [pid_t] {
        #if os(Linux)
        // /proc/<pid>/task/<tid>/children lists the children of each thread (CONFIG_PROC_CHILDREN, standard on
        // Ubuntu). Fall back to scanning /proc/*/stat for the parent pid when it is unavailable.
        let fm = FileManager.default
        var result: [pid_t] = []
        var haveChildrenFiles = false
        if let tids = try? fm.contentsOfDirectory(atPath: "/proc/\(pid)/task") {
            for tid in tids {
                guard let s = try? String(contentsOfFile: "/proc/\(pid)/task/\(tid)/children", encoding: .utf8) else { continue }
                haveChildrenFiles = true
                result += s.split(whereSeparator: { $0 == " " || $0 == "\n" }).compactMap { pid_t($0) }
            }
        }
        if haveChildrenFiles { return result.filter { $0 > 0 } }
        guard let entries = try? fm.contentsOfDirectory(atPath: "/proc") else { return [] }
        for e in entries {
            guard let child = pid_t(e),
                  let stat = try? String(contentsOfFile: "/proc/\(e)/stat", encoding: .utf8),
                  let close = stat.lastIndex(of: ")") else { continue }
            // Fields after "comm)": state ppid ...
            let fields = stat[stat.index(after: close)...].split(separator: " ")
            if fields.count > 1, pid_t(fields[1]) == pid { result.append(child) }
        }
        return result
        #else
        var buf = [pid_t](repeating: 0, count: 256)
        let bytes = buf.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return [] }
        // proc_listchildpids returns the number of pids on recent systems and bytes on older ones.
        let n = min(Int(bytes) > buf.count ? Int(bytes) / MemoryLayout<pid_t>.size : Int(bytes), buf.count)
        return Array(buf.prefix(n)).filter { $0 > 0 }
        #endif
    }
}

#if os(Linux)
/// The PATH of the user's shell. Apps started from the desktop launcher don't read ~/.bashrc, where programs like
/// ORCA are often put on the PATH, so program lookups add these directories.
public enum UserShellPath {
    /// The PATH an interactive login shell of the user sets up (from ~/.bashrc, ~/.profile, ~/.zshrc…), read once.
    /// Empty when it can't be read within a few seconds. Start it early with `warmUp()` (it runs the shell).
    public static let directories: [String] = readShellPath()

    /// Reads `directories` in the background so the first program lookup does not wait for the shell.
    public static func warmUp() {
        DispatchQueue.global(qos: .utility).async { _ = directories }
    }

    /// Runs `shell` (default: the user's $SHELL) as an interactive login shell and returns its PATH. `home`
    /// overrides HOME (checks use it with a test ~/.profile).
    static func readShellPath(shell override: String? = nil, home: String? = nil) -> [String] {
        var env = ProcessInfo.processInfo.environment
        if override == nil, env["VIBEVIEW_NO_SHELL_PATH"] != nil { return [] }
        if let home { env["HOME"] = home; env["ENV"] = nil; env["BASH_ENV"] = nil }
        var shell = override ?? env["SHELL"] ?? "/bin/bash"
        if !FileManager.default.isExecutableFile(atPath: shell) { shell = "/bin/bash" }
        let marker = "__VIBEVIEW_PATH__"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        // -i reads ~/.bashrc / ~/.zshrc, -l reads ~/.profile; the markers skip anything the rc files print.
        p.arguments = ["-ilc", "printf '\(marker)%s\(marker)' \"$PATH\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        p.environment = env
        do { try p.run() } catch { return [] }
        let done = DispatchSemaphore(value: 0)
        let box = DataBox()
        DispatchQueue.global().async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + 4) == .timedOut {
            p.terminate()
            return []
        }
        p.waitUntilExit()
        let text = String(decoding: box.data, as: UTF8.self)
        let parts = text.components(separatedBy: marker)
        guard parts.count >= 3 else { return [] }
        let home = env["HOME"] ?? NSHomeDirectory()
        return parts[1].split(separator: ":").map { d in
            d == "~" ? home : d.hasPrefix("~/") ? home + d.dropFirst(1) : String(d)
        }
    }

    private final class DataBox: @unchecked Sendable { var data = Data() }

}
#endif
