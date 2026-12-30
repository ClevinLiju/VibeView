import Foundation
import MolCore
import MolSIMD

// CP2K output (Quickstep, xTB, DFTB). Layouts from CP2K 2.2-2026 files and from its write statements.
//
// The output prints only the starting structure; the structures of an optimisation or MD run are in
// `<project>-pos-1.xyz`, which `CompanionFiles.mergeCP2K` reads next to the output. Without it the document shows the
// starting structure with its own energy, and a message says where the others are. Vibrational analyses print
// everything: modes (Cartesian displacements, two decimals), IR intensities and the thermochemistry.

public struct CP2KOutput: Sendable {
    /// Charges, dipole and levels of one SCF.
    struct Properties: Sendable {
        var mulliken: [Double] = [], spins: [Double] = [], hirshfeld: [Double] = []
        var dipole: Vec3?
        var alpha: [Level] = [], beta: [Level] = []
        struct Level: Sendable { var energy: Double; var occupied: Bool }
    }
    public var version: String?
    /// Names the companion files: `<project>-pos-1.xyz`, `<project>-1.cell`.
    public var project: String?
    public var runType: String?
    public var result = CalculationResult()
    /// What the output says about step k of the optimiser.
    var steps: [Int: (energy: Double, info: OptimizationStepInfo)] = [:]
    var converged: Bool?
    var last = Properties()

    static func fail(_ m: String) -> MolIOError { .parse(format: "CP2K output", line: nil, message: m) }

    public static func read(url: URL) throws -> CP2KOutput { try parse(try readText(url)) }

    public static func looksLike(_ head: String) -> Bool { head.fastContains("CP2K| version string") }

    static let hartreePerKJ = 1 / 2625.4996394799

    /// The names printed as "FUNCTIONAL| NAME:" → the usual name of the functional.
    static func functional(_ parts: [String], exact: Double?) -> String? {
        let set = Set(parts.map { $0.uppercased() })
        guard !set.isEmpty else { return nil }
        if let x = exact, x > 0 {
            if set.contains("PBE"), abs(x - 0.25) < 1e-3 { return "PBE0" }
            if set.contains("LYP"), set.contains("BECKE88"), abs(x - 0.2) < 1e-3 { return "B3LYP" }
        }
        let names: [(Set<String>, String)] = [(["BECKE88", "LYP"], "BLYP"), (["BECKE88", "P86C"], "BP86"), (["PBE"], "PBE"), (["PADE"], "LDA"), (["TPSS"], "TPSS"),
                                              (["XC_GGA_X_PBE", "XC_GGA_C_PBE"], "PBE"), (["XC_MGGA_X_SCAN", "XC_MGGA_C_SCAN"], "SCAN"), (["XC_MGGA_X_R2SCAN", "XC_MGGA_C_R2SCAN"], "r2SCAN")]
        let name = names.first { $0.0 == set }?.1 ?? parts.joined(separator: "+")
        return exact.map { $0 > 0 ? "\(name) with \(Int(($0 * 100).rounded())) % exact exchange" : name } ?? name
    }

    public static func parse(_ text: String) throws -> CP2KOutput {
        let lines = splitLines(text)
        guard lines.contains(where: { $0.fastContains("CP2K| version string") || $0.fastContains("PROGRAM STARTED AT") }) else {
            throw fail("no \"CP2K| version string\" line")
        }
        var out = CP2KOutput()
        var d = ProgramOutputData()
        var vectors: [Character: Vec3] = [:], periodic = true
        var elements: [Int] = [], positions: [Vec3] = []
        var energy: Double?, minimum: Double?, thermal: Double?
        var current = Properties(), first: Properties?
        var charge = 0, mult = 1, unrestricted = false
        var functionals: [String] = [], exact: Double?, method: String?, dispersion: String?
        var basis: [String] = [], electrons: Int?
        var th = ThermochemistrySummary(), entropy: Double?
        var modes: [NormalMode] = [], pending: [NormalMode] = []
        var levelSpin = 0

        /// Text after the last run of two blanks or more: the value of a "TAG| Name      value" line.
        func value(_ t: Substring) -> Substring { t.range(of: "  ", options: .backwards).map { trimBlanks(t[$0.upperBound...]) } ?? "" }
        func bracketless(_ t: Substring) -> Double? { tokens(t).last.flatMap { parseFortranDouble($0) }.flatMap { $0.isFinite ? $0 : nil } }
        /// The numbers after "VIB|Frequency (cm^-1)" and its like.
        func row(_ t: Substring) -> [Double] { t.lastIndex(of: ")").map { ProgramOutputText.numbers(t[t.index(after: $0)...]) } ?? [] }

        var i = 0, nextReport = 0
        while i < lines.count {
            if i >= nextReport { try ReadProgress.report(i, of: lines.count); nextReport = i + 4096 }
            let t = trimBlanks(lines[i])
            i += 1
            guard let c = t.utf8.first else { continue }
            if c >= 48 && c <= 57 { continue }
            switch c {
            case UInt8(ascii: "C"):
                if t.fastHasPrefix("CP2K| version string") { out.version = tokens(t).firstIndex(of: "version").flatMap { _ in t.range(of: "CP2K version ").map { String(tokens(t[$0.upperBound...]).first ?? "") } } }
                else if t.fastHasPrefix("CELL| Vector ") {   // "CELL| Vector a [angstrom]:   6.379  0.000  0.000   |a| =   6.379011"
                    guard let r = t.fastRange(of: "]:"), let bar = t[r.upperBound...].firstIndex(of: "|"), let v = ProgramOutputText.vec(ProgramOutputText.numbers(t[r.upperBound..<bar])) else { break }
                    // Three decimals only; the length has six in newer versions.
                    let length = bracketless(t) ?? 0, l = simd_length(v)
                    vectors[t[t.index(t.startIndex, offsetBy: 13)]] = l > 0 && abs(length - l) < 0.002 ? v * (length / l) : v
                } else if t.fastHasPrefix("CELL| Periodicity"), t.hasSuffix("NONE") { periodic = false }
                else if t.fastHasPrefix("CP2K  "), tokens(t).count == 7 { d.info.wallTimeSeconds = bracketless(t) }
            case UInt8(ascii: "P"):
                if t.fastHasPrefix("POISSON| Periodicity"), t.hasSuffix("NONE") { periodic = false }
            case UInt8(ascii: "G"):
                if t.fastHasPrefix("GLOBAL| Project name") { out.project = String(value(t)) }
                else if t.fastHasPrefix("GLOBAL| Run type") { out.runType = String(value(t)).uppercased() }
                else if t.fastHasPrefix("GFN"), t.fastContains("-xTB"), method == nil { method = String(tokens(t)[0]) }
            case UInt8(ascii: "M"):
                if t.fastHasPrefix("MODULE QUICKSTEP:"), t.fastContains("ATOMIC COORDINATES"), positions.isEmpty {
                    let scale = t.lowercased().contains("bohr") ? bohrToAngstrom : 1
                    var j = i
                    while j < lines.count, positions.isEmpty || !trimBlanks(lines[j]).isEmpty {   // "1  1 O  8  x y z  Z(eff) mass"
                        let tk = tokens(lines[j])
                        if tk.count >= 7, Int(tk[0]) != nil, let z = Int(tk[3]), z > 0, z < 119, let p = ProgramOutputText.vec(tk[4...6].compactMap { parseFortranDouble($0) }), p.x.isFinite, p.y.isFinite, p.z.isFinite {
                            elements.append(z); positions.append(p * scale)
                        } else if !positions.isEmpty || j > i + 5 { break }
                        j += 1
                    }
                    i = j
                } else if t.fastHasPrefix("Mulliken Population Analysis") {
                    var q: [Double] = [], s: [Double] = [], j = i
                    while j < lines.count, j < i + 4 || !q.isEmpty {   // atom element kind population[s] net [spin]
                        let tk = tokens(lines[j])
                        if tk.count >= 5, Int(tk[0]) != nil {
                            guard let v = Double(tk[tk.count >= 7 ? 5 : 4]), v.isFinite else { break }
                            q.append(v)
                            if tk.count >= 7, let m = Double(tk[6]), m.isFinite { s.append(m) }
                        } else if !q.isEmpty { break }
                        j += 1
                    }
                    if !q.isEmpty { current.mulliken = q; current.spins = s; i = j }
                } else if t.fastHasPrefix("MO| ") {
                    if t.fastContains("EIGENVALUES AND OCCUPATION") {
                        levelSpin = t.fastContains("BETA") ? 1 : 0
                        if levelSpin == 0 { current.alpha = []; current.beta = [] } else { current.beta = [] }
                    } else {   // "MO|  1   -2.830183   -77.013207   2.000000"
                        let v = ProgramOutputText.numbers(t.dropFirst(3))
                        guard v.count == 4 else { break }
                        let l = Properties.Level(energy: v[1], occupied: v[3] > (unrestricted ? 0.5 : 1))
                        if levelSpin == 0 { current.alpha.append(l) } else { current.beta.append(l) }
                    }
                }
            case UInt8(ascii: "H"):
                if t.fastHasPrefix("Hirshfeld Charges") || t.fastHasPrefix("Hirschfeld Charges") {
                    var q: [Double] = [], j = i
                    while j < lines.count, j < i + 5 || !q.isEmpty {
                        let tk = tokens(lines[j])
                        if tk.count >= 6, Int(tk[0]) != nil, let v = tk.last.flatMap({ Double($0) }), v.isFinite { q.append(v) } else if !q.isEmpty { break }
                        j += 1
                    }
                    if !q.isEmpty { current.hirshfeld = q; i = j }
                } else if t.fastHasPrefix("HFX_INFO| FRACTION") { exact = bracketless(t).flatMap { abs($0) <= 100 ? $0 : nil } }
            case UInt8(ascii: "D"):
                if t.fastHasPrefix("DFT| Multiplicity") { mult = bracketless(t).flatMap { $0 >= 1 && $0 < 1000 ? Int($0) : nil } ?? 1 }
                else if t.fastHasPrefix("DFT| Charge") { charge = bracketless(t).flatMap { abs($0) < 1000 ? Int($0) : nil } ?? 0 }
                else if t.fastHasPrefix("DFT| Spin unrestricted") { unrestricted = true }
                else if t.fastHasPrefix("Dipole moment [Debye]"), i < lines.count {   // "X=  -0.24 Y=  1.93 Z= -0.91  Total= 2.15"
                    let l = lines[i]
                    if let x = ProgramOutputText.number(after: "X=", in: l), let y = ProgramOutputText.number(after: "Y=", in: l), let z = ProgramOutputText.number(after: "Z=", in: l),
                       x.isFinite, y.isFinite, z.isFinite { current.dipole = Vec3(x, y, z) }
                }
            case UInt8(ascii: "F"):
                if t.fastHasPrefix("FUNCTIONAL| "), t.hasSuffix(":") {
                    let name = String(t.dropFirst(12).dropLast())
                    if !name.contains(" "), !functionals.contains(name) { functionals.append(name) }
                }
            case UInt8(ascii: "v"):
                if t.fastHasPrefix("vdW POTENTIAL|") {
                    if t.fastContains("DFT-D4") { dispersion = "D4" } else if t.fastContains("DFT-D3") { dispersion = dispersion ?? "D3" }
                    else if t.fastContains("BJ Damping") { dispersion = "D3BJ" } else if t.fastContains("DFT-D2") { dispersion = "D2" }
                }
            case UInt8(ascii: "N"):
                if t.fastHasPrefix("Number of electrons:"), electrons == nil { electrons = bracketless(t).flatMap { $0 >= 0 && $0 < 1e8 ? Int($0) : nil } }
            case UInt8(ascii: "E"):
                if t.fastHasPrefix("ENERGY| Total FORCE_EVAL"), let e = bracketless(t) {
                    if energy == nil { energy = e; first = current }
                    out.last = current; current = Properties()
                } else if t.fastHasPrefix("Eigenvalues of the occupied subspace spin") {
                    let beta = t.hasSuffix(" 2")
                    var v: [Properties.Level] = [], j = i + 1   // the dashes under the title
                    while j < lines.count {
                        let n = ProgramOutputText.numbers(lines[j])
                        if n.isEmpty { break }
                        v += n.map { .init(energy: $0, occupied: true) }; j += 1
                    }
                    if beta { current.beta = v } else { current.alpha = v; current.beta = [] }
                    i = j
                }
            case UInt8(ascii: "O"):
                if t.fastHasPrefix("Orbital Basis Set") {
                    let b = String(value(t))
                    if !b.isEmpty, !basis.contains(b) { basis.append(b) }
                } else if t.fastHasPrefix("OPT| Step number"), let k = tokens(t).last.flatMap({ Int($0) }) { optimiserStep(k) }
            case UInt8(ascii: "-"):
                if t.fastContains("Informations at step ="), let k = ProgramOutputText.int(after: "step =", in: t) { optimiserStep(k) }
            case UInt8(ascii: "*"):
                if t.fastContains("GEOMETRY OPTIMIZATION COMPLETED") { out.converged = true }
                else if t.fastContains("MAXIMUM NUMBER OF OPTIMIZATION STEPS REACHED") {
                    out.converged = false
                    d.messages.append("The largest number of steps was reached before the optimisation converged")
                } else if t.fastContains("PROGRAM ENDED AT") { d.normalTermination = true }
                else if t.fastContains("SCF run NOT converged"), !d.messages.contains("The electronic self-consistency was not reached") { d.messages.append("The electronic self-consistency was not reached") }
                else if t.fastContains("[ABORT]"), d.messages.count < 5 { d.messages.append("CP2K stopped with an error") }
            case UInt8(ascii: "V"):
                guard t.fastHasPrefix("VIB|") else { break }
                let u = trimBlanks(t.dropFirst(4))
                if u.fastHasPrefix("Frequency (cm^-1)") {
                    modes += pending
                    pending = row(u).map { NormalMode(frequency: $0, irIntensity: 0, displacements: [Vec3](repeating: .zero, count: positions.count)) }
                } else if u.fastHasPrefix("IR int (KM/Mole)") {   // "Intensities" of old versions have no unit: left out
                    for (k, v) in row(u).enumerated() where k < pending.count { pending[k].irIntensity = v }
                } else if u.fastHasPrefix("Raman (A^4/amu)") {
                    for (k, v) in row(u).enumerated() where k < pending.count { pending[k].ramanActivity = v }
                } else if u.fastHasPrefix("Red.Masses (a.u.)") {   // amu, in spite of the label
                    for (k, v) in row(u).enumerated() where k < pending.count { pending[k].reducedMass = v }
                } else if u.fastHasPrefix("Minimum Structure - Energy"), i < lines.count { minimum = bracketless(lines[i]) }
                else if u.fastHasPrefix("Temperature [K]") { th.temperature = bracketless(u) }
                else if u.fastHasPrefix("Pressure [Pa]") { th.pressure = bracketless(u).map { $0 / 101325 } }
                else if u.fastHasPrefix("Electronic energy (U)") { thermal = bracketless(u).map { $0 * hartreePerKJ } }
                else if u.fastHasPrefix("Zero-point correction") { th.zeroPointEnergy = bracketless(u).map { $0 * hartreePerKJ } }
                else if u.fastHasPrefix("Entropy [kJ") { entropy = bracketless(u).map { $0 * hartreePerKJ } }
                else if u.fastHasPrefix("Enthalpy correction (H-U)") { th.enthalpyCorrection = bracketless(u).map { $0 * hartreePerKJ } }
                else if u.fastHasPrefix("Gibbs energy correction") { th.gibbsCorrection = bracketless(u).map { $0 * hartreePerKJ } }
            case UInt8(ascii: "A"):
                if t.fastHasPrefix("ATOM  EL"), !pending.isEmpty {   // atoms held fixed are not listed: they don't move
                    while i < lines.count {
                        let tk = tokens(lines[i])
                        guard tk.count >= 5, let a = Int(tk[0]), a >= 1, a <= positions.count else { break }
                        let v = ProgramOutputText.numbers(lines[i][tk[1].endIndex...])
                        for k in pending.indices { if let p = ProgramOutputText.vec(v, 3 * k) { pending[k].displacements[a - 1] = p } }
                        i += 1
                    }
                }
            default: break
            }
        }

        /// The block after "Informations at step = k" (up to 9.x) or "OPT| Step number k".
        func optimiserStep(_ k: Int) {
            var s = OptimizationStepInfo(), e: Double?, answers: [Bool] = []
            var j = i
            while j < min(lines.count, i + 45) {
                var l = trimBlanks(lines[j])
                if l.fastHasPrefix("OPT| ") { l = trimBlanks(l.dropFirst(5)) }
                if l.fastHasPrefix("-----") || l.fastHasPrefix("*****") { break }
                let w = l.lowercased()
                if w.hasPrefix("total energy"), !w.contains("[") || w.contains("[hartree]") { e = bracketless(l) }
                else if w.hasPrefix("real energy change") || w.hasPrefix("effective energy change [hartree]") { s.energyChange = bracketless(l) }
                else if w.hasPrefix("max. step size") || w.hasPrefix("maximum step size  ") { s.maxStep = bracketless(l) }
                else if w.hasPrefix("rms step size  ") { s.rmsStep = bracketless(l) }
                else if w.hasPrefix("max. gradient") || w.hasPrefix("maximum gradient  ") { s.maxForce = bracketless(l) }
                else if w.hasPrefix("rms gradient  ") { s.rmsForce = bracketless(l) }
                else if w.hasPrefix("conv") || w.contains("is converged"), w.hasSuffix(" yes") || w.hasSuffix(" no") { answers.append(w.hasSuffix(" yes")) }
                j += 1
            }
            if answers.count >= 4 { s.converged = !answers.contains(false) }
            if let e { out.steps[k] = (e, s) }
            i = j
        }

        modes += pending
        guard !positions.isEmpty else { throw fail("no atomic coordinates (they are printed when PRINT_LEVEL is at least LOW)") }

        // A property printed after the energy (or in a run cut short) belongs to the last SCF.
        out.fold(current)
        let vibrations = !modes.isEmpty
        var cell: UnitCell?
        if periodic, let a = vectors["a"], let b = vectors["b"], let c = vectors["c"] { cell = ProgramOutputText.cell(a, b, c) }
        let atoms = zip(elements, positions).enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element.0, position: $0.element.1) }
        let start = Molecule(atoms: atoms, charge: charge, multiplicity: mult, cell: cell)
        let e0 = vibrations ? minimum ?? thermal ?? energy : energy
        var info = OptimizationStepInfo()
        if let s = out.steps[0], out.steps.count > 1 { info = s.info }
        d.frames = [ProgramOutputFrame(molecule: start, energy: e0, info: info)]
        let moved = out.steps.keys.contains { $0 > 0 } || out.isDynamics
        let p = moved ? first ?? out.last : out.last
        if !vibrations { p.fill(&d, atoms: atoms.count) }
        d.modes = modes.sorted { $0.frequency < $1.frequency }
        if th.gibbsCorrection != nil || th.zeroPointEnergy != nil {
            if let s = entropy, let T = th.temperature { th.entropy = s * T }
            th.electronicEnergy = e0
            d.thermo = th
        }

        var r = d.info
        r.method = method ?? functional(functionals, exact: exact)
        r.methodFamily = method != nil ? "Semiempirical" : r.method == nil ? nil : "DFT"
        r.reference = r.method == nil ? nil : unrestricted ? "UKS" : "RKS"
        r.exactExchange = exact
        r.dispersion = dispersion
        r.basisSet = basis.count == 1 ? basis[0] : nil
        r.charge = charge; r.multiplicity = mult
        r.electrons = unrestricted ? nil : electrons
        r.jobTypes = [vibrations ? "Frequencies" : ["GEO_OPT": "Optimization", "GEOMETRY_OPTIMIZATION": "Optimization", "CELL_OPT": "Cell relaxation", "MD": "Molecular dynamics",
                                                    "MOLECULAR_DYNAMICS": "Molecular dynamics", "BAND": "Reaction path"][out.runType ?? ""] ?? "Single point"]
        d.info = r
        if moved {
            let name = "\(out.project ?? "PROJECT")-pos-1.xyz"
            let end = out.steps.max { $0.key < $1.key }
            d.messages.append("CP2K prints only the starting structure here. The others are in \(name): keep it in the same folder to see them"
                + (end.map { " (last step: \($0.key), energy \(String(format: "%.8f", $0.value.energy)) Eh)" } ?? ""))
        }
        out.result = d.makeResult(program: "CP2K", version: out.version)
        if !vibrations, p.hirshfeld.count == atoms.count { out.result.extras?.charges["Hirshfeld"] = p.hirshfeld }
        return out
    }

    var isDynamics: Bool { runType == "MD" || runType == "MOLECULAR_DYNAMICS" }

    mutating func fold(_ p: Properties) {
        if !p.mulliken.isEmpty { last.mulliken = p.mulliken; last.spins = p.spins }
        if !p.hirshfeld.isEmpty { last.hirshfeld = p.hirshfeld }
        if p.dipole != nil { last.dipole = p.dipole }
        if !p.alpha.isEmpty { last.alpha = p.alpha; last.beta = p.beta }
    }
}

extension CP2KOutput.Properties {
    func fill(_ d: inout ProgramOutputData, atoms: Int) {
        if mulliken.count == atoms { d.mulliken = mulliken }
        if spins.count == atoms { d.spins = spins }
        d.dipoleDebye = dipole
        d.alpha = alpha.map { ($0.energy, $0.occupied) }
        d.beta = beta.map { ($0.energy, $0.occupied) }
    }
}

extension CompanionFiles {
    /// `<project>-pos-1.xyz` of a CP2K run: "i = 3, E = -17.1643766833" per frame (MD adds "time = 1.5"). The frames
    /// follow the starting structure; the optimiser's numbers come from the output. `<project>-1.cell` holds the cells.
    static func mergeCP2K(into loaded: inout LoadedMolecularFile, primaryURL url: URL) -> [CompanionFile] {
        guard loaded.molecules.count == 1, let result = loaded.result, result.normalModes.isEmpty, let run = try? CP2KOutput.read(url: url),
              let project = run.project, !project.isEmpty, !project.contains(where: { "/\\:".contains($0) }) else { return [] }
        let dir = url.deletingLastPathComponent()
        let u = dir.appendingPathComponent(project + "-pos-1.xyz")
        guard FileManager.default.fileExists(atPath: u.path) else { return [] }
        func skipped(_ note: String) -> [CompanionFile] { [CompanionFile(url: u, role: .trajectory, used: false, note: note)] }
        guard let frames = try? XYZFormat.read(url: u).filter({ !$0.atoms.isEmpty }), !frames.isEmpty else { return skipped("unreadable") }
        let start = loaded.molecule
        guard frames.allSatisfy({ $0.atoms.map(\.atomicNumber) == start.atoms.map(\.atomicNumber) }) else { return skipped("skipped: other atoms than in the output") }
        let numbers = frames.map { ProgramOutputText.int(after: "i =", in: Substring($0.title.replacingOccurrences(of: ",", with: " "))) }
        let energies = frames.map { XYZFormat.commentEnergy($0.title) }
        guard energies.allSatisfy({ $0 != nil }) else { return skipped("skipped: no energies in it") }

        // Step number, then time and the nine components of the cell (Å).
        var cells: [Int: UnitCell] = [:]
        let c = dir.appendingPathComponent(project + "-1.cell")
        var report: [CompanionFile] = []
        if FileManager.default.fileExists(atPath: c.path), let text = try? readText(c) {
            for l in splitLines(text) where !trimBlanks(l).hasPrefix("#") {
                let v = ProgramOutputText.numbers(l)
                guard v.count >= 11, let k = Int(exactly: v[0]), let p = ProgramOutputText.vec(v, 2), let q = ProgramOutputText.vec(v, 5), let r = ProgramOutputText.vec(v, 8) else { continue }
                cells[k] = ProgramOutputText.cell(p, q, r)
            }
            report.append(CompanionFile(url: c, role: .geometry, used: !cells.isEmpty, note: "\(cells.count) cells"))
        }
        let cellMoves = run.runType == "CELL_OPT"

        var steps: [Molecule] = [], values: [Double] = [], info: [OptimizationStepInfo] = []
        if numbers.first != .some(0), let e = result.energies.first {
            steps = [start]; values = [e]; info = [result.extras?.stepInfo?.first ?? OptimizationStepInfo()]
        }
        for (k, f) in frames.enumerated() {
            var m = start
            for a in m.atoms.indices { m.atoms[a].position = f.atoms[a].position }
            if start.cell != nil { m.cell = f.cell ?? numbers[k].flatMap { cells[$0] } ?? (cellMoves && numbers[k] != 0 ? nil : start.cell) }
            steps.append(m); values.append(energies[k]!)
            info.append(numbers[k].flatMap { run.steps[$0]?.info } ?? OptimizationStepInfo())
        }
        var r = result
        r.steps = steps; r.energies = values
        var x = r.extrasOrEmpty
        x.finalEnergy = values.last
        x.stepInfo = info.contains { !$0.isEmpty } ? info : nil
        x.optimizationConverged = run.isDynamics ? nil : run.converged
        x.messages.removeAll { $0.hasPrefix("CP2K prints only the starting structure") }
        if cellMoves, cells.isEmpty, start.cell != nil { x.messages.append("The cell changes in this run: \(project)-1.cell is needed to show it") }
        // Charges, levels and dipole of the last SCF, the one of the last structure.
        let n = start.atoms.count
        if run.last.mulliken.count == n { r.mullikenCharges = run.last.mulliken; x.charges["Mulliken"] = run.last.mulliken }
        if run.last.spins.count == n { x.spinDensities["Mulliken"] = run.last.spins }
        if run.last.hirshfeld.count == n { x.charges["Hirshfeld"] = run.last.hirshfeld }
        r.dipole = run.last.dipole ?? r.dipole
        r.extras = x
        loaded.result = r
        loaded.molecules = steps
        return report + [CompanionFile(url: u, role: .trajectory, used: true, note: "\(frames.count) structures")]
    }
}
