import Foundation

public enum ProgramLocator {
    /// Where VibeView keeps helper programs it installed itself, such as xtb (`<this>/xtb/bin`):
    /// `%APPDATA%\VibeView` on Windows (the Electron app's data folder), `~/Library/Application Support/VibeView`
    /// on macOS. `managedDirectoryOverride`, then `VIBEVIEW_MANAGED_DIR`, override it (tests, a custom data folder).
    nonisolated(unsafe) public static var managedDirectoryOverride: URL?
    public static var managedDirectory: URL {
        if let o = managedDirectoryOverride { return o }
        if let o = environmentValue("VIBEVIEW_MANAGED_DIR"), !o.isEmpty { return URL(fileURLWithPath: o, isDirectory: true) }
        #if os(Windows)
        let appData = environmentValue("APPDATA") ?? (NSHomeDirectory() + "\\AppData\\Roaming")
        return URL(fileURLWithPath: appData, isDirectory: true).appendingPathComponent("VibeView", isDirectory: true)
        #else
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VibeView")
        #endif
    }

    public static func searchDirectories(for name: String = "") -> [String] {
        #if os(Windows)
        var seenWin = Set<String>()
        return windowsSearchDirectories(for: name, env: ProcessInfo.processInfo.environment)
            .filter { !$0.isEmpty && seenWin.insert($0.lowercased()).inserted }
        #else
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var dirs: [String] = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        for root in ["miniconda3", "miniforge3", "anaconda3", "mambaforge", "micromamba"] {
            let envs = "\(home)/\(root)/envs"
            if let subs = try? fm.contentsOfDirectory(atPath: envs) {
                dirs += subs.sorted().map { "\(envs)/\($0)/bin" }
            }
            dirs.append("\(home)/\(root)/bin")
        }
        dirs += ["/opt/homebrew/bin", "/usr/local/bin"]
        // Programs VibeView installed itself (xtb).
        dirs.append(ProgramLocator.managedDirectory.appendingPathComponent("xtb/bin").path)
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
        #endif
    }

    public static func find(_ name: String, extraDirectories: [String] = []) -> URL? {
        #if os(Windows)
        // A path (absolute or relative): accept it as given, or with a PATHEXT extension appended.
        if name.contains("\\") || name.contains("/") || name.contains(":") {
            for c in candidateFileNames(name) where isExecutable(atPath: c) { return URL(fileURLWithPath: c) }
            return isExecutable(atPath: name) ? URL(fileURLWithPath: name) : nil
        }
        return find(name, inDirectories: extraDirectories + searchDirectories(for: name))
        #else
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
        #endif
    }
}

#if os(Windows)
import WinSDK

/// `taskkill /PID <pid> /T /F`: terminates a process and all its descendants that can still be found through
/// their parent process id. Waits at most 5 s. The fallback when the process could not be put in a job object.
func killProcessTreeWindows(pid: Int32) {
    let root = ProgramLocator.environmentValue("SystemRoot") ?? "C:\\Windows"
    let tk = Process()
    tk.executableURL = URL(fileURLWithPath: root + "\\System32\\taskkill.exe")
    tk.arguments = ["/PID", String(pid), "/T", "/F"]
    tk.standardInput = FileHandle.nullDevice
    tk.standardOutput = FileHandle.nullDevice
    tk.standardError = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    tk.terminationHandler = { _ in done.signal() }
    do { try tk.run() } catch { return }
    _ = done.wait(timeout: .now() + 5)
}

/// A Windows job object that holds a started program and, automatically, every process it starts (Gaussian's
/// l*.exe links, ORCA's orca_* helpers, mpiexec/smpd and the MPI ranks), even after their parent has exited, which
/// `taskkill /T` can no longer follow. `terminate()` stops the whole tree at once; closing the job (after the run,
/// or when the engine itself dies) kills whatever is left (JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE).
///
/// It also keeps a handle to the started process: Foundation's `Process` on Windows reports the exit only once the
/// output pipes are closed, so a helper that outlives the program (and holds the pipes) would hide the exit.
final class WindowsJobObject: @unchecked Sendable {
    private let lock = NSLock()
    private var job: HANDLE?
    private let process: HANDLE

    // PROCESS_SET_QUOTA | PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE
    private static let access = DWORD(0x0100 | 0x0001 | 0x1000 | 0x0010_0000)

    /// Creates a job and assigns process `pid` to it; nil when that fails (e.g. a parent job forbids nesting).
    init?(assigning pid: Int32) {
        guard let j = CreateJobObjectW(nil, nil) else { return nil }
        var info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        info.BasicLimitInformation.LimitFlags = DWORD(0x0000_2000)          // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        let set = SetInformationJobObject(j, JobObjectExtendedLimitInformation, &info,
                                          DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size))
        guard set, let proc = OpenProcess(Self.access, false, DWORD(bitPattern: pid)) else { _ = CloseHandle(j); return nil }
        guard AssignProcessToJobObject(j, proc) else { _ = CloseHandle(proc); _ = CloseHandle(j); return nil }
        job = j
        process = proc
        // Children the program started before it was in the job are not part of it: they are added here. From now on
        // new children (of any member) join by themselves.
        Self.assignDescendants(of: DWORD(bitPattern: pid), started: Self.creationTime(proc), to: j)
    }

    private static func creationTime(_ h: HANDLE) -> UInt64 {
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(h, &created, &exited, &kernel, &user) else { return 0 }
        return UInt64(created.dwHighDateTime) << 32 | UInt64(created.dwLowDateTime)
    }

    private static func assignDescendants(of root: DWORD, started: UInt64, to job: HANDLE) {
        guard let snap = CreateToolhelp32Snapshot(DWORD(0x0000_0002), 0), snap != INVALID_HANDLE_VALUE else { return }   // TH32CS_SNAPPROCESS
        defer { _ = CloseHandle(snap) }
        var children: [DWORD: [DWORD]] = [:]
        var e = PROCESSENTRY32W()
        e.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var more = Process32FirstW(snap, &e)
        while more {
            children[e.th32ParentProcessID, default: []].append(e.th32ProcessID)
            more = Process32NextW(snap, &e)
        }
        var seen: Set<DWORD> = [root]
        var queue: [(pid: DWORD, started: UInt64)] = [(root, started)]
        while let parent = queue.popLast() {
            for child in children[parent.pid] ?? [] where seen.insert(child).inserted {
                guard let h = OpenProcess(access, false, child) else { continue }
                defer { _ = CloseHandle(h) }
                // Older than its "parent": that process id was reused, and this is someone else's child.
                let t = creationTime(h)
                guard t >= parent.started else { continue }
                _ = AssignProcessToJobObject(job, h)
                queue.append((child, t))
            }
        }
    }

    /// Blocks until the started process itself has exited (its helpers may still run) and returns its exit code.
    func waitForProcessExit() -> Int32 {
        _ = WaitForSingleObject(process, INFINITE)
        var code: DWORD = 0
        return GetExitCodeProcess(process, &code) ? Int32(bitPattern: UInt32(code)) : -1
    }

    /// Terminates every process in the job.
    func terminate() {
        lock.lock(); defer { lock.unlock() }
        if let j = job { _ = TerminateJobObject(j, 1) }
    }

    /// Closes the job; processes still in it are killed.
    func close() {
        lock.lock(); defer { lock.unlock() }
        if let j = job { _ = CloseHandle(j); job = nil }
    }

    deinit {
        if let j = job { _ = CloseHandle(j) }
        _ = CloseHandle(process)
    }
}
#endif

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
        /// The process was started and (Windows) put in its job; before that there is nothing to stop.
        var launched = false
        #if os(Windows)
        var job: WindowsJobObject?
        /// Exit code seen through the job's process handle (Foundation may not have noticed the exit yet).
        var exitCode: Int32?
        #endif
        func withLock<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    }

    /// Starting a process makes its pipe ends inheritable for a moment (Windows: SetHandleInformation … CreateProcessW).
    /// Another program started in that moment inherits them too, and this one's output would only end when both have
    /// exited; so programs are started one at a time.
    private static let launchLock = NSLock()

    /// Runs a blocking wait on a queue of its own: a serial queue gets a thread whatever the global queue is doing, so
    /// many running programs, each with four waits, don't delay each other's start or anything else. (Not `Thread`:
    /// Foundation leaves the handle of every finished thread open on Windows.)
    private static func blocking(_ name: String, _ body: @escaping @Sendable () -> Void) {
        DispatchQueue(label: name).async(execute: body)
    }

    #if os(Windows)
    /// Foundation lets go of an ended process and its pipes only in `waitUntilExit()`, which gives the calling thread a
    /// run loop whose handles outlive the thread: one thread does it for every program.
    private final class Reaper: @unchecked Sendable {
        private static let shared = Reaper()
        private let lock = NSLock()
        private let ready = DispatchSemaphore(value: 0)
        private var ended: [Process] = []

        private init() {
            let t = Thread { [self] in
                while true {
                    ready.wait()
                    lock.withLock { ended.removeFirst() }.waitUntilExit()
                }
            }
            t.name = "ProgramRunner.reaper"
            t.start()
        }

        /// `p` has ended.
        static func release(_ p: Process) {
            shared.lock.withLock { shared.ended.append(p) }
            shared.ready.signal()
        }
    }
    #endif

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
        let out = UTF8Chunks(), err = UTF8Chunks()
        let result = try await runCore(executable: executable, arguments: arguments, workingDirectory: workingDirectory,
                                       environment: environment, stdin: stdin, timeout: timeout, throwOnFailure: throwOnFailure,
                                       onChunk: { isOut, d in
                                           let s = (isOut ? out : err).feed(d)
                                           if !s.isEmpty { onOutput(s) }
                                       })
        for s in [out.flush(), err.flush()] where !s.isEmpty { onOutput(s) }
        return result
    }

    /// Decodes a byte stream piece by piece: a character split between two chunks is held back until it is complete.
    private final class UTF8Chunks: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = Data()

        func feed(_ d: Data) -> String {
            lock.lock(); defer { lock.unlock() }
            pending.append(d)
            let b = [UInt8](pending.suffix(4))
            // The start of an unfinished multi-byte character among the last bytes, if any.
            var hold = 0
            for back in 1...4 where back <= b.count {
                let c = b[b.count - back]
                if c & 0xC0 == 0x80 { continue }
                let need = c >= 0xF0 ? 4 : c >= 0xE0 ? 3 : c >= 0xC0 ? 2 : 1
                if need > back { hold = back }
                break
            }
            let s = String(decoding: pending.dropLast(hold), as: UTF8.self)
            pending = Data(pending.suffix(hold))
            return s
        }

        func flush() -> String {
            lock.lock(); defer { lock.unlock() }
            defer { pending = Data() }
            return String(decoding: pending, as: UTF8.self)
        }
    }

    /// Core runner: `onChunk(isStdout, data)` is called on a background queue for every chunk read. Without `keepOutput`
    /// standard output is only handed on, not collected (files coming from a cluster can be large).
    static func runCore(executable: URL, arguments: [String], workingDirectory: URL?,
                        environment: [String: String]?, stdin: String?,
                        timeout: TimeInterval?, throwOnFailure: Bool, keepOutput: Bool = true,
                        onStart: (@Sendable () -> Void)? = nil,
                        onChunk: @escaping @Sendable (Bool, Data) -> Void) async throws -> ProcessOutput {
        #if os(Windows)
        // Windows hands batch files to cmd.exe, which would run what follows an "&" in a file name.
        if ["bat", "cmd"].contains(executable.pathExtension.lowercased()),
           let bad = arguments.first(where: { $0.contains { "&|<>^%!\"\r\n".contains($0) } }) {
            throw ComputeError.processFailed(code: -1, stderr: "\(executable.lastPathComponent) is a batch file, which can't safely be given '\(bad)': rename the file, or choose the program's .exe")
        }
        #endif
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        if let environment { process.environment = ProgramLocator.normalizedEnvironment(environment) }
        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = inPipe
        let state = State()

        // Stops the whole process tree: Gaussian, ORCA (orca_* helpers, mpiexec and the MPI ranks) and shells start
        // children that inherit the output pipes, so stopping only the top process would leave them running.
        func kill(_ p: Process) {
            #if os(Windows)
            // The job object holds every descendant, also those whose parent already exited. Without one (it could not
            // be created), taskkill /T follows the parent ids. TerminateProcess on the child alone is the last resort.
            let (launched, job) = state.withLock { (state.launched, state.job) }
            guard launched else { return }   // checked again right after the launch
            if let job { job.terminate(); return }
            guard p.isRunning else { return }
            let pid = p.processIdentifier
            blocking("ProgramRunner.kill") {
                killProcessTreeWindows(pid: pid)
                if p.isRunning { p.terminate() }
            }
            #else
            guard p.isRunning else { return }
            p.terminate()
            let pid = p.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if p.isRunning { Foundation.kill(pid, SIGKILL) }
            }
            #endif
        }

        let output: ProcessOutput = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessOutput, Error>) in
                let group = DispatchGroup()
                func reader(_ pipe: Pipe, isOut: Bool) {
                    group.enter()
                    blocking("ProgramRunner.read") {
                        let h = pipe.fileHandleForReading
                        while true {
                            let d = h.availableData
                            if d.isEmpty { break }
                            state.withLock { if !isOut { state.err.append(d) } else if keepOutput { state.out.append(d) } }
                            onChunk(isOut, d)
                        }
                        group.leave()
                    }
                }
                // Exit is observed through terminationHandler (called on a Foundation background queue) instead of
                // waitUntilExit(), which spins the calling thread's run loop; nothing here needs the main thread.
                // On Windows the job's process handle tells: a Process with a termination handler is never freed there,
                // nor are its pipes (five handles for every program run).
                let exited = DispatchSemaphore(value: 0)
                #if !os(Windows)
                process.terminationHandler = { _ in exited.signal() }
                #endif
                launchLock.lock()
                if state.withLock({ state.cancelled }) {   // cancelled while waiting for its turn: never started
                    launchLock.unlock()
                    cont.resume(throwing: ComputeError.cancelled)
                    return
                }
                do { try process.run() } catch {
                    launchLock.unlock()
                    cont.resume(throwing: ComputeError.processFailed(code: -1, stderr: error.localizedDescription))
                    return
                }
                #if os(Windows)
                if let job = WindowsJobObject(assigning: process.processIdentifier) {
                    state.withLock { state.job = job }
                    blocking("ProgramRunner.exit") {
                        let code = job.waitForProcessExit()
                        state.withLock { state.exitCode = code }
                        exited.signal()
                    }
                } else {
                    if process.isRunning {
                        FileHandle.standardError.write(Data("ProgramRunner: no job object for pid \(process.processIdentifier); cancel falls back to taskkill /T\n".utf8))
                    }
                    blocking("ProgramRunner.exit") { process.waitUntilExit(); exited.signal() }
                }
                #endif
                launchLock.unlock()
                state.withLock { state.launched = true }
                onStart?()
                reader(outPipe, isOut: true)
                reader(errPipe, isOut: false)
                blocking("ProgramRunner.stdin") {
                    if let stdin, let d = stdin.data(using: .utf8) { try? inPipe.fileHandleForWriting.write(contentsOf: d) }
                    try? inPipe.fileHandleForWriting.close()
                }
                // Dropped when the program ends (it would keep the captured output until the time is up).
                // (A work item may be started and cancelled from any thread; Dispatch does not mark it Sendable.)
                nonisolated(unsafe) let watchdog = DispatchWorkItem {
                    let late = state.withLock { () -> Bool in
                        #if os(Windows)
                        if state.exitCode != nil { return false }   // it has exited; only its output is still being read
                        #endif
                        guard process.isRunning else { return false }
                        state.timedOut = true
                        return true
                    }
                    if late { kill(process) }
                }
                if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog) }
                // Cancellation may have fired before the process started.
                if state.withLock({ state.cancelled }) { kill(process) }
                blocking("ProgramRunner.wait") {
                    #if os(Windows)
                    defer { Reaper.release(process) }
                    #endif
                    exited.wait()
                    watchdog.cancel()
                    #if os(Windows)
                    // Helpers the program left behind would keep the output pipes open: the job takes them down.
                    state.withLock { state.job }?.close()
                    #endif
                    // Output normally ends when the process exits. A stopped run (or a leftover grandchild that
                    // still holds the pipe) must not hold the result back indefinitely.
                    let stopped = state.withLock { state.cancelled || state.timedOut }
                    _ = group.wait(timeout: .now() + (stopped ? 3 : 30))
                    let (o, e, c, t) = state.withLock { (state.out, state.err, state.cancelled, state.timedOut) }
                    if c { cont.resume(throwing: ComputeError.cancelled); return }
                    if t { cont.resume(throwing: ComputeError.timeout); return }
                    #if os(Windows)
                    // terminationStatus traps while Foundation still counts the process as running.
                    let code = state.withLock { state.exitCode } ?? (process.isRunning ? -1 : process.terminationStatus)
                    #else
                    let code = process.terminationStatus
                    #endif
                    cont.resume(returning: ProcessOutput(exitCode: code,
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
