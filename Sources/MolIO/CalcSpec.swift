import Foundation
import MolCore

// Program-neutral calculation description (Lead A, round 2). The calc-setup UI (Lead C) edits a
// `CalcSpec`; `CalcInputWriter.write(_:)` turns it into the input text for the chosen program.
// Per-program writers: `GaussianJob(spec:)`, `OrcaInput.write(_:)`, `QChemInput.write(_:)`,
// `XTBInput.arguments(for:)` / `XTBInput.xcontrol(for:)`.


public enum CalcTask: String, CaseIterable, Sendable, Codable {
    case energy            // single point
    case optimize
    case frequencies
    case optimizeAndFrequencies
    case transitionState   // TS optimization (+ freq when `computeFrequenciesAfterTS`)
    case scan              // relaxed scan of `scan`
    case irc
    case gradient
    /// ORCA's GOAT global optimiser (ORCA 6+): a conformer ensemble (<base>.finalensemble.xyz) and the global minimum.
    case conformerSearch
}

public enum SolvationModel: String, CaseIterable, Sendable, Codable {
    case pcm, cpcm, smd, alpb, gbsa   // alpb/gbsa: xtb only
    /// IEF-PCM through ORCA 7's MOIST toolkit ("! IEFPCM(water)"). Gaussian and Q-Chem write their PCM (IEF-PCM is
    /// their default); offered for ORCA 7 and later only (Calculation Setup asks calc.orcaVersion).
    case iefpcm
}

public struct SpecSolvation: Sendable, Codable, Equatable {
    public var model: SolvationModel
    public var solvent: String          // "water", "acetonitrile", ...
    /// A solvent given by its numbers; `solvent` is then not used.
    public var custom: CustomSolvent?
    public init(model: SolvationModel, solvent: String, custom: CustomSolvent? = nil) {
        self.model = model; self.solvent = solvent; self.custom = custom
    }
}

public enum DispersionCorrection: String, CaseIterable, Sendable, Codable {
    case d3zero, d3bj, d4
}

/// A relaxed-scan coordinate: 2 atoms = bond, 3 = angle, 4 = dihedral (0-based atom indices).
public struct SpecScan: Sendable, Codable, Equatable {
    public var atoms: [Int]
    public var start: Double            // Å or degrees
    public var end: Double
    public var steps: Int               // number of points including both ends
    public init(atoms: [Int], start: Double, end: Double, steps: Int) {
        self.atoms = atoms; self.start = start; self.end = end; self.steps = steps
    }
    public var stepSize: Double { steps > 1 ? (end - start) / Double(steps - 1) : 0 }
}

public struct ExcitedStatesSpec: Sendable, Codable, Equatable {
    public var roots: Int
    public var triplets: Bool = false
    public var tammDancoff: Bool = false
    /// The state (1 = lowest of its spin) whose gradient an optimisation follows. nil: the program's own choice, which is
    /// state 1 in Gaussian and ORCA and the ground state in Q-Chem.
    public var root: Int?
    /// `root` counts triplet states instead of singlets (closed-shell reference).
    public var rootTriplet = false
    /// ORCA FollowIRoot: stay with the state when the order changes along the way.
    public var followRoot = false
    public init(roots: Int, triplets: Bool = false, tammDancoff: Bool = false, root: Int? = nil, rootTriplet: Bool = false, followRoot: Bool = false) {
        self.roots = roots; self.triplets = triplets; self.tammDancoff = tammDancoff
        self.root = root; self.rootTriplet = rootTriplet; self.followRoot = followRoot
    }
}

/// How the reaction path is followed. The defaults are what the writers left to the programs (Gaussian: CalcFC, 20 points).
public struct SpecIRC: Sendable, Codable, Equatable {
    public enum Direction: String, CaseIterable, Sendable, Codable { case both, forward, reverse, downhill }
    public enum Hessian: String, CaseIterable, Sendable, Codable {
        case calculate        // analytically at the transition state
        case numerical        // ORCA
        case every            // Gaussian CalcAll: at every point
        case read             // from `hessianFile`: a Gaussian checkpoint, an ORCA .hess
    }
    public var direction = Direction.both
    public var maxPoints = 20                 // per direction
    public var stepSize: Double?              // Bohr (Bohr·amu^½ when mass-weighted); nil = the program's default
    public var hessian = Hessian.calculate
    public var hessianFile = ""
    public var massWeighted: Bool?            // nil = the program's default (Gaussian mass-weighted, ORCA and Q-Chem Cartesian)
    public var algorithm: String?             // one of `algorithms(_:)`; nil = the program's default
    public init() {}

    public static func directions(_ p: QCProgram) -> [Direction] { p == .qchem ? [.both] : Direction.allCases }
    public static func hessians(_ p: QCProgram) -> [Hessian] {
        switch p {
        case .gaussian: return [.calculate, .every, .read]
        case .orca: return [.calculate, .numerical, .read]
        default: return [.calculate]
        }
    }
    public static func algorithms(_ p: QCProgram) -> [String] {
        switch p {
        case .gaussian: return ["HPC", "EulerPC", "LQA", "DVV", "Euler", "GS2"]
        case .orca: return ["LQA", "Morokuma"]   // ORCA 7
        default: return []
        }
    }

    func problems(_ p: QCProgram) -> [String] {
        var e: [String] = []
        if !Self.directions(p).contains(direction) { e.append("\(p.displayName) always follows the reaction path in both directions") }
        if maxPoints < 1 { e.append("the reaction path needs at least 1 point") }
        if let s = stepSize, !(s.isFinite && s >= (p == .gaussian ? 0.01 : 0.001) && s <= 10) {
            e.append("the step of the reaction path must be between \(p == .gaussian ? "0.01" : "0.001") and 10 Bohr")
        }
        if !Self.hessians(p).contains(hessian) { e.append("\(p.displayName) can't get the initial Hessian this way") }
        if hessian == .read {
            let f = hessianFile.trimmingCharacters(in: .whitespaces)
            if f.isEmpty { e.append("name the file the initial Hessian is read from") }
            if f.contains(where: { $0.isNewline || $0 == "\"" }) { e.append("the name of the Hessian file can't be used") }
        }
        if let a = algorithm, !Self.algorithms(p).contains(a) { e.append("\(p.displayName) has no IRC algorithm '\(a)'") }
        return e
    }
}

public struct CalcSpec: Sendable, Codable, Equatable {
    public var program: QCProgram
    public var task: CalcTask = .energy
    /// "HF", "B3LYP", "PBE0", "wB97X-D", "MP2", "CCSD(T)", "GFN2-xTB", "GFN1-xTB", "GFN-FF".
    public var method: String
    /// "def2-SVP", "6-31G(d)", ...; empty for xtb / semiempirical.
    public var basis: String = ""
    public var dispersion: DispersionCorrection? = nil
    public var solvation: SpecSolvation? = nil
    /// nil = program default (restricted for singlets, unrestricted otherwise).
    public var unrestricted: Bool? = nil
    public var excitedStates: ExcitedStatesSpec? = nil
    public var scan: SpecScan? = nil
    /// 0-based atom indices frozen during optimization.
    public var frozenAtoms: [Int] = []
    /// Bonds (2 atoms), angles (3) and dihedrals (4) held at the value they have, 0-based.
    public var frozenCoordinates: [[Int]] = []
    public var irc = SpecIRC()
    public var computeFrequenciesAfterTS: Bool = true
    public var tightOptimization: Bool = false
    /// Processor cores; 0 = not set (no %pal / %nprocshared / -P: the program's default).
    public var nprocs: Int = 1
    /// Total memory in MB (ORCA %maxcore is derived per core); 0 = not set (no %maxcore / %mem / MEM_TOTAL).
    public var memoryMB: Int = 2000
    public var title: String = ""
    /// Molecule with charge/multiplicity (Å).
    public var molecule: Molecule
    /// Extra raw keywords appended to the route / "!" line / $rem (program-specific syntax).
    public var extraKeywords: [String] = []
    /// Extra raw input appended verbatim (ORCA % blocks, Q-Chem $sections, Gaussian trailing sections).
    public var extraInput: String = ""
    /// Gaussian %chk / ORCA base name; nil = none.
    public var checkpointName: String? = nil

    public init(program: QCProgram, task: CalcTask = .energy, method: String, basis: String = "",
                molecule: Molecule, title: String = "") {
        self.program = program; self.task = task; self.method = method; self.basis = basis
        self.molecule = molecule; self.title = title
    }

    public var charge: Int { molecule.charge }
    public var multiplicity: Int { molecule.multiplicity }
    public var isUnrestricted: Bool { unrestricted ?? (molecule.multiplicity != 1) }
    public var includesOptimization: Bool { [.optimize, .optimizeAndFrequencies, .transitionState, .scan].contains(task) }
    /// Frozen atoms and coordinates are written for tasks that move the atoms (ORCA's GOAT reads %geom too).
    var constrains: Bool { (includesOptimization || (task == .conformerSearch && program == .orca)) && !(frozenAtoms.isEmpty && frozenCoordinates.isEmpty) }
    /// The excited state whose gradient or Hessian the task asks for.
    var followedState: ExcitedStatesSpec? { excitedStates.flatMap { $0.root != nil && ![.energy, .conformerSearch].contains(task) ? $0 : nil } }
    /// The value a frozen coordinate has now (Å or degrees).
    public static func value(_ atoms: [Int], in m: Molecule) -> Double {
        let p = atoms.map { m.atoms[$0].position }
        switch p.count {
        case 2: return VecMath.distance(p[0], p[1])
        case 3: return VecMath.angle(p[0], p[1], p[2])
        default: return VecMath.dihedral(p[0], p[1], p[2], p[3])
        }
    }
    public var includesFrequencies: Bool {
        task == .frequencies || task == .optimizeAndFrequencies || (task == .transitionState && computeFrequenciesAfterTS)
    }

    /// Problems that make the spec unwritable for its program (empty = OK).
    public func validationErrors() -> [String] {
        var e: [String] = []
        if molecule.atoms.isEmpty { e.append("molecule has no atoms") }
        if method.trimmingCharacters(in: .whitespaces).isEmpty { e.append("method is empty") }
        if multiplicity < 1 { e.append("multiplicity must be >= 1") }
        let electrons = molecule.atoms.reduce(0) { $0 + $1.atomicNumber } - charge
        if electrons < 0 { e.append("charge exceeds nuclear charge") }
        else if (electrons + multiplicity - 1) % 2 != 0 { e.append("charge \(charge) and multiplicity \(multiplicity) are inconsistent with \(electrons) electrons") }
        if task == .scan {
            if let s = scan {
                if !(2...4).contains(s.atoms.count) { e.append("scan needs 2-4 atoms") }
                if s.atoms.contains(where: { $0 < 0 || $0 >= molecule.atoms.count }) { e.append("scan atom index out of range") }
                if s.steps < 2 { e.append("scan needs at least 2 points") }
            } else { e.append("scan task without scan coordinate") }
        }
        if frozenAtoms.contains(where: { $0 < 0 || $0 >= molecule.atoms.count }) { e.append("frozen atom index out of range") }
        if constrains, !molecule.atoms.isEmpty, Set(frozenAtoms).count >= molecule.atoms.count { e.append("every atom is frozen: nothing is left to optimise") }
        for c in frozenCoordinates {
            if !(2...4).contains(c.count) || Set(c).count != c.count { e.append("a frozen bond, angle or dihedral needs 2, 3 or 4 different atoms") }
            else if c.contains(where: { $0 < 0 || $0 >= molecule.atoms.count }) { e.append("frozen coordinate: atom index out of range") }
        }
        if task == .irc { e += irc.problems(program) }
        if let es = excitedStates {
            if es.roots < 1 { e.append("the number of excited states must be 1 or more") }
            if let r = es.root {
                if r < 1 || r > es.roots { e.append("excited state \(r) is not among the \(es.roots) computed: raise the number of roots or choose a lower state") }
                if es.triplets, !es.rootTriplet, program != .orca {
                    e.append("\(program.displayName) numbers singlets and triplets together when both are computed: turn Triplets off to follow a singlet state")
                }
            }
            if es.rootTriplet, isUnrestricted { e.append("the spin of an excited state can be chosen for a closed-shell (restricted) reference only") }
        }
        if program != .xtb, basis.isEmpty, !CalcSpec.isBasisFree(method) { e.append("basis set is empty") }
        if program == .xtb, excitedStates != nil { e.append("xtb has no excited states") }
        if program == .xtb, [.irc, .transitionState].contains(task) { e.append("xtb does not support \(task.rawValue) here") }
        if program != .orca, task == .conformerSearch { e.append("the conformer search (GOAT) runs with ORCA only") }
        if let s = solvation, program != .xtb, [.alpb, .gbsa].contains(s.model) { e.append("\(s.model.rawValue) solvation is xtb only") }
        if let s = solvation, program == .xtb, ![.alpb, .gbsa].contains(s.model) { e.append("xtb supports alpb/gbsa solvation only") }
        if let s = solvation, let c = s.custom {
            if program == .xtb { e.append("ALPB and GBSA are parameterised for named solvents: they can't take a custom solvent") }
            else if s.model == .iefpcm, program == .orca { e.append("a custom solvent with ORCA works with CPCM or SMD, not with IEF-PCM (MOIST)") }
            // Table 11.7's list calls the dielectric constant "Dielec", the example of the same page "epsilon"; left out it counts as 0.
            else if s.model == .smd, program == .qchem { e.append("a custom solvent for SMD can't be written for Q-Chem (its manual gives two names for the dielectric constant); use PCM or CPCM") }
            else { e += c.problems(model: s.model) }
        } else if let s = solvation, s.solvent.contains(where: { $0.isNewline || $0 == "\"" || $0 == ")" && !s.solvent.contains("(") }) {
            e.append("'\(s.solvent)' can't be a solvent name")
        }
        return e
    }

    /// Things to know about a spec that can be written.
    public func notes() -> [String] {
        var n: [String] = []
        if let s = solvation, s.custom == nil, !CalcSolvents.names(program, s.model, method: method).contains(where: { $0.name.lowercased() == s.solvent.lowercased() || $0.aliases.contains { $0.lowercased() == s.solvent.lowercased() } }) {
            let near = CalcSolvents.match(s.solvent, program, s.model, method: method).map { "; its manual spells it '\($0.name)'" } ?? ""
            n.append("'\(s.solvent)' is not in \(program.displayName)'s list of \(s.model.rawValue.uppercased()) solvents\(near)")
        }
        if constrains, includesFrequencies { n.append("With frozen atoms or coordinates the structure is no stationary point, so the frequencies may include imaginary ones that mean nothing") }
        if constrains, program == .xtb, !frozenCoordinates.isEmpty { n.append("xtb holds bonds, angles and dihedrals with a harmonic force, so they can drift slightly") }
        if program == .xtb, molecule.hasIsotopes { n.append("The input for xtb has no isotopes: it uses the ordinary masses") }
        return n
    }

    /// Methods that carry their own basis (semiempirical, xtb, composite).
    public static func isBasisFree(_ method: String) -> Bool {
        let m = method.uppercased()
        return m.contains("XTB") || m.hasPrefix("GFN") || semiEmpirical.contains(m) || isComposite(m) || m == "UFF" || m == "SURFF"
    }

    /// Semiempirical methods (no basis set; Gaussian and ORCA keywords).
    static let semiEmpirical: Set<String> = ["PM6", "PM7", "AM1", "PM3", "PM3MM", "PDDG", "RM1", "MNDO", "MNDOD", "ZINDO", "INDO", "CNDO",
                                             "PM6D3", "PM6-D3", "DFTB", "DFTB3"]

    /// Composite models with their own basis sets: ORCA's "-3c" methods and Gaussian's CBS-n / Gn / Wn thermochemistry.
    public static func isComposite(_ method: String) -> Bool {
        let m = method.uppercased()
        if m.hasSuffix("-3C") { return true }   // HF-3c, PBEh-3c, B97-3c, r2SCAN-3c, wB97X-3c, B3LYP-3c
        return ["CBS-QB3", "CBS-4M", "CBS-APNO", "ROCBS-QB3", "G1", "G2", "G2MP2", "G3", "G3MP2", "G3B3", "G3MP2B3", "G4", "G4MP2",
                "W1U", "W1BD", "W1RO"].contains(m)
    }
}

public enum CalcInputWriter {
    /// Input text for the spec's program. For xtb this is the XYZ geometry; use
    /// `XTBInput.arguments(for:)` for the command line and `XTBInput.xcontrol(for:)` for constraints.
    public static func write(_ spec: CalcSpec) throws -> String {
        let errs = spec.validationErrors()
        if !errs.isEmpty { throw MolIOError.unsupported(errs.joined(separator: "; ")) }
        switch spec.program {
        case .gaussian: return GaussianJob(spec: spec).inputText
        case .orca: return OrcaInput.write(spec)
        case .qchem: return QChemInput.write(spec)
        case .xtb: return XYZFormat.write([spec.molecule])
        }
    }
}

// MARK: - Gaussian adapter

extension GaussianJob {
    /// A Gaussian job equivalent to a program-neutral spec.
    public init(spec: CalcSpec) {
        var route = GaussianRoute()
        route.printLevel = "#P"
        let m = spec.method
        // Composite models (CBS-QB3, G4, …) pick the open-shell treatment themselves; "RO…" is already a choice.
        let mu = m.uppercased()
        let prefix = (spec.unrestricted == true && !mu.hasPrefix("U") && !mu.hasPrefix("RO") && !CalcSpec.isComposite(m)) ? "U" : ""
        route.method = prefix + m
        route.basis = spec.basis.isEmpty || CalcSpec.isBasisFree(m) ? nil : spec.basis   // composites/semiempirical bring their own
        var jobs: [String] = []
        let tight = spec.tightOptimization ? ",Tight" : ""
        let opt = spec.constrains ? "Opt(ModRedundant\(tight))" : "Opt" + (tight.isEmpty ? "" : "(Tight)")
        switch spec.task {
        case .energy: break
        case .gradient: jobs.append("Force")
        case .optimize: jobs.append(opt)
        case .frequencies: jobs.append("Freq")
        case .optimizeAndFrequencies:
            jobs.append(opt)
            jobs.append("Freq")
        case .transitionState:
            jobs.append("Opt(TS,CalcFC,NoEigenTest\(spec.constrains ? ",ModRedundant" : "")\(tight))")
            if spec.computeFrequenciesAfterTS { jobs.append("Freq") }
        case .scan: jobs.append("Opt(ModRedundant\(tight))")
        case .irc:
            let i = spec.irc
            var o = [i.hessian == .every ? "CalcAll" : i.hessian == .read ? "RCFC" : "CalcFC"]
            switch i.direction {
            case .both: break
            case .forward: o.append("Forward")
            case .reverse: o.append("Reverse")
            case .downhill: o.append("Downhill")
            }
            o.append("MaxPoints=\(i.maxPoints)")
            if let s = i.stepSize { o.append("StepSize=\(Int((s * 100).rounded()))") }   // units of 0.01 Bohr
            if let w = i.massWeighted { o.append(w ? "MassWeighted" : "Cartesian") }
            if let a = i.algorithm { o.append(a) }
            jobs.append("IRC(" + o.joined(separator: ",") + ")")
        case .conformerSearch: jobs.append("Opt")   // ORCA only (validationErrors); never offered for Gaussian
        }
        if let td = spec.excitedStates {
            var o = ["NStates=\(td.roots)"]
            if td.rootTriplet { o.append("Triplets") } else if td.triplets { o.append("50-50") }
            if let r = td.root { o.append("Root=\(r)") }
            jobs.append((td.tammDancoff ? "TDA" : "TD") + "(" + o.joined(separator: ",") + ")")
        }
        route.jobTypes = jobs
        var kw: [String] = []
        switch spec.dispersion {
        case .d3zero: kw.append("EmpiricalDispersion=GD3")
        case .d3bj: kw.append("EmpiricalDispersion=GD3BJ")
        case .d4, .none: break   // D4 is not a Gaussian keyword
        }
        kw.append(contentsOf: spec.extraKeywords)
        route.keywords = kw
        if let s = spec.solvation {
            route.solvation = GaussianSolvation(model: s.model == .smd ? "SMD" : s.model == .cpcm ? "CPCM" : s.model == .iefpcm ? "PCM" : nil, solvent: s.solvent)
            if s.custom != nil {
                route.solvation?.solvent = "Generic"; route.solvation?.options = ["Read"]
                if route.solvation?.model == nil { route.solvation?.model = "PCM" }
            }
        }
        var link0 = Link0()
        if spec.task == .irc, spec.irc.hessian == .read { link0.oldCheckpoint = spec.irc.hessianFile.trimmingCharacters(in: .whitespaces) }
        link0.nprocShared = spec.nprocs > 0 ? spec.nprocs : nil   // 0 = not set: no %nprocshared / %mem
        link0.memory = spec.memoryMB > 0 ? "\(spec.memoryMB)MB" : nil
        if let c = spec.checkpointName { link0.checkpoint = c.hasSuffix(".chk") ? c : c + ".chk" }
        var mod: [String] = []
        if spec.constrains {
            for a in spec.frozenAtoms { mod.append("X \(a + 1) F") }
            for c in spec.frozenCoordinates { mod.append("\(["", "", "B", "A", "D"][min(c.count, 4)]) \(c.map { String($0 + 1) }.joined(separator: " ")) F") }
        }
        if spec.task == .scan, let s = spec.scan {
            let tag = ["", "", "B", "A", "D"][min(s.atoms.count, 4)]
            let ids = s.atoms.map { String($0 + 1) }.joined(separator: " ")
            // With the start value: without it Gaussian scans from the value the structure has now.
            mod.append("\(tag) \(ids) \(String(format: "%.4f", s.start)) S \(s.steps - 1) \(String(format: "%.4f", s.stepSize))")
        }
        let title = spec.title.isEmpty ? (spec.molecule.title.isEmpty ? "VibeView calculation" : spec.molecule.title) : spec.title
        let extra = spec.extraInput.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections = extra.isEmpty ? [] : [extra]
        // The PCM input comes after a basis set and pseudopotentials. SMD needs all seven numbers.
        if let s = spec.solvation, let c = s.custom {
            func n(_ v: Double?) -> String { String(format: "%.6f", v ?? 0) }
            var l = ["Eps=" + n(c.epsilon), "EpsInf=" + n(c.epsilonInfinity)]
            if s.model == .smd {
                l += ["HbondAcidity=" + n(c.acidity), "HbondBasicity=" + n(c.basicity), "SurfaceTensionAtInterface=" + n(c.surfaceTension),
                      "CarbonAromaticity=" + n(c.aromaticity), "ElectronegativeHalogenicity=" + n(c.halogenicity)]
            }
            sections.append(l.joined(separator: "\n"))
        }
        self.init(link0: link0, route: route, title: title, molecule: spec.molecule,
                  modRedundant: mod, extraSections: sections)
    }
}
