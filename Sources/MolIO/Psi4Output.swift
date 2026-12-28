import Foundation
import MolCore
import MolSIMD

// Psi4 output. Layouts from Psi4 1.1-1.7 files: single points (HF, DFT, MPn, coupled cluster, CI, density cumulant),
// optimisations (optking), frequencies.
//
// A frame is a geometry with an SCF; a correlated energy printed after it replaces the SCF energy, the one the input
// asked for when it can be told. Frequencies by finite differences run an SCF at every displaced geometry: only the
// reference geometry, the one in the middle of them, is kept. When a file holds several molecules (scans over systems,
// counterpoise and SAPT fragments) the frames of the largest one are shown.

public struct Psi4Output: Sendable {
    public var version: String?
    public var result = CalculationResult()

    static func fail(_ m: String) -> MolIOError { .parse(format: "Psi4 output", line: nil, message: m) }

    public static func read(url: URL) throws -> Psi4Output { try parse(try readText(url)) }

    public static func looksLike(_ head: String) -> Bool {
        head.fastContains("An Open-Source Ab Initio Electronic Structure Package") && (head.fastContains("Psi4") || head.fastContains("PSI4"))
    }

    struct Step {
        var elements: [Int], positions: [Vec3], charge: Int, multiplicity: Int
        var scf: Double
        var correlated: [(label: String, energy: Double)] = []
        var info = OptimizationStepInfo()
    }

    /// "DF-MP2" → "MP2"; nil when the label is no method of its own (spin-scaled variants, components).
    static func correlatedLabel(_ raw: Substring) -> String? {
        var l = trimBlanks(raw)
        if l.hasPrefix("*") { l = trimBlanks(l.dropFirst()) }
        if l.hasPrefix("DF-") { l = l.dropFirst(3) }
        guard !l.isEmpty, !l.contains(" ") else { return nil }
        let u = l.uppercased()
        let known = ["MP", "OMP", "CC", "LCC", "OLCC", "BCC", "QCI", "CEPA", "DC-", "ODC-", "CI", "FCI", "ACPF", "AQCC"]
        return known.contains { u.hasPrefix($0) } ? String(l) : nil
    }

    /// The step nearest to all the others: the reference geometry of a set of finite displacements.
    static func middle(_ s: ArraySlice<Step>) -> Int {
        guard let first = s.last, s.count > 2, s.count * s.count * first.positions.count < 50_000_000 else { return s.startIndex }
        var best = s.startIndex, least = Double.infinity
        for i in s.indices where s[i].elements == first.elements {
            var sum = 0.0
            for j in s.indices where s[j].elements == first.elements {
                var q = 0.0
                for a in s[i].positions.indices { let d = s[i].positions[a] - s[j].positions[a]; q += simd_dot(d, d) }
                sum += q.squareRoot()
            }
            if sum < least - 1e-9 { least = sum; best = i }
        }
        return best
    }

    public static func parse(_ text: String) throws -> Psi4Output {
        let lines = splitLines(text)
        guard lines.prefix(400).contains(where: { $0.fastContains("Ab Initio Electronic Structure Package") }) else { throw fail("no Psi4 banner") }
        var out = Psi4Output()
        var d = ProgramOutputData()
        var steps: [Step] = []
        var elements: [Int] = [], positions: [Vec3] = [], charge = 0, mult = 1
        var task: String?                       // the method in energy('…'), optimize('…')
        var displaced: Int?                     // index of the first step that may be a displacement
        var modes: [NormalMode] = [], pending: [NormalMode] = []
        var th = ThermochemistrySummary(), entropyPerK: Double?
        var reference: String?, functional: String?, dispersion: String?, basis: String?, basisName: String?
        var optimised = false, hessian = false

        func last(_ t: Substring, before unit: String) -> Double? {
            guard let r = t.fastRange(of: unit) else { return nil }
            return tokens(t[..<r.lowerBound]).last.flatMap { Double($0) }.flatMap { $0.isFinite ? $0 : nil }
        }
        func integer(_ key: String, _ t: Substring) -> Int? {
            guard let r = t.fastRange(of: key) else { return nil }
            return Int(trimBlanks(t[r.upperBound...]).prefix { $0 == "-" || $0 == "+" || $0.isNumber })
        }
        func columns(_ t: Substring) -> [Substring] { t.fastRange(of: "]").map { tokens(t[$0.upperBound...]) } ?? [] }
        func endDisplacements() {
            guard let from = displaced else { return }
            displaced = nil
            guard from < steps.count else { return }
            let keep = middle(steps[from...]), s = steps[keep]
            steps.removeSubrange((keep == from ? from : from + 1)...)
            steps.append(s)
        }
        func beginDisplacements() {
            if displaced == nil { displaced = max(0, steps.count - 1) }
        }

        /// "* CCSD(T) total energy = -75.01", "DF-MP2 Total Energy (a.u.) : -76.2", "FCI Root 0 energy = -278.79"
        func correlated(_ t: Substring) {
            guard !steps.isEmpty, let e = tokens(t).last.flatMap({ Double($0) }), e.isFinite else { return }
            if let r = t.fastRange(of: " total energy") ?? t.fastRange(of: " Total Energy") {
                guard t[r.upperBound...].contains(where: { $0 == "=" || $0 == ":" }), let l = Self.correlatedLabel(t[..<r.lowerBound]) else { return }
                steps[steps.count - 1].correlated.append((l, e))
            } else if let r = t.fastRange(of: " Root 0 energy ="), let l = Self.correlatedLabel(t[..<r.lowerBound]) {
                steps[steps.count - 1].correlated.append((l, e))
            }
        }

        var i = 0, nextReport = 0
        while i < lines.count {
            if i >= nextReport { try ReadProgress.report(i, of: lines.count); nextReport = i + 4096 }
            let t = trimBlanks(lines[i])
            i += 1
            guard let c = t.utf8.first else { continue }
            switch c {
            case UInt8(ascii: "P"):
                if out.version == nil, t.fastHasPrefix("Psi4 ") || t.fastHasPrefix("PSI4 "), let v = tokens(t).dropFirst().first, v.first?.isNumber == true { out.version = String(v) }
                else if t.fastHasPrefix("Psi4 wall time for execution:") {   // h:mm:ss.ss
                    let p = (tokens(t).last ?? "").split(separator: ":").compactMap { Double($0) }
                    if p.count == 3 { d.info.wallTimeSeconds = p[0] * 3600 + p[1] * 60 + p[2] }
                } else if t.fastHasPrefix("Psi4 encountered an error"), d.messages.count < 5 { d.messages.append("Psi4 stopped with an error") }
            case UInt8(ascii: "G"):
                if t.fastHasPrefix("Geometry (in ") {
                    let scale = t.fastContains("Bohr") ? bohrToAngstrom : 1
                    var z: [Int] = [], p: [Vec3] = []
                    var j = i
                    while j < lines.count {
                        let tk = tokens(lines[j])
                        if tk.count >= 4, tk[0].first?.isLetter == true, let v = ProgramOutputText.vec(tk[1...3].compactMap { parseFortranDouble($0) }), v.x.isFinite, v.y.isFinite, v.z.isFinite {
                            if let n = ProgramOutputText.element(label: tk[0]) { z.append(n); p.append(v * scale) }   // no ghosts, no dummies
                        } else if !p.isEmpty || j > i + 6 { break }
                        j += 1
                    }
                    if !p.isEmpty {
                        elements = z; positions = p; i = j
                        charge = integer("charge =", t) ?? 0
                        mult = max(1, integer("multiplicity =", t) ?? 1)
                    }
                }
            case UInt8(ascii: "T"):
                if t.fastHasPrefix("Total Energy =") {
                    guard let e = ProgramOutputText.number(after: "=", in: t), e.isFinite, !positions.isEmpty else { break }
                    steps.append(Step(elements: elements, positions: positions, charge: charge, multiplicity: mult, scf: e))
                } else if t.fastHasPrefix("Total Energy  "), t.hasSuffix("[Eh]"), !steps.isEmpty {   // DFMP2 module
                    if let e = last(t, before: "[Eh]") { steps[steps.count - 1].correlated.append(("MP2", e)) }
                } else if t.fastHasPrefix("Total E0,") { th.electronicEnergy = last(t, before: "[Eh]") }
                else if t.fastHasPrefix("Total S "), entropyPerK == nil { entropyPerK = last(t, before: "[mEh/K]").map { $0 / 1000 } }
                else if t.fastHasPrefix("Total H, Enthalpy at") { th.totalEnthalpy = last(t, before: "[Eh]"); th.temperature = last(t, before: "[K]") }
                else if t.fastHasPrefix("Total G, ") { th.totalGibbs = last(t, before: "[Eh]") }
                else if t.fastHasPrefix("Translational S"), th.pressure == nil, let r = t.fastRange(of: "P =") { th.pressure = tokens(t[r.upperBound...]).first.flatMap { Double($0) }.map { $0 / 101325 } }
                else if t.fastHasPrefix("Traceback (most recent call last)"), d.messages.count < 5 { d.messages.append("Psi4 stopped with an error") }
            case UInt8(ascii: "@"):
                if t.fastContains(" Final Energy:") {
                    if let r = tokens(t.dropFirst()).first { reference = String(r.hasPrefix("DF-") ? r.dropFirst(3) : r) }
                    if reference == "MCSCF", !steps.isEmpty, let e = tokens(t).last.flatMap({ Double($0) }), e.isFinite { steps[steps.count - 1].correlated.append(("MCSCF", e)) }
                } else if t.fastHasPrefix("@Final double-hybrid DFT total energy"), !steps.isEmpty, let e = tokens(t).last.flatMap({ Double($0) }), e.isFinite {
                    steps[steps.count - 1].correlated = [("", e)]
                }
            case UInt8(ascii: "="):
                if t.fastHasPrefix("=> "), t.fastContains("Composite Functional") {   // "=> Composite Functional: B3LYP <=" or "=> B3LYP Composite Functional <="
                    let name = t.dropFirst(3).replacingOccurrences(of: "Composite Functional:", with: "").replacingOccurrences(of: "Composite Functional", with: "").replacingOccurrences(of: "<=", with: "")
                    var f = name.trimmingCharacters(in: .whitespaces)
                    if let r = f.range(of: "-D3") ?? f.range(of: "-D4") ?? f.range(of: "-D2") {
                        let tail = f[r.lowerBound...].dropFirst().uppercased()
                        dispersion = tail.contains("BJ") ? "D3BJ" : String(tail.prefix(2))
                        f = String(f[..<r.lowerBound])
                    }
                    functional = f.uppercased() == f || f.lowercased() != f ? f : f.uppercased()
                } else if t.fastHasPrefix("==> Harmonic Vibrational Analysis") { endDisplacements(); hessian = true; modes = []; pending = [] }
                else if t.fastHasPrefix("==> Convergence Check") {   // step, energy, change, max and RMS force, max and RMS displacement
                    for j in i..<min(lines.count, i + 16) where lines[j].hasSuffix("~") {
                        let v = tokens(lines[j]).filter { $0 != "*" && $0 != "o" && $0 != "~" }.compactMap { Double($0) }
                        guard v.count >= 7, v.allSatisfy(\.isFinite), !steps.isEmpty else { continue }
                        optimised = true
                        endDisplacements()
                        steps[steps.count - 1].info = OptimizationStepInfo(maxForce: v[3], rmsForce: v[4], maxStep: v[5], rmsStep: v[6], energyChange: v[0] > 1 ? v[2] : nil)
                        break
                    }
                }
            case UInt8(ascii: "/"):
                if t.fastContains("FiniteDifference Computations") || t.fastContains("Loading displacement") { beginDisplacements() }
                else if t.fastContains("FiniteDifference Results") { endDisplacements() }
            case UInt8(ascii: "O"):
                if t.fastHasPrefix("Orbital Energies"), displaced == nil || d.alpha.isEmpty {
                    var alpha: [(energy: Double, occupied: Bool)] = [], beta: [(energy: Double, occupied: Bool)] = []
                    var isBeta = false, occupied = false, any = false
                    while i < lines.count {
                        let l = trimBlanks(lines[i])
                        if l.isEmpty || l.hasPrefix("---") { i += 1; continue }
                        if l.hasSuffix("Occupied:") || l.hasSuffix("Virtual:") {
                            isBeta = l.hasPrefix("Beta"); occupied = l.hasSuffix("Occupied:"); any = true; i += 1; continue
                        }
                        let tk = tokens(l)
                        guard any, tk.count % 2 == 0, tk[0].first?.isNumber == true, Double(tk[1]) != nil else { break }
                        for k in stride(from: 1, to: tk.count, by: 2) {
                            guard let e = Double(tk[k]), e.isFinite else { continue }
                            if isBeta { beta.append((e, occupied)) } else { alpha.append((e, occupied)) }
                        }
                        i += 1
                    }
                    if !alpha.isEmpty { d.alpha = alpha; d.beta = beta }
                } else if t.fastHasPrefix("Optimization has") || t.fastHasPrefix("Optimization failed") { d.optimizationConverged = false }
                else { correlated(t) }   // OMP2, ODC-06
            case UInt8(ascii: "M"), UInt8(ascii: "L"):
                if t.fastHasPrefix("Mulliken Charges:") || t.fastHasPrefix("Lowdin Charges:"), displaced == nil || d.mulliken.isEmpty || d.lowdin.isEmpty {
                    var q: [Double] = [], s: [Double] = [], j = i + 1   // centre, symbol, alpha, beta, spin, total
                    while j < lines.count {
                        let tk = tokens(lines[j])
                        guard tk.count >= 6, Int(tk[0]) != nil, let spin = Double(tk[4]), let v = Double(tk[5]), v.isFinite, spin.isFinite else { break }
                        if !tk[1].uppercased().hasPrefix("GH") { q.append(v); s.append(spin) }
                        j += 1
                    }
                    if t.fastHasPrefix("M") { d.mulliken = q; d.spins = s.contains { abs($0) > 5e-6 } ? s : [] } else { d.lowdin = q }
                    i = j
                } else { correlated(t) }   // MP2, LCCD
            case UInt8(ascii: "D"):
                if t.fastHasPrefix("Dipole X "), i + 1 < lines.count, displaced == nil || d.dipoleDebye == nil {   // electronic, nuclear, total in e·a0
                    let v = [t, lines[i], lines[i + 1]].compactMap { tokens($0).last.flatMap { Double($0) } }
                    if let p = ProgramOutputText.vec(v), p.x.isFinite, p.y.isFinite, p.z.isFinite { d.dipoleDebye = p * ProgramOutputText.debyePerAU }
                } else if t.fastHasPrefix("Dipole Moment: [D]"), i < lines.count, displaced == nil || d.dipoleDebye == nil {
                    let l = lines[i]
                    if let x = ProgramOutputText.number(after: "X:", in: l), let y = ProgramOutputText.number(after: "Y:", in: l), let z = ProgramOutputText.number(after: "Z:", in: l),
                       x.isFinite, y.isFinite, z.isFinite { d.dipoleDebye = Vec3(x, y, z) }
                } else { correlated(t) }   // DF-MP2, DC-06
            case UInt8(ascii: "N"):
                if t.fastHasPrefix("Name: ") { basisName = String(trimBlanks(t.dropFirst(6))) }
                else if t.fastHasPrefix("Number of displacements per irrep") { beginDisplacements() }
                else if t.fastHasPrefix("Number of basis functions:"), d.info.basisFunctions == nil { d.info.basisFunctions = ProgramOutputText.int(after: ":", in: t) }
            case UInt8(ascii: "R"):
                if t.fastHasPrefix("Role: ORBITAL") { basis = basisName }
                else if t.fastHasPrefix("Reduced mass [u]") { for (k, v) in columns(t).enumerated() where k < pending.count { pending[k].reducedMass = Double(v) } }
            case UInt8(ascii: "E"):
                if t.fastHasPrefix("Electrons  "), d.info.electrons == nil { d.info.electrons = ProgramOutputText.int(after: "=", in: t) }
            case UInt8(ascii: "V"):
                if hessian, t.fastHasPrefix("Vibration  ") { modes += pending; pending = [] }
            case UInt8(ascii: "F"):
                if hessian, t.fastHasPrefix("Freq [cm^-1]") {   // "137.2458", imaginary "350.1234i"
                    pending = columns(t).compactMap { s in
                        Double(s.hasSuffix("i") ? s.dropLast() : s).flatMap { $0.isFinite ? NormalMode(frequency: s.hasSuffix("i") ? -$0 : $0, irIntensity: 0, displacements: []) : nil }
                    }
                } else if t.fastHasPrefix("Force const [mDyne/A]") { for (k, v) in columns(t).enumerated() where k < pending.count { pending[k].forceConstant = Double(v) } }
                else if t.fastHasPrefix("Final optimized geometry") { optimised = true; d.optimizationConverged = true }
                else { correlated(t) }   // FCI
            case UInt8(ascii: "I"):
                if hessian, t.fastHasPrefix("Irrep"), !pending.isEmpty { for (k, v) in tokens(t).dropFirst().enumerated() where k < pending.count { pending[k].symmetry = String(v) } }
                else if t.fastHasPrefix("IR activ [km/mol]") { for (k, v) in columns(t).enumerated() where k < pending.count { pending[k].irIntensity = Double(v) ?? 0 } }
            case UInt8(ascii: "-"):
                if hessian, !pending.isEmpty, pending[0].displacements.isEmpty {
                    while i < lines.count {
                        let tk = tokens(lines[i])
                        guard tk.count >= 5, Int(tk[0]) != nil else { break }
                        let v = ProgramOutputText.numbers(lines[i][tk[1].endIndex...])
                        for k in pending.indices { if let p = ProgramOutputText.vec(v, 3 * k) { pending[k].displacements.append(p) } }
                        i += 1
                    }
                }
            case UInt8(ascii: "C"):
                if t.fastHasPrefix("Correction ZPE") { th.zeroPointEnergy = last(t, before: "[Eh]") }
                else if t.fastHasPrefix("Correction E ") { th.thermalEnergyCorrection = last(t, before: "[Eh]") }
                else if t.fastHasPrefix("Correction H ") { th.enthalpyCorrection = last(t, before: "[Eh]") }
                else if t.fastHasPrefix("Correction G ") { th.gibbsCorrection = last(t, before: "[Eh]") }
                else if t.fastHasPrefix("Computing second-derivative") || t.fastHasPrefix("Computing gradient from") { endDisplacements() }
                else if t.fastHasPrefix("Could not converge geometry optimization") { d.optimizationConverged = false; optimised = true }
                else { fallthrough }
            default:
                if t.fastHasPrefix("*** Psi4 exiting successfully") { d.normalTermination = true; continue }
                if t.fastHasPrefix("**** Optimization is complete!") { optimised = true; d.optimizationConverged = true; continue }
                if task == nil, steps.isEmpty, c != UInt8(ascii: "#"), let r = ["energy(", "optimize(", "opt(", "gradient(", "frequency(", "frequencies(", "freq(", "hessian(", "properties("].lazy.compactMap({ t.fastRange(of: $0) }).first {
                    let s = t[r.upperBound...]   // energy('scf/cc-pvdz')
                    if let q = s.first, q == "'" || q == "\"" { task = s.dropFirst().prefix { $0 != q && $0 != "/" }.uppercased() }
                }
                correlated(t)
            }
        }
        modes += pending
        endDisplacements()
        guard !steps.isEmpty || !positions.isEmpty else { throw fail("no geometry (the run may have stopped before the SCF)") }

        // Several molecules in one file: the one with the most atoms, the last of these.
        let formula = steps.max { $0.elements.count < $1.elements.count }.map { big in steps.last { $0.elements.count == big.elements.count }!.elements }
        if let f = formula {
            let n = steps.count
            steps.removeAll { $0.elements != f }
            if steps.count < n { d.messages.append("The file holds calculations of several molecules: those of the largest one are shown") }
        }
        var label = ""
        for s in steps {
            let chosen = s.correlated.last { $0.label.uppercased() == task } ?? s.correlated.last
            label = chosen?.label ?? ""
            let atoms = zip(s.elements, s.positions).enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element.0, position: $0.element.1) }
            d.frames.append(ProgramOutputFrame(molecule: Molecule(atoms: atoms, charge: s.charge, multiplicity: s.multiplicity), energy: chosen?.energy ?? s.scf, info: s.info))
        }
        if d.frames.isEmpty {
            let atoms = zip(elements, positions).enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element.0, position: $0.element.1) }
            d.frames = [ProgramOutputFrame(molecule: Molecule(atoms: atoms, charge: charge, multiplicity: mult), energy: nil)]
        }
        let n = d.frames[d.frames.count - 1].molecule.atoms.count
        if optimised, d.optimizationConverged == true { d.frames[d.frames.count - 1].info.converged = true }
        if optimised, d.optimizationConverged == nil { d.optimizationConverged = false }
        if d.mulliken.count != n { d.mulliken = []; d.spins = [] }
        if d.lowdin.count != n { d.lowdin = [] }
        d.modes = modes.filter { $0.displacements.count == n }
        if th.zeroPointEnergy != nil || th.gibbsCorrection != nil {
            if let s = entropyPerK, let T = th.temperature { th.entropy = s * T }
            d.thermo = th
        }

        // The count belongs to the first job of the file; a later one can have another basis.
        if !d.alpha.isEmpty, let b = d.info.basisFunctions, b != d.alpha.count { d.info.basisFunctions = nil }
        var r = d.info
        let hf = functional == nil || functional == "SCF" || functional == "HF"
        r.method = label.isEmpty ? (hf ? (reference?.hasSuffix("KS") == true ? "DFT" : "HF") : functional) : label
        r.methodFamily = r.method.flatMap { m in m.hasPrefix("OMP") ? "MP2" : m.hasPrefix("DC-") || m.hasPrefix("ODC-") ? "Density cumulant" : m.hasPrefix("FCI") || m.hasPrefix("MCSCF") ? "Multireference" : ProgramOutputText.family(of: m) }
        r.reference = reference == "MCSCF" ? nil : reference
        r.dispersion = dispersion
        r.basisSet = basis
        r.jobTypes = (optimised ? ["Optimization"] : []) + (hessian ? ["Frequencies"] : [])
        if r.jobTypes.isEmpty { r.jobTypes = ["Single point"] }
        d.info = r
        out.result = d.makeResult(program: "Psi4", version: out.version)
        return out
    }
}
