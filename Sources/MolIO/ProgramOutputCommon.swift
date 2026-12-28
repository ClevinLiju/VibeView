import Foundation
import MolCore
import simd

// Shared plumbing for program output parsers without a dedicated reader (GAMESS-UK, DIRAC, GAMESS (US) and NWChem): each parser collects what it
// recognizes into a `ProgramOutputData` and `makeResult` maps it onto the program-neutral `CalculationResult`
// exactly like the Q-Chem / ORCA parsers do (steps parallel to energies and stepInfo, orbitals, charges, ...).

/// One geometry the program evaluated, with the energy and optimizer data printed for it.
struct ProgramOutputFrame {
    var molecule: Molecule
    var energy: Double?
    var info: OptimizationStepInfo = OptimizationStepInfo()
}

struct ProgramOutputData {
    var frames: [ProgramOutputFrame] = []
    /// Orbital energies (Hartree) with occupation; `beta` empty for a closed-shell / Kramers-restricted run.
    var alpha: [(energy: Double, occupied: Bool)] = []
    var beta: [(energy: Double, occupied: Bool)] = []
    /// 1-based orbital numbers when the program printed only a window of orbitals (parallel to alpha / beta).
    var alphaIndex: [Int] = []
    var betaIndex: [Int] = []
    var mulliken: [Double] = []
    var spins: [Double] = []
    var lowdin: [Double] = []
    var dipoleDebye: Vec3?
    var modes: [NormalMode] = []
    var finalEnergy: Double?
    var optimizationConverged: Bool?
    var normalTermination = false
    var thermo: ThermochemistrySummary?
    var info = CalculationInfo()
    var messages: [String] = []
    var routeSection = ""

    func makeResult(program: String, version: String?) -> CalculationResult {
        var r = CalculationResult()
        let anyEnergy = frames.contains { $0.energy != nil }
        var steps: [Molecule] = [], energies: [Double] = [], info: [OptimizationStepInfo] = []
        for f in frames where !f.molecule.atoms.isEmpty {
            // Without an energy the frame is an unfinished step (cut job): keep the arrays parallel.
            if anyEnergy && f.energy == nil { continue }
            if let last = steps.last, Self.sameGeometry(last, f.molecule) {
                // The same structure printed twice (final geometry re-printed, a frequency job after the
                // optimization): keep one, the later energy, and whatever optimizer data either had.
                if let e = f.energy { energies[energies.count - 1] = e }
                if !f.info.isEmpty { info[info.count - 1] = f.info }
                steps[steps.count - 1] = f.molecule
                continue
            }
            steps.append(f.molecule)
            if let e = f.energy { energies.append(e) }
            info.append(f.info)
        }
        r.steps = steps
        r.energies = energies
        r.normalModes = modes.filter { m in steps.last.map { m.displacements.count == $0.atoms.count } ?? true }
        var ex = CalculationExtras()
        ex.program = program
        ex.programVersion = version
        let unrestricted = !beta.isEmpty
        for (k, o) in alpha.enumerated() {
            r.orbitals.append(OrbitalInfo(index: alphaIndex.count == alpha.count ? alphaIndex[k] : k + 1, energy: o.energy, occupied: o.occupied, spin: unrestricted ? .alpha : .restricted))
        }
        for (k, o) in beta.enumerated() { r.orbitals.append(OrbitalInfo(index: betaIndex.count == beta.count ? betaIndex[k] : k + 1, energy: o.energy, occupied: o.occupied, spin: .beta)) }
        var homo = alpha.filter(\.occupied).map(\.energy).max()
        var lumo = alpha.filter { !$0.occupied }.map(\.energy).min()
        if unrestricted {
            if let b = beta.filter(\.occupied).map(\.energy).max() { homo = max(homo ?? b, b) }
            if let b = beta.filter({ !$0.occupied }).map(\.energy).min() { lumo = min(lumo ?? b, b) }
        }
        if let h = homo, let l = lumo, l > h { ex.homoLumoGapEV = (l - h) * 27.211386245988 }
        if !mulliken.isEmpty {
            r.mullikenCharges = mulliken
            ex.charges["Mulliken"] = mulliken
        }
        if !lowdin.isEmpty { ex.charges["Loewdin"] = lowdin }
        if !spins.isEmpty { ex.spinDensities["Mulliken"] = spins }
        r.dipole = dipoleDebye
        ex.finalEnergy = finalEnergy ?? energies.last
        ex.optimizationConverged = optimizationConverged
        if info.contains(where: { !$0.isEmpty }) { ex.stepInfo = info }
        var th = thermo
        if th != nil, th?.electronicEnergy == nil { th?.electronicEnergy = ex.finalEnergy }
        if var t = th, let e = t.electronicEnergy {
            if t.totalEnthalpy == nil, let h = t.enthalpyCorrection { t.totalEnthalpy = e + h }
            if t.totalGibbs == nil, let g = t.gibbsCorrection { t.totalGibbs = e + g }
            th = t
        }
        ex.thermochemistry = th
        ex.messages = messages
        var i = self.info
        if i.charge == nil, let m = steps.last { i.charge = m.charge }
        if i.multiplicity == nil, let m = steps.last { i.multiplicity = m.multiplicity }
        ex.info = i
        r.extras = ex
        r.routeSection = routeSection
        r.normalTermination = normalTermination
        return r
    }

    static func sameGeometry(_ a: Molecule, _ b: Molecule, tolerance: Double = 1e-5) -> Bool {
        guard a.atoms.count == b.atoms.count, !a.atoms.isEmpty else { return false }
        // The same atoms in another cell are another structure (a cell relaxation of a crystal with one atom).
        if let p = a.cell, let q = b.cell {
            for (u, v) in [(p.a, q.a), (p.b, q.b), (p.c, q.c)] where simd_length(u - v) > tolerance { return false }
        }
        for (p, q) in zip(a.atoms, b.atoms) {
            if p.atomicNumber != q.atomicNumber { return false }
            let d = p.position - q.position
            if abs(d.x) > tolerance || abs(d.y) > tolerance || abs(d.z) > tolerance { return false }
        }
        return true
    }
}

enum ProgramOutputText {
    static let hartreePerKcal = 1 / 627.5094740631
    static let debyePerAU = 2.541746473
    /// km/mol per Debye²/(amu·Å²) (GAMESS IR intensities).
    static let kmMolPerDebye2AmuA2 = 42.2561

    /// Element from a program's atom label ("c", "H1", "O2", "Br"); nil for ghost centres ("Gh", "Bq", "X").
    static func element(label: Substring, charge: Double? = nil) -> Int? {
        let l = label.lowercased()
        if l.hasPrefix("bq") || l.hasPrefix("gh") || l == "x" || l.hasPrefix("x") && l.count > 1 && l.dropFirst().allSatisfy(\.isNumber) { return nil }
        if let z = IOElements.atomicNumber(label: String(label)), z > 0 { return z }
        if let q = charge, q >= 1, q < 119, q == q.rounded() { return Int(q) }
        return nil
    }

    static func number(after marker: String, in l: Substring) -> Double? {
        guard let r = l.range(of: marker) else { return nil }
        return tokens(l[r.upperBound...]).first.flatMap { parseFortranDouble($0) }
    }

    static func int(after marker: String, in l: Substring) -> Int? {
        guard let r = l.range(of: marker) else { return nil }
        return tokens(l[r.upperBound...]).first.flatMap { Int($0) }
    }

    static func trimmed(_ s: Substring) -> String { s.trimmingCharacters(in: .whitespaces) }

    /// "B3LYP" → DFT, "MP2" → MP2, ... for the run-info card.
    static func family(of method: String) -> String? {
        let u = method.uppercased()
        if u == "HF" || u == "RHF" || u == "UHF" || u == "ROHF" || u == "SCF" || u == "DHF" { return "HF" }
        if u.hasPrefix("MP2") || u.hasPrefix("MP3") || u.hasPrefix("MP4") { return "MP2" }
        if u.hasPrefix("CC") || u.hasPrefix("EOM") { return "Coupled cluster" }
        if u.hasPrefix("CI") || u.hasPrefix("MCSCF") || u.hasPrefix("CAS") { return "Multireference" }
        return "DFT"
    }
}

/// Entry point used by `MolecularFileLoader` for the formats parsed here.
public enum ProgramOutputs {
    public static func parse(_ text: String, format: MoleculeFileFormat) throws -> CalculationResult {
        switch format {
        case .gamessUKOutput: return try GamessUKOutput.parse(text).result
        case .diracOutput: return try DiracOutput.parse(text).result
        case .gamessOutput: return try GamessOutput.parse(text).result
        case .nwchemOutput: return try NWChemOutput.parse(text).result
        case .vaspOutput: return try VaspOutput.parse(text).result
        case .espressoOutput: return try EspressoOutput.parse(text).result
        case .cp2kOutput: return try CP2KOutput.parse(text).result
        case .psi4Output: return try Psi4Output.parse(text).result
        case .mopacOutput: return try MopacOutput.parse(text).result
        case .turbomoleOutput: return try TurbomoleOutput.parse(text).result
        default: throw MolIOError.unsupported("\(format.displayName) is not a program output handled here")
        }
    }
}
