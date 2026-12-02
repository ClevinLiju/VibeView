import Foundation
import MolCore
import MolBuild

// "Compute Wavefunction": give a structure without orbitals (xyz, pdb, mol, a sketch) a wavefunction by running
// an external program on the current geometry and reading its orbital file back (as Avogadro / IQmol do).
// Platform-neutral command-line and input builders; the apps run them and load the result.
//
// - xtb: GFN2-xTB single point with `--molden`; xtb writes `molden.input` in its working directory
//   (semi-empirical, minimal valence basis of contracted STO-nG Gaussians; core electrons are not included).
// - ORCA: a single point (default B3LYP/def2-SVP) through the job queue; the queue converts `job.gbw` with
//   `orca_2mkl job -molden` and the result opens with `job.molden.input` as its wavefunction.

public enum WavefunctionCompute {
    /// File xtb writes for `--molden`.
    public static let xtbMoldenFileName = "molden.input"
    /// How the xtb result is labelled in the UI.
    public static let xtbMethodLabel = "GFN2-xTB"
    public static let xtbBasisLabel = "minimal valence basis (STO-nG)"
    public static let xtbDescription = "GFN2-xTB (semi-empirical, minimal basis)"
    public static let xtbCaveat = "GFN2-xTB wavefunction: semi-empirical tight-binding orbitals in a minimal valence basis (no core orbitals). Orbital shapes and energies are qualitative; use DFT (e.g. Compute Wavefunction (ORCA)) for publication-quality orbitals."

    /// GFN2-xTB single point that writes `molden.input`: charge from the molecule, `--uhf` = multiplicity − 1.
    public static func xtbSettings(molecule: Molecule, threads: Int = 4) -> XTBSettings {
        var s = XTBSettings(method: .gfn2, task: .singlePoint, threads: max(1, threads))
        s.charge = molecule.charge
        s.uhf = max(0, molecule.multiplicity - 1)
        s.extraArguments = ["--molden"]
        return s
    }

    /// Total electron count for a charge (nil for an empty molecule).
    public static func electronCount(_ molecule: Molecule, charge: Int) -> Int? {
        molecule.atoms.isEmpty ? nil : molecule.atoms.reduce(0) { $0 + $1.atomicNumber } - charge
    }
}

/// The small "Compute Wavefunction (ORCA)" preset: a single point that keeps the orbitals.
public struct OrcaWavefunctionPreset: Codable, Equatable, Sendable {
    public var method: String = "B3LYP"
    public var basis: String = "def2-SVP"
    public var charge: Int = 0
    public var multiplicity: Int = 1
    public var cores: Int = 4
    /// Total memory, MB (ORCA gets %maxcore = memory / cores).
    public var memoryMB: Int = 2048

    public init() {}
    public init(molecule: Molecule, cores: Int = 4) {
        charge = molecule.charge
        multiplicity = max(1, molecule.multiplicity)
        self.cores = max(1, cores)
    }

    /// Methods / bases offered by the dialog (ORCA catalog; the preset's defaults first).
    public static var methods: [String] {
        var m = CalcSetup.methods(for: .orca)
        for d in ["B3LYP", "HF"].reversed() where !m.contains(d) { m.insert(d, at: 0) }
        return m
    }
    public static var bases: [String] {
        var b = CalcSetup.bases(for: .orca)
        if !b.contains("def2-SVP") { b.insert("def2-SVP", at: 0) }
        return b
    }

    public func validationErrors(molecule: Molecule) -> [String] {
        var e: [String] = []
        if molecule.atoms.isEmpty { e.append("The structure has no atoms.") }
        if method.trimmingCharacters(in: .whitespaces).isEmpty { e.append("Choose a method.") }
        if multiplicity < 1 { e.append("Multiplicity must be at least 1.") }
        if cores < 1 || cores > 256 { e.append("Cores must be between 1 and 256.") }
        if let n = WavefunctionCompute.electronCount(molecule, charge: charge) {
            if n < 1 { e.append("Charge \(charge) leaves no electrons.") }
            else if (n - (multiplicity - 1)) % 2 != 0 || multiplicity - 1 > n {
                e.append("Charge \(charge) and multiplicity \(multiplicity) are inconsistent with \(n) electrons.")
            }
        }
        return e
    }

    /// The job-queue setup: an ORCA single point.
    public func setup(molecule: Molecule, title: String? = nil) -> CalcSetup {
        var s = CalcSetup(molecule: molecule, program: .orca)
        s.jobType = .energy
        s.method = method.trimmingCharacters(in: .whitespaces)
        s.basis = basis.trimmingCharacters(in: .whitespaces)
        s.charge = charge
        s.multiplicity = multiplicity
        s.nprocs = max(1, cores)
        s.memoryMB = max(256, memoryMB)
        s.title = title ?? "Wavefunction: \(s.method)/\(s.basis)"
        return s
    }

    public func inputText(molecule: Molecule, title: String? = nil) -> String {
        setup(molecule: molecule, title: title).inputText(molecule: molecule)
    }
}
