import Foundation
import MolBuild
import MolCompute
import MolIO

// Non-UI job machinery: per-program log scanning and the Process runner (programs are found by MolCompute's ProgramLocator).
// Foundation + MolBuild only so it can be driven headless.

// MARK: - Status

enum JobStatus: Equatable, Sendable {
    case queued, running, finished(normal: Bool), failed(String), cancelled
    var isActive: Bool { self == .queued || self == .running }
    var label: String {
        switch self {
        case .queued: "Queued"
        case .running: "Running"
        case .finished(let n): n ? "Finished" : "Error termination"
        case .failed(let m): "Failed: \(m)"
        case .cancelled: "Cancelled"
        }
    }
    var symbol: String {
        switch self {
        case .queued: "clock"
        case .running: "play.circle.fill"
        case .finished(let n): n ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "stop.circle"
        }
    }
}

// MARK: - Log scanning

/// Incremental scanner for a growing program log (patterns depend on the program).
struct LogScanner: Sendable {
    let program: QCProgram
    private(set) var energies: [Double] = []
    private(set) var tail: [String] = []
    private(set) var lastTerminationNormal: Bool? = nil
    private var partial = ""
    let tailLimit: Int
    init(program: QCProgram = .gaussian, tailLimit: Int = 200) { self.program = program; self.tailLimit = tailLimit }

    var lastEnergy: Double? { energies.last }
    var tailText: String { tail.joined(separator: "\n") }

    mutating func feed(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        let text = partial + chunk
        var lines = text.components(separatedBy: "\n")
        partial = lines.removeLast()
        for l in lines { ingest(l) }
        if tail.count > tailLimit { tail.removeFirst(tail.count - tailLimit) }
    }

    /// Flush a trailing line with no newline.
    mutating func finish() {
        if !partial.isEmpty { ingest(partial); partial = "" }
        if tail.count > tailLimit { tail.removeFirst(tail.count - tailLimit) }
    }

    private mutating func ingest(_ raw: String) {
        let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
        tail.append(line)
        switch program {
        case .gaussian:
            if line.contains("SCF Done:"), let e = Self.parseSCF(line) { energies.append(e) }
            else if line.contains("Normal termination") { lastTerminationNormal = true }
            else if line.contains("Error termination") { lastTerminationNormal = false }
        case .orca:
            if let e = Self.number(after: "FINAL SINGLE POINT ENERGY", in: line) { energies.append(e) }
            else if line.contains("ORCA TERMINATED NORMALLY") { lastTerminationNormal = true }
            else if line.contains("ORCA finished by error") { lastTerminationNormal = false }
        case .qchem:
            if let e = Self.number(after: "Total energy in the final basis set =", in: line) ?? Self.number(after: "Final energy is", in: line) { energies.append(e) }
            else if line.contains("Thank you very much for using Q-Chem") { lastTerminationNormal = true }
        case .xtb:
            if line.contains("TOTAL ENERGY"), let e = Self.number(after: "TOTAL ENERGY", in: line) { energies.append(e) }
            else if line.contains("abnormal termination of xtb") { lastTerminationNormal = false }
            else if line.contains("normal termination of xtb") { lastTerminationNormal = true }
        }
    }

    /// "SCF Done:  E(RB3LYP) =  -76.4  A.U. after 9 cycles" -> -76.4
    static func parseSCF(_ line: String) -> Double? {
        guard let r = line.range(of: "SCF Done:") else { return nil }
        let rest = line[r.upperBound...]
        guard let eq = rest.firstIndex(of: "=") else { return nil }
        let tok = rest[rest.index(after: eq)...].split(whereSeparator: { $0 == " " || $0 == "\t" }).first
        return tok.flatMap { Double($0) }
    }

    /// First numeric token (within the first three) after `marker`, ignoring "=" / ":" separators.
    static func number(after marker: String, in line: String) -> Double? {
        guard let r = line.range(of: marker) else { return nil }
        let toks = line[r.upperBound...].split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" || $0 == ":" || $0 == "|" })
        for t in toks.prefix(3) { if let d = Double(t) { return d } }
        return nil
    }
}

// MARK: - Process runner

struct JobSnapshot: Sendable {
    var tail: String
    var energies: [Double]
}

enum JobOutcome: Sendable, Equatable {
    case finished(normal: Bool), failed(String), cancelled
}

/// Describes one process invocation.
struct JobLaunch: Sendable {
    var program: QCProgram
    var executable: URL
    var arguments: [String] = []
    var stdinFile: URL? = nil
    /// The file whose growth is tailed (the program's output).
    var outputFile: URL
    /// Where the process's stdout/stderr go (defaults to `outputFile`; use a different file for programs that write their own output).
    var stdoutFile: URL? = nil
    var workingDirectory: URL
    var environment: [String: String]
}

/// Runs a launch description and tails the output. Callbacks arrive on an internal serial queue.
final class JobProcess: @unchecked Sendable {
    private let launch: JobLaunch
    private let queue = DispatchQueue(label: "vibeview.jobprocess")
    private let process = Process()
    private var timer: DispatchSourceTimer?
    private var scanner: LogScanner
    private var readHandle: FileHandle?
    private var cancelled = false
    private var finished = false
    private let onUpdate: @Sendable (JobSnapshot) -> Void
    private let onExit: @Sendable (JobOutcome, JobSnapshot) -> Void
    private let interval: TimeInterval

    init(launch: JobLaunch, interval: TimeInterval = 0.5,
         onUpdate: @escaping @Sendable (JobSnapshot) -> Void, onExit: @escaping @Sendable (JobOutcome, JobSnapshot) -> Void) {
        self.launch = launch; self.scanner = LogScanner(program: launch.program)
        self.interval = interval; self.onUpdate = onUpdate; self.onExit = onExit
    }

    func start() throws {
        let fm = FileManager.default
        let outURL = launch.stdoutFile ?? launch.outputFile
        fm.createFile(atPath: outURL.path, contents: nil)
        let out = try FileHandle(forWritingTo: outURL)
        let inp = try launch.stdinFile.map { try FileHandle(forReadingFrom: $0) }
        readHandle = try? FileHandle(forReadingFrom: launch.outputFile)   // opened lazily when the program creates its own file
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.currentDirectoryURL = launch.workingDirectory
        process.environment = launch.environment
        if let inp { process.standardInput = inp } else { process.standardInput = FileHandle.nullDevice }
        process.standardOutput = out
        process.standardError = out
        process.terminationHandler = { [weak self] _ in
            self?.queue.async { self?.processEnded(out: out, inp: inp) }
        }
        do { try process.run() } catch {
            try? out.close(); try? inp?.close(); try? readHandle?.close()
            throw error
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval)
        t.setEventHandler { [weak self] in self?.poll() }
        timer = t
        t.resume()
    }

    func cancel() {
        queue.async {
            self.cancelled = true
            // The whole tree: ORCA runs its modules (and mpirun) and Gaussian its links as child processes, which a
            // SIGTERM to the top process alone leaves running.
            if self.process.isRunning { ProcessTree.terminate(root: self.process.processIdentifier) }
        }
    }

    private func drain() {
        if readHandle == nil { readHandle = try? FileHandle(forReadingFrom: launch.outputFile) }
        guard let h = readHandle else { return }
        while let data = try? h.read(upToCount: 1 << 20), !data.isEmpty {
            scanner.feed(String(decoding: data, as: UTF8.self))
        }
    }

    private func snapshot() -> JobSnapshot { JobSnapshot(tail: scanner.tailText, energies: scanner.energies) }

    private func poll() {
        guard !finished else { return }
        drain()
        onUpdate(snapshot())
    }

    private func processEnded(out: FileHandle, inp: FileHandle?) {
        guard !finished else { return }
        finished = true
        timer?.cancel(); timer = nil
        drain(); scanner.finish()
        try? out.close(); try? inp?.close(); try? readHandle?.close()
        let status = process.terminationStatus
        let outcome: JobOutcome
        if cancelled { outcome = .cancelled }
        else if let normal = scanner.lastTerminationNormal { outcome = .finished(normal: normal && status == 0) }
        else if status != 0 { outcome = .failed("\(launch.program.title) exited with status \(status)") }
        else { outcome = .finished(normal: true) }
        onExit(outcome, snapshot())
    }
}
