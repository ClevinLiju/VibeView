import Foundation
import MolCore
import MolIO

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

    /// ORCA's convergence banner.
    public static func converged(_ output: String) -> Bool { output.contains("THE OPTIMIZATION HAS CONVERGED") }

    /// Input for `! SURFF L-Opt` reading `job.mol`; `maxIterations` caps the optimiser (nil = ORCA's default).
    public static func input(charge: Int, multiplicity: Int, maxIterations: Int? = nil) -> String {
        var s = "! SURFF L-Opt\n"
        if let n = maxIterations { s += "%geom\n  MaxIter \(n)\nend\n" }
        s += "* MolFile \(charge) \(max(1, multiplicity)) job.mol\n"
        return s
    }

    /// Runs ORCA in `directory` (created; a fresh temporary folder when nil) and returns the relaxed structure: the
    /// input molecule (atoms, bonds, everything else) with the optimised positions. The folder is deleted when it is a
    /// temporary one, or when `deleteIfConverged` and the optimisation converged; otherwise it is kept (job.inp,
    /// job.mol, job.out, job_trj.xyz, job.surff.tmp…) so a failed or unconverged run can be inspected.
    public static func relax(_ m: Molecule, orca: URL, directory: URL? = nil, deleteIfConverged: Bool = true,
                             maxIterations: Int? = nil, timeout: TimeInterval = 120) async throws -> Outcome {
        guard m.atoms.count > 1 else { return Outcome(molecule: m, energy: nil, seconds: 0, converged: true, directory: nil) }
        let fm = FileManager.default
        let dir = directory ?? fm.temporaryDirectory.appendingPathComponent("vibeview-surff-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var keep = false
        defer { if !keep { try? fm.removeItem(at: dir) } }
        try MDLMolFormat.write(m).write(to: dir.appendingPathComponent("job.mol"), atomically: true, encoding: .utf8)
        try input(charge: m.charge, multiplicity: m.multiplicity, maxIterations: maxIterations)
            .write(to: dir.appendingPathComponent("job.inp"), atomically: true, encoding: .utf8)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ([orca.deletingLastPathComponent().path] + (env["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)).joined(separator: ":")
        env["OMP_NUM_THREADS"] = env["OMP_NUM_THREADS"] ?? "1"
        let t0 = Date()
        let r = try await ProgramRunner.run(executable: orca, arguments: ["job.inp"], workingDirectory: dir, environment: env,
                                            timeout: timeout, throwOnFailure: false)
        let secs = Date().timeIntervalSince(t0)
        try? r.stdout.write(to: dir.appendingPathComponent("job.out"), atomically: true, encoding: .utf8)
        let conv = converged(r.stdout)
        keep = directory != nil && !(deleteIfConverged && conv && r.stdout.contains("ORCA TERMINATED NORMALLY"))
        guard r.stdout.contains("ORCA TERMINATED NORMALLY") else {
            let tail = r.stdout.split(separator: "\n").suffix(6).joined(separator: "\n")
            throw ComputeError.processFailed(code: r.exitCode, stderr: tail.isEmpty ? r.stderr : tail)
        }
        // ORCA writes the final geometry to <base>.xyz (and the last frame of <base>_trj.xyz).
        let xyz = dir.appendingPathComponent("job.xyz")
        guard let frame = try XYZFormat.read(url: xyz).last, frame.atoms.count == m.atoms.count else {
            throw ComputeError.processFailed(code: r.exitCode, stderr: "SURFF wrote no final geometry for \(m.atoms.count) atoms")
        }
        var out = m
        for i in out.atoms.indices { out.atoms[i].position = frame.atoms[i].position }
        let e = r.stdout.split(separator: "\n").last { $0.contains("FINAL SINGLE POINT ENERGY") }
            .flatMap { $0.split(separator: " ").last.flatMap { Double($0) } }
        return Outcome(molecule: out, energy: e, seconds: secs, converged: conv, directory: keep ? dir : nil)
    }
}
