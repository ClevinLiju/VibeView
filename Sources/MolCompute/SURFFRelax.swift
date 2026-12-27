import Foundation
import MolCore
import MolIO

/// When auto-optimise should try SURFF. After a failure, that structure (its atoms, bonds, charge and multiplicity;
/// not its positions, which UFF then changes) is relaxed with UFF, and SURFF is tried again after the next structural
/// edit. After `limit` failures in a row it gives up for the rest of the run.
public struct SURFFRetry: Sendable {
    public static let limit = 3
    public private(set) var failures = 0
    private var failedOn: Topology?

    struct Topology: Equatable, Sendable {
        var elements: [Int], bonds: [Bond], charge: Int, multiplicity: Int
        init(_ m: Molecule) { elements = m.atoms.map(\.atomicNumber); bonds = m.bonds; charge = m.charge; multiplicity = m.multiplicity }
    }

    public init() {}
    public var gaveUp: Bool { failures >= Self.limit }
    public func shouldTry(_ m: Molecule) -> Bool { !gaveUp && failedOn != Topology(m) }
    public mutating func failed(_ m: Molecule) { failures += 1; failedOn = Topology(m) }
    public mutating func succeeded() { failures = 0; failedOn = nil }
}

/// Relaxes a structure with ORCA 7's SURFF force field (Simple, Universal and Robust Force Field: all 118 elements,
/// polarisable charges, H-bond and σ-hole terms; ORCA manual §3.6). VibeView's own bonds go in as a MolFile, so SURFF
/// uses the connectivity shown on screen; the whole `! SURFF L-Opt` run takes ~0.15 s for small molecules.
public enum SURFFRelax {
    public struct Outcome: Sendable {
        public var molecule: Molecule
        /// ORCA's final single-point energy (Hartree-scale SURFF energy as printed).
        public var energy: Double?
        public var seconds: Double
        /// "THE OPTIMIZATION HAS CONVERGED" was printed.
        public var converged: Bool
        /// The run folder when it was kept (nil when deleted).
        public var directory: URL?
    }

    /// The optimiser: `L-Opt` (L-BFGS in Cartesians, quick per cycle, ORCA's choice for large systems) or `Opt`
    /// (redundant internal coordinates: fewer cycles, each slower, often a lower minimum).
    public enum Optimizer: String, Sendable, CaseIterable, Identifiable {
        case lopt = "L-Opt", opt = "Opt"
        public var id: String { rawValue }
    }
    /// ORCA's `%geom Convergence` presets (Normal: TolE 5e-6 Eh, RMS gradient 1e-4 Eh/bohr).
    public enum Convergence: String, Sendable, CaseIterable, Identifiable {
        case loose, normal, tight
        public var id: String { rawValue }
    }
    /// What the ORCA run is told. ORCA's own default cap is 3 cycles per atom, which L-Opt often runs out of
    /// (a 51-atom drawing needs ~550 cycles at ~2 ms each), so the default here is 1000.
    public struct Options: Sendable, Equatable {
        public var optimizer: Optimizer
        public var convergence: Convergence
        /// nil = ORCA's default (3 × atoms).
        public var maxIterations: Int?
        public static let defaultMaxIterations = 1000
        public init(optimizer: Optimizer = .lopt, convergence: Convergence = .normal, maxIterations: Int? = defaultMaxIterations) {
            self.optimizer = optimizer; self.convergence = convergence; self.maxIterations = maxIterations
        }
    }

    /// ORCA's convergence banner.
    public static func converged(_ output: String) -> Bool { output.contains("THE OPTIMIZATION HAS CONVERGED") }

    /// Input for `! SURFF L-Opt` (or `Opt`) reading `job.mol`; `maxIterations` caps the optimiser (nil = ORCA's default).
    public static func input(charge: Int, multiplicity: Int, options: Options = Options()) -> String {
        var s = "! SURFF \(options.optimizer.rawValue)\n"
        var geom: [String] = []
        if let n = options.maxIterations { geom.append("  MaxIter \(max(1, n))") }
        if options.convergence != .normal { geom.append("  Convergence \(options.convergence.rawValue)") }
        if !geom.isEmpty { s += "%geom\n" + geom.joined(separator: "\n") + "\nend\n" }
        s += "* MolFile \(charge) \(max(1, multiplicity)) job.mol\n"
        return s
    }

    /// Runs ORCA in `directory` (created; a fresh temporary folder when nil) and returns the relaxed structure: the
    /// input molecule (atoms, bonds, everything else) with the optimised positions. The folder is deleted when it is a
    /// temporary one, or when `deleteIfConverged` and the optimisation converged; otherwise it is kept (job.inp,
    /// job.mol, job.out, job_trj.xyz, job.surff.tmp…) so a failed or unconverged run can be inspected. A cancelled
    /// run (an edit stopped it, InterruptibleWork) kills ORCA and removes the folder.
    public static func relax(_ m: Molecule, orca: URL, directory: URL? = nil, deleteIfConverged: Bool = true,
                             options: Options = Options(), timeout: TimeInterval = 120) async throws -> Outcome {
        guard m.atoms.count > 1 else { return Outcome(molecule: m, energy: nil, seconds: 0, converged: true, directory: nil) }
        let fm = FileManager.default
        let dir = directory ?? fm.temporaryDirectory.appendingPathComponent("vibeview-surff-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var keep = false
        defer { if !keep { try? fm.removeItem(at: dir) } }
        var plain = m
        for i in plain.atoms.indices { plain.atoms[i].pseudoLabel = nil }   // drawing labels are not for ORCA
        try MDLMolFormat.write(plain).write(to: dir.appendingPathComponent("job.mol"), atomically: true, encoding: .utf8)
        try input(charge: m.charge, multiplicity: m.multiplicity, options: options)
            .write(to: dir.appendingPathComponent("job.inp"), atomically: true, encoding: .utf8)
        // ORCA starts its helper programs from its own folder: put it first on PATH.
        var env = ProcessInfo.processInfo.environment
        let sep = ProgramLocator.isWindows ? ";" : ":"
        let path = ([ProgramLocator.nativePath(orca.deletingLastPathComponent())] + ProgramLocator.pathDirectories(env: env)).joined(separator: sep)
        ProgramLocator.setEnvironmentValue(path, forKey: "PATH", in: &env)
        if ProgramLocator.environmentValue("OMP_NUM_THREADS", in: env) == nil { env["OMP_NUM_THREADS"] = "1" }
        let t0 = Date()
        let r = try await ProgramRunner.run(executable: orca, arguments: ["job.inp"], workingDirectory: dir, environment: env,
                                            timeout: timeout, throwOnFailure: false)
        try Task.checkCancellation()
        let secs = Date().timeIntervalSince(t0)
        try? r.stdout.write(to: dir.appendingPathComponent("job.out"), atomically: true, encoding: .utf8)
        let conv = converged(r.stdout)
        let normal = r.stdout.contains("ORCA TERMINATED NORMALLY")
        keep = directory != nil && !(deleteIfConverged && conv && normal)
        guard normal else {
            let tail = r.stdout.split(whereSeparator: \.isNewline).suffix(6).joined(separator: "\n")
            throw ComputeError.processFailed(code: r.exitCode, stderr: tail.isEmpty ? r.stderr : tail)
        }
        // ORCA writes the final geometry to <base>.xyz (and the last frame of <base>_trj.xyz).
        let xyz = dir.appendingPathComponent("job.xyz")
        guard let frame = try XYZFormat.read(url: xyz).last, frame.atoms.count == m.atoms.count else {
            throw ComputeError.processFailed(code: r.exitCode, stderr: "SURFF wrote no final geometry for \(m.atoms.count) atoms")
        }
        var out = m
        for i in out.atoms.indices { out.atoms[i].position = frame.atoms[i].position }
        let e = r.stdout.split(whereSeparator: \.isNewline).last { $0.contains("FINAL SINGLE POINT ENERGY") }
            .flatMap { $0.split(separator: " ").last.flatMap { Double($0) } }
        return Outcome(molecule: out, energy: e, seconds: secs, converged: conv, directory: keep ? dir : nil)
    }
}
