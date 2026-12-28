import Foundation
import MolCore
import MolSIMD

// Turbomole: program outputs (dscf, ridft, grad, statpt/relax, ricc2, ccsdf12, aoforce, jobex's job.last) and the data
// groups of a job folder (coord, control, gradient, vibspectrum). Layouts from Turbomole 5.9-7.5 files. xtb, CREST and
// DFT-D4 use the same coord and gradient files.

public struct TurbomoleOutput: Sendable {
    public var version: String?
    public var result = CalculationResult()

    static func fail(_ m: String) -> MolIOError { .parse(format: "Turbomole output", line: nil, message: m) }

    public static func read(url: URL) throws -> TurbomoleOutput { try parse(try readText(url)) }

    /// " dscf (node1) : TURBOMOLE V7.3 ( 22135 ) 9 Jul 2018", " grad(wooki) : TURBOMOLE V5-9-0", "… : TURBOMOLE rev. V7.4.1"
    public static func looksLike(_ head: String) -> Bool { head.fastContains(": TURBOMOLE V") || head.fastContains(": TURBOMOLE rev.") }

    static func functional(_ line: Substring) -> String? {
        var s = trimBlanks(line)
        if let r = s.range(of: ":", options: .backwards), r.upperBound < s.endIndex { s = trimBlanks(s[r.upperBound...]) }
        for tail in [" hybrid functional", " meta-GGA functional", " functional"] where s.hasSuffix(tail) { s = s.dropLast(tail.count); break }
        guard !s.isEmpty, s.count < 40 else { return nil }
        return ["B-P86": "BP86", "B3-LYP": "B3LYP", "B-LYP": "BLYP", "S-VWN": "LDA", "BH-LYP": "BHLYP"][String(s)] ?? String(s)
    }

    public static func parse(_ text: String) throws -> TurbomoleOutput {
        let lines = splitLines(text)
        guard lines.contains(where: { $0.fastContains(": TURBOMOLE ") }) else { throw fail("no Turbomole banner") }
        var out = TurbomoleOutput()
        var d = ProgramOutputData()
        struct Step { var elements: [Int]; var positions: [Vec3]; var energy: Double?; var info = OptimizationStepInfo() }
        var steps: [Step] = []
        var elements: [Int] = [], positions: [Vec3] = []
        var charge = 0, method: String?, xc: String?, basis: [String] = [], unrestricted = false
        var levels: [[(energy: Double, occupation: Double, label: String)]] = [[], []], spin = 0
        var modes: [NormalMode] = [], zpe: Double?
        var optimised = false, atomTable = false

        func same(_ s: Step) -> Bool { s.elements == elements && !zip(s.positions, positions).contains { simd_length($0 - $1) > 1e-5 } }
        func add(_ e: Double) {
            guard e.isFinite, e != 0, !positions.isEmpty else { return }
            if let l = steps.last, same(l) { steps[steps.count - 1].energy = e } else { steps.append(Step(elements: elements, positions: positions, energy: e)) }
        }

        var i = 0, nextReport = 0
        while i < lines.count {
            if i >= nextReport { try ReadProgress.report(i, of: lines.count); nextReport = i + 4096 }
            let t = trimBlanks(lines[i])
            i += 1
            guard let c = t.utf8.first else { continue }
            switch c {
            case UInt8(ascii: "a"):
                if t.fastHasPrefix("atomic coordinates"), t.fastContains("charge") {   // x y z (bohr) element [shells] charge [pseudo] isotope
                    var z: [Int] = [], p: [Vec3] = [], j = i
                    while j < lines.count {
                        let tk = tokens(lines[j])
                        guard tk.count >= 5, tk[3].first?.isLetter == true, let v = ProgramOutputText.vec(tk[0...2].compactMap { parseFortranDouble($0) }), v.x.isFinite, v.y.isFinite, v.z.isFinite else {
                            if p.isEmpty, tk.isEmpty, j < i + 2 { j += 1; continue }
                            break
                        }
                        if let n = ProgramOutputText.element(label: tk[3]) { z.append(n); p.append(v * bohrToAngstrom) }   // "q" = point charge, "zz" = ghost
                        j += 1
                    }
                    if !p.isEmpty { elements = z; positions = p; i = j }
                } else if t.fastHasPrefix("alpha:") { spin = 0; unrestricted = true }
            case UInt8(ascii: "b"):
                if t.fastHasPrefix("beta:") { spin = 1; unrestricted = true }
            case UInt8(ascii: "|"):
                if t.fastHasPrefix("|  total energy "), let e = ProgramOutputText.number(after: "=", in: t) { add(e); method = xc ?? "HF" }
            case UInt8(ascii: "*"):
                // "*   Final CCSD(T) energy    :   -687.8055438016      *" (MP2, CCSD and CCSD(T) follow each other)
                if t.fastContains(" Final "), t.fastContains(" energy "), let e = ProgramOutputText.number(after: ":", in: t), let m = tokens(t).dropFirst(2).first { add(e); method = String(m) }
                else if t.fastContains("SCF-energy"), let e = ProgramOutputText.number(after: ":", in: t) { add(e); method = method ?? xc ?? "HF" }
                else if t.fastContains("zero point VIBRATIONAL energy") { zpe = ProgramOutputText.number(after: ":", in: t).flatMap { $0.isFinite ? $0 : nil } }
                else if t.fastHasPrefix("****"), t.fastContains(" : all done") { d.normalTermination = true }
            case UInt8(ascii: "o"):
                if t.fastHasPrefix("orbitals $") { levels = t.fastContains("$uhfmo_alpha") && !levels[1].isEmpty || t.fastContains("$uhfmo_beta") ? [[], []] : levels; if t.fastContains("$scfmo") { levels = [[], []]; spin = 0 } }
            case UInt8(ascii: "i"):
                if t.fastHasPrefix("irrep  "), i < lines.count, trimBlanks(lines[i]).fastHasPrefix("eigenvalues H") {
                    let names = tokens(t).dropFirst().map(String.init)
                    let e = ProgramOutputText.numbers(trimBlanks(lines[i]).dropFirst(13))
                    var occ: [Double] = [], j = i + 1
                    while j < min(lines.count, i + 3) {   // no "occupation" line, or a shorter one: empty orbitals
                        let l = trimBlanks(lines[j])
                        if l.fastHasPrefix("occupation") { occ = ProgramOutputText.numbers(l.dropFirst(10)) } else if !l.fastHasPrefix("eV") { break }
                        j += 1
                    }
                    if names.count == e.count { for k in e.indices { levels[spin].append((e[k], k < occ.count ? occ[k] : 0, names[k])) } }
                    i = j
                }
            case UInt8(ascii: "e"):
                if t.fastHasPrefix("electrostatic moments") {   // nuclear, electronic, total: the charge, then x, y, z (e·a0)
                    var v: [Character: Double] = [:], inDipole = false
                    for j in i..<min(lines.count, i + 24) {
                        let l = trimBlanks(lines[j]), tk = tokens(l)
                        if l.fastHasPrefix("dipole moment") { inDipole = true }
                        else if l.fastHasPrefix("quadrupole") { break }
                        else if !inDipole, tk.count == 3, let q = Double(tk[2]), abs(q) < 1000 { charge = Int(q.rounded()) }
                        else if inDipole, tk.count == 4, tk[0].count == 1, let q = Double(tk[3]), q.isFinite { v[tk[0].first!] = q }
                    }
                    if let x = v["x"], let y = v["y"], let z = v["z"] { d.dipoleDebye = Vec3(x, y, z) * ProgramOutputText.debyePerAU }
                }
            case UInt8(ascii: "d"):
                if t.fastHasPrefix("density functional"), i + 1 < lines.count, trimBlanks(lines[i]).hasPrefix("---") { xc = functional(lines[i + 1]) ?? xc }
            case UInt8(ascii: "t"):
                if t.fastHasPrefix("type   atoms  prim"), basis.isEmpty {   // "c   1   35   22   def2-SV(P)   [3s2p1d|7s4p1d]"
                    var j = i + 1
                    while j < lines.count {
                        let tk = tokens(lines[j])
                        guard tk.count >= 5, Int(tk[1]) != nil else { break }
                        if !basis.contains(String(tk[4])) { basis.append(String(tk[4])) }
                        j += 1
                    }
                } else if t.fastHasPrefix("total number of SCF-basis functions") { d.info.basisFunctions = ProgramOutputText.int(after: ":", in: t) }
            case UInt8(ascii: "T"):   // MP2 gradients of ricc2, which have no "Final MP2 energy" line
                if method == nil || method == (xc ?? "HF"), t.fastHasPrefix("Total Energy    :"), let e = ProgramOutputText.number(after: ":", in: t) { add(e); method = "MP2" }
            case UInt8(ascii: "C"):
                if t.fastHasPrefix("CONVERGENCE INFORMATION") {
                    var s = OptimizationStepInfo(), answers: [Bool] = []
                    for j in i..<min(lines.count, i + 14) {
                        let l = trimBlanks(lines[j])
                        if l.hasPrefix("***") { break }
                        guard let r = l.fastRange(of: " yes ") ?? l.fastRange(of: " no "), let v = tokens(l[r.upperBound...]).first.flatMap({ parseFortranDouble($0) }), v.isFinite else { continue }
                        answers.append(l[r].contains("yes"))
                        let name = l[..<r.lowerBound].lowercased()
                        if name.hasPrefix("energy change") { s.energyChange = v } else if name.hasPrefix("rms of displacement") { s.rmsStep = v }
                        else if name.hasPrefix("rms of gradient") { s.rmsForce = v } else if name.hasPrefix("max displacement") { s.maxStep = v } else if name.hasPrefix("max gradient") { s.maxForce = v }
                    }
                    guard !answers.isEmpty else { break }
                    optimised = true
                    s.converged = !answers.contains(false)
                    d.optimizationConverged = s.converged
                    if let l = steps.last, same(l) { steps[steps.count - 1].info = s }
                }
            case UInt8(ascii: "N"):
                if t.fastHasPrefix("NORMAL MODES and VIBRATIONAL FREQUENCIES") { (modes, i) = normalModes(lines, from: i, atoms: positions.count) }
            default:
                if c != UInt8(ascii: "-"), t.hasSuffix("ended abnormally"), d.messages.count < 5 { d.messages.append("A Turbomole program stopped with an error: \(tokens(t).first ?? "")"); d.normalTermination = false }
            }
            if out.version == nil, let r = t.fastRange(of: ": TURBOMOLE ") {
                let v = tokens(t[r.upperBound...]).first { $0.hasPrefix("V") && $0.dropFirst().first?.isNumber == true }
                out.version = v.map { String($0.dropFirst().replacingOccurrences(of: "-", with: ".").prefix { $0.isNumber || $0 == "." }) }
            }
            atomTable = atomTable || !positions.isEmpty
        }
        guard atomTable else { throw fail("no atomic coordinates") }
        if steps.isEmpty { steps = [Step(elements: elements, positions: positions, energy: nil)] }
        let formula = steps[steps.count - 1].elements
        steps.removeAll { $0.elements != formula }

        var mult = 1
        if !levels[1].isEmpty {
            // Only the levels around the frontier may be printed: the number of the highest filled orbital of each irrep counts those below.
            func filled(_ l: [(energy: Double, occupation: Double, label: String)]) -> Double {
                var top: [Substring: (number: Int, occupation: Double)] = [:]
                for o in l where o.occupation > 0.01 {
                    let digits = o.label.prefix { $0.isNumber }
                    guard let n = Int(digits), n < 1_000_000 else { continue }
                    let irrep = o.label.dropFirst(digits.count)
                    if n > top[irrep]?.number ?? 0 { top[irrep] = (n, o.occupation) }
                }
                return top.values.reduce(0) { $0 + Double($1.number) * $1.occupation }
            }
            let a = filled(levels[0]), b = filled(levels[1])
            if a >= b, a - b < 1000 { mult = Int((a - b).rounded()) + 1 }
        }
        for s in steps {
            let atoms = zip(s.elements, s.positions).enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element.0, position: $0.element.1) }
            d.frames.append(ProgramOutputFrame(molecule: Molecule(atoms: atoms, charge: charge, multiplicity: mult), energy: s.energy, info: s.info))
        }
        // Orbitals are printed irrep by irrep; without symmetry their label is the orbital's number.
        for s in 0...1 where !levels[s].isEmpty {
            let l = levels[s].sorted { $0.energy < $1.energy }, half = levels[1].isEmpty && l.contains { $0.occupation > 1.5 } ? 1.0 : 0.5
            let o = l.map { (energy: $0.energy, occupied: $0.occupation > half) }
            let numbers = l.allSatisfy { $0.label.hasSuffix("a") } ? l.compactMap { Int($0.label.dropLast()) } : []
            if s == 0 { d.alpha = o; d.alphaIndex = numbers } else { d.beta = o; d.betaIndex = numbers }
        }
        d.modes = modes
        if let z = zpe { d.thermo = ThermochemistrySummary(zeroPointEnergy: z) }
        var r = d.info
        r.method = method ?? xc
        r.methodFamily = r.method.flatMap { ProgramOutputText.family(of: $0) }
        r.reference = r.methodFamily == "DFT" ? (unrestricted ? "UKS" : "RKS") : unrestricted ? "UHF" : "RHF"
        r.basisSet = basis.count == 1 ? basis[0] : basis.isEmpty ? nil : basis.joined(separator: ", ")
        r.charge = charge; r.multiplicity = mult
        r.jobTypes = (optimised ? ["Optimization"] : []) + (modes.isEmpty ? [] : ["Frequencies"])
        if r.jobTypes.isEmpty { r.jobTypes = ["Single point"] }
        d.info = r
        out.result = d.makeResult(program: "Turbomole", version: out.version)
        return out
    }

    /// aoforce's tables: up to six modes side by side, the translations and rotations (0.00 cm⁻¹) among them. The
    /// displacements are Cartesian and normalised. An imaginary wavenumber is printed as "i123.45".
    static func normalModes(_ lines: [Substring], from: Int, atoms n: Int) -> ([NormalMode], Int) {
        var modes: [NormalMode] = [], block: [NormalMode] = [], i = from
        func finish() { modes += block.filter { abs($0.frequency) > 0.005 && $0.displacements.count == n }; block = [] }
        while i < lines.count {
            let t = trimBlanks(lines[i])
            if t.fastContains("zero point VIBRATIONAL") || t.fastContains(" : all done") { break }
            i += 1
            if t.fastHasPrefix("frequency  ") {
                finish()
                block = tokens(t).dropFirst().compactMap { s in
                    let imaginary = s.hasPrefix("i") || s.hasSuffix("i")
                    return Double(s.filter { $0 != "i" }).flatMap { $0.isFinite ? NormalMode(frequency: imaginary ? -abs($0) : $0, irIntensity: 0, displacements: []) : nil }
                }
            } else if t.fastHasPrefix("symmetry  ") {
                let s = tokens(t).dropFirst()
                if s.count == block.count { for (k, v) in s.enumerated() { block[k].symmetry = String(v) } }
            } else if t.fastHasPrefix("intensity (km/mol)") {
                for (k, v) in ProgramOutputText.numbers(t.dropFirst(18)).enumerated() where k < block.count { block[k].irIntensity = v }
            } else if t.fastHasPrefix("reduced mass") {
                if let r = t.firstIndex(of: ")") { for (k, v) in ProgramOutputText.numbers(t[t.index(after: r)...]).enumerated() where k < block.count { block[k].reducedMass = v } }
            } else if !block.isEmpty, i + 1 < lines.count {   // "  1   c   x  0.04 …", then the rows of y and z
                let tk = tokens(t)
                guard tk.count == block.count + 3, tk[2] == "x", Int(tk[0]) != nil else { continue }
                let x = ProgramOutputText.numbers(t[tk[2].endIndex...])
                let y = ProgramOutputText.numbers(trimBlanks(lines[i]).dropFirst()), z = ProgramOutputText.numbers(trimBlanks(lines[i + 1]).dropFirst())
                guard x.count == block.count, y.count == x.count, z.count == x.count else { continue }
                for k in block.indices { block[k].displacements.append(Vec3(x[k], y[k], z[k])) }
                i += 2
            }
        }
        finish()
        return (modes.sorted { $0.frequency < $1.frequency }, i)
    }
}

/// The "$" data groups of a Turbomole folder.
public enum TurbomoleData {
    static func fail(_ m: String) -> MolIOError { .parse(format: "Turbomole coord", line: nil, message: m) }

    /// `coord`, `gradient`, or a `control` that holds or names the coordinates. GAMESS inputs start with " $CONTRL".
    public static func looksLike(_ head: String) -> Bool {
        guard let first = splitLines(head).first(where: { let t = trimBlanks($0); return !t.isEmpty && !t.hasPrefix("#") }) else { return false }
        let t = trimBlanks(first)
        guard t.hasPrefix("$") else { return false }
        if ["$coord", "$grad ", "$periodic", "$lattice", "$cell"].contains(where: { t.hasPrefix($0) }) { return head.fastContains("$coord") || head.fastContains("$grad") }
        return (t.hasPrefix("$title") || t.hasPrefix("$operating system") || t.hasPrefix("$symmetry")) && head.fastContains("$coord")
    }

    /// Lines after "$name", up to the next "$"; the words of the group's own line with them.
    static func group(_ name: String, in lines: [Substring]) -> (options: [Substring], body: ArraySlice<Substring>)? {
        guard let k = lines.firstIndex(where: { let t = trimBlanks($0); return t.hasPrefix("$" + name) && (t.count == name.count + 1 || t.dropFirst(name.count + 1).first == " ") }) else { return nil }
        let end = lines[(k + 1)...].firstIndex { $0.hasPrefix("$") } ?? lines.count
        return (tokens(trimBlanks(lines[k]).dropFirst(name.count + 1)), lines[(k + 1)..<end])
    }

    /// `control` keeps its groups in other files ("$coord  file=coord"): the text with those read here put in their place.
    /// Only files next to it are followed.
    static func inlined(_ text: String, directory: URL) -> String {
        guard text.fastContains("file=") else { return text }
        var out: [Substring] = []
        for l in splitLines(text) {
            out.append(l)
            guard l.hasPrefix("$"), let r = l.fastRange(of: "file="), let name = ["coord", "grad", "vibrational spectrum", "vibrational normal modes"].first(where: { trimBlanks(l[..<r.lowerBound]) == "$" + $0 }),
                  let file = tokens(l[r.upperBound...]).first, !file.contains(where: { "/\\:".contains($0) }), let t = try? readText(directory.appendingPathComponent(String(file))),
                  let g = group(name, in: splitLines(t)) else { continue }
            out[out.count - 1] = Substring("$" + name + " " + g.options.joined(separator: " "))
            out += g.body
        }
        return out.joined(separator: "\n")
    }

    static func atom(_ l: Substring) -> (z: Int, v: Vec3)? {   // "-2.69  0.44  0.0  c [f]"
        let tk = tokens(l)
        guard tk.count >= 4, let v = ProgramOutputText.vec(tk[0...2].compactMap { parseFortranDouble($0) }), v.x.isFinite, v.y.isFinite, v.z.isFinite,
              let z = ProgramOutputText.element(label: tk[3]) else { return nil }
        return (z, v)
    }

    static func molecule(_ lines: [Substring]) throws -> Molecule {
        guard let g = group("coord", in: lines) else { throw fail("no $coord group") }
        var cell: UnitCell?
        if let p = group("periodic", in: lines), p.options.first == "3" {
            if let l = group("lattice", in: lines) {
                let v = l.body.prefix(3).compactMap { ProgramOutputText.vec(ProgramOutputText.numbers($0)) }, scale = l.options.contains { $0.hasPrefix("angs") } ? 1 : bohrToAngstrom
                if v.count == 3 { cell = ProgramOutputText.cell(v[0] * scale, v[1] * scale, v[2] * scale) }
            } else if let c = group("cell", in: lines), let n = c.body.first.map({ ProgramOutputText.numbers($0) }), n.count >= 6, n[3...5].allSatisfy({ $0 > 1 && $0 < 179 }) {
                let scale = c.options.contains { $0.hasPrefix("angs") } ? 1 : bohrToAngstrom
                let u = UnitCell(a: n[0] * scale, b: n[1] * scale, c: n[2] * scale, alpha: n[3], beta: n[4], gamma: n[5])
                cell = ProgramOutputText.cell(u.a, u.b, u.c)
            }
        }
        let fractional = g.options.contains { $0.hasPrefix("frac") }, scale = g.options.contains { $0.hasPrefix("angs") } ? 1 : bohrToAngstrom
        if fractional, cell == nil { throw fail("fractional coordinates without a cell") }
        var atoms: [Atom] = []
        for l in g.body where !trimBlanks(l).isEmpty && !trimBlanks(l).hasPrefix("#") {
            guard let a = atom(l) else {
                if tokens(l).count >= 4, ProgramOutputText.numbers(l).count >= 3 { throw fail("unknown element in '\(trimBlanks(l))'") }
                break
            }
            atoms.append(Atom(id: atoms.count, atomicNumber: a.z, position: fractional ? cell!.cartesian(a.v) : a.v * scale))
        }
        guard !atoms.isEmpty else { throw fail("the $coord group is empty") }
        return Molecule(atoms: atoms, cell: cell)
    }

    /// "$grad": per cycle the energy, |dE/dxyz|, the coordinates (bohr) and the gradient (Hartree/bohr).
    static func cycles(_ body: ArraySlice<Substring>) -> [(molecule: Molecule, energy: Double, info: OptimizationStepInfo, gradient: [Vec3])] {
        var out: [(Molecule, Double, OptimizationStepInfo, [Vec3])] = []
        var i = body.startIndex
        while i < body.endIndex {
            let t = body[i]; i += 1
            guard let r = t.fastRange(of: "energy ="), let e = tokens(t[r.upperBound...]).first.flatMap({ parseFortranDouble($0) }), e.isFinite else { continue }
            var info = OptimizationStepInfo()
            info.gradientNorm = ProgramOutputText.number(after: "|dE/dxyz| =", in: t).flatMap { $0.isFinite ? $0 : nil }
            var atoms: [Atom] = [], g: [Vec3] = []
            while i < body.endIndex, let a = atom(body[i]) { atoms.append(Atom(id: atoms.count, atomicNumber: a.z, position: a.v * bohrToAngstrom)); i += 1 }
            while i < body.endIndex, g.count < atoms.count, let v = ProgramOutputText.vec(ProgramOutputText.numbers(body[i])) { g.append(v); i += 1 }
            guard !atoms.isEmpty else { continue }
            if g.count == atoms.count {
                let q = g.map { simd_dot($0, $0) }
                info.maxForce = q.max()!.squareRoot(); info.rmsForce = (q.reduce(0, +) / Double(3 * q.count)).squareRoot()
            }
            if let p = out.last { info.energyChange = e - p.1 }
            out.append((Molecule(atoms: atoms), e, info, g.count == atoms.count ? g : []))
        }
        return out
    }

    /// "$vibrational spectrum" (wavenumbers, IR) with "$vibrational normal modes" (3N × 3N, Cartesian displacements in columns).
    static func modes(_ lines: [Substring], atoms n: Int) -> [NormalMode] {
        guard n > 0, let s = group("vibrational spectrum", in: lines), let m = group("vibrational normal modes", in: lines) else { return [] }
        var matrix = [[Double]](repeating: [], count: 3 * n)
        for l in m.body {   // "12  1  v v v v v": row, running number, values
            let v = ProgramOutputText.numbers(l)
            guard v.count > 2, let k = Int(exactly: v[0]), k >= 1, k <= 3 * n else { continue }
            matrix[k - 1] += v[2...]
        }
        guard matrix.allSatisfy({ $0.count == 3 * n }) else { return [] }
        var out: [NormalMode] = []
        for l in s.body {
            let tk = tokens(l)
            guard tk.count >= 4, let k = Int(tk[0]), k >= 1, k <= 3 * n else { continue }
            let labelled = Double(tk[1]) == nil
            guard let f = Double(tk[labelled ? 2 : 1]), f.isFinite, abs(f) > 0.005 else { continue }
            let ir = Double(tk[labelled ? 3 : 2]) ?? 0
            out.append(NormalMode(frequency: f, irIntensity: ir.isFinite ? ir : 0, symmetry: labelled ? String(tk[1]) : nil,
                                  displacements: (0..<n).map { Vec3(matrix[3 * $0][k - 1], matrix[3 * $0 + 1][k - 1], matrix[3 * $0 + 2][k - 1]) }))
        }
        return out.sorted { $0.frequency < $1.frequency }
    }

    /// The structure, and the results the text holds.
    public static func parse(_ text: String) throws -> (frames: [Molecule], result: CalculationResult?) {
        let lines = splitLines(text)
        let cycles = group("grad", in: lines).map { Self.cycles($0.body) } ?? []
        let structure: Molecule
        if let last = cycles.last?.molecule, group("coord", in: lines) == nil { structure = last } else { structure = try molecule(lines) }
        let modes = Self.modes(lines, atoms: structure.atoms.count)
        let z = structure.atoms.map(\.atomicNumber)
        var fits = cycles.filter { $0.molecule.atoms.map(\.atomicNumber) == z }
        // `coord` can be one step further than the last gradient. The modes belong to `coord`.
        let ahead = fits.last.map { !ProgramOutputData.sameGeometry($0.molecule, Molecule(atoms: structure.atoms), tolerance: 1e-4) } ?? false
        if ahead, !modes.isEmpty { fits = [] }
        if fits.isEmpty, modes.isEmpty { return ([structure], nil) }
        var d = ProgramOutputData()
        for c in fits {
            var m = c.molecule; m.cell = structure.cell
            d.frames.append(ProgramOutputFrame(molecule: m, energy: c.energy, info: c.info))
        }
        if d.frames.isEmpty { d.frames = [ProgramOutputFrame(molecule: structure, energy: nil)] }
        d.modes = modes
        d.normalTermination = true
        d.info.jobTypes = (fits.count > 1 ? ["Optimization"] : []) + (modes.isEmpty ? [] : ["Frequencies"])
        var r = d.makeResult(program: "Turbomole", version: nil)
        // xtb writes the same files: the program isn't stated in them.
        if !text.contains("$operating system"), !text.contains("$scf") { r.extras?.program = nil }
        if ahead, !fits.isEmpty { r.extras?.messages.append("The coordinates in coord are one step further than the last energy: open that file to see them") }
        if let g = fits.last?.gradient, !g.isEmpty { r.extras?.gradients = [g] }
        return (r.steps, r)
    }
}
