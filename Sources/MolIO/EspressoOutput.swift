import Foundation
import MolCore
import MolSIMD

// Quantum ESPRESSO pw.x output. Layouts taken from pw.x 5.0-7.3 files (scf, relax, vc-relax and md runs).
//
// Read: the cell and positions of every step (alat, bohr, Ångström or crystal units; the cell follows a vc-relax), the
// "!" total energies, forces, the optimiser's end, the Kohn-Sham levels of runs with one k-point, the magnetisation and
// the setup. Energies are in Ry in the file and in Hartree here. A geometry printed after the last energy (the next step
// of a run that was stopped) is left out, as is the rounded copy of the last one that the final scf of a vc-relax prints.

public struct EspressoOutput: Sendable {
    public var version: String?
    public var result = CalculationResult()

    static func fail(_ m: String) -> MolIOError { .parse(format: "Quantum ESPRESSO output", line: nil, message: m) }

    public static func read(url: URL) throws -> EspressoOutput { try parse(try readText(url)) }

    /// Content test used by format detection.
    public static func looksLike(_ head: String) -> Bool { head.fastContains("Program PWSCF") }

    /// "1h42m", "2m13.71s", "1d 2h" → seconds.
    static func seconds(_ s: Substring) -> Double? {
        var total = 0.0, number = "", any = false
        for c in s {
            if c.isNumber || c == "." { number.append(c); continue }
            guard let unit = ["d": 86400.0, "h": 3600, "m": 60, "s": 1][String(c).lowercased()] else { if c == " " { continue }; return nil }
            guard let v = Double(number) else { return nil }
            total += v * unit; number = ""; any = true
        }
        return any && total.isFinite ? total : nil
    }

    /// "SLA  PW   PBX  PBC" → PBE; a name such as "PBE" or "BEEF-VDW" stays.
    static func functional(_ raw: Substring) -> String? {
        var words = tokens(raw.prefix { $0 != "(" }).map { $0.uppercased() }
        if words.count == 1, words[0].hasPrefix("SLA-") { words = words[0].split(separator: "-").map(String.init) }
        guard !words.isEmpty else { return nil }
        let known = ["SLA PW PBX PBC": "PBE", "SLA PW PBE PBE": "PBE", "SLA PW PSX PSC": "PBEsol", "SLA PZ NOGX NOGC": "LDA", "SLA PZ": "LDA", "PZ": "LDA",
                     "SLA PW GGX GGC": "PW91", "SLA PW REVX PBC": "revPBE", "SLA PW HHNX PBC": "RPBE", "SLA PZ B88 P86": "BP86", "SLA LYP B88 BLYP": "BLYP",
                     "PBESOL": "PBEsol", "REVPBE": "revPBE", "BEEF-VDW": "BEEF-vdW", "VDW-DF": "vdW-DF", "VDW-DF2": "vdW-DF2", "HSE": "HSE06", "SCAN": "SCAN"]
        return known[words.joined(separator: " ")] ?? words.joined(separator: " ")
    }

    public static func parse(_ text: String) throws -> EspressoOutput {
        let lines = splitLines(text)
        guard lines.contains(where: { $0.fastContains("Program PWSCF") }) else { throw fail("not a pw.x output (no \"Program PWSCF\" line)") }
        var out = EspressoOutput()
        var d = ProgramOutputData()
        var alat = 0.0                          // Å
        var vectors: [Vec3] = []                // Å
        var cell: UnitCell?
        var positions: [Vec3] = [], elements: [Int] = []
        var species: [String: Int] = [:], valence: [String: Double] = [:], labels: [String] = []
        struct Step { var elements: [Int]; var positions: [Vec3]; var cell: UnitCell?; var energy: Double?; var forces: [Vec3] = []; var total: Double? }
        var steps: [Step] = []
        var finalScf = false, relaxing = false, dynamics = false
        var electrons: Double?, magnetisation: Double?, polarised = false, smeared = false
        var kPoints: Int?, cutoff: Double?, xc: String?, plusU = false, dispersion: String?
        var spin = 0, levels: [[Double]] = [[], []], occupations: [[Double]] = [[], []]

        func element(_ label: Substring) -> Int? {
            let letters = String(label.prefix { $0.isLetter })
            if let z = IOElements.atomicNumber(exact: letters), z > 0 { return z }
            if let z = species[String(label)] { return z }
            return IOElements.atomicNumber(label: String(label)).flatMap { $0 > 0 ? $0 : nil }
        }
        /// "… = (  0.1  0.2  0.3 )"
        func bracketed(_ t: Substring) -> Vec3? {
            guard let e = t.fastRange(of: "= (") else { return nil }
            return ProgramOutputText.vec(ProgramOutputText.numbers(t[e.upperBound...].prefix { $0 != ")" }))
        }
        /// The unit after a card name: "(alat=  8.68)", "{crystal}", "angstrom".
        func unit(_ t: Substring, _ card: String) -> (name: String, value: Double?) {
            let s = t.dropFirst(card.count).filter { !"(){}".contains($0) }.lowercased()
            let parts = s.split(separator: "=")
            return (parts.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "", parts.count > 1 ? Double(parts[1].trimmingCharacters(in: .whitespaces)) : nil)
        }
        /// Columns of numbers up to the first line that holds none (eigenvalues, occupations).
        func block(_ from: Int) -> ([Double], Int) {
            var v: [Double] = [], j = from
            while j < lines.count {
                let t = trimBlanks(lines[j])
                if t.isEmpty { if v.isEmpty { j += 1; if j > from + 3 { break }; continue } else { break } }
                let n = ProgramOutputText.numbers(t)
                if n.isEmpty { break }
                v += n; j += 1
            }
            return (v, j)
        }

        var i = 0, nextReport = 0
        while i < lines.count {
            if i >= nextReport { try ReadProgress.report(i, of: lines.count); nextReport = i + 4096 }
            let t = trimBlanks(lines[i])
            i += 1
            guard let c = t.utf8.first else { continue }
            if c >= 48 && c <= 57 { continue }   // k-points, G-vector tables
            switch c {
            case UInt8(ascii: "P"):
                if t.fastHasPrefix("Program PWSCF") {
                    if let v = tokens(t).dropFirst(2).first(where: { $0.hasPrefix("v.") }) { out.version = String(v.dropFirst(2)) }
                    // Several runs in one file: what belongs to the run starts over, its steps join those before.
                    finalScf = false; d.normalTermination = false; d.messages = []
                    levels = [[], []]; occupations = [[], []]
                } else if t.fastHasPrefix("PWSCF  "), let r = t.fastRange(of: "CPU") {
                    let w = t[r.upperBound...]
                    d.info.wallTimeSeconds = seconds(w.fastRange(of: "WALL").map { w[..<$0.lowerBound] } ?? w)
                }
            case UInt8(ascii: "!"):
                guard t.fastContains("total energy"), let e = ProgramOutputText.number(after: "=", in: t), e.isFinite else { break }
                guard !positions.isEmpty else { break }
                steps.append(Step(elements: elements, positions: positions, cell: cell, energy: e / 2))
            case UInt8(ascii: "c"):
                if t.fastHasPrefix("celldm(1)="), let a = ProgramOutputText.number(after: "celldm(1)=", in: t), a.isFinite, a > 0, !finalScf { alat = a * bohrToAngstrom }
                else if t.fastHasPrefix("crystal axes:"), !finalScf, i + 2 < lines.count {
                    let v = (0..<3).compactMap { bracketed(lines[i + $0]).map { $0 * alat } }
                    if v.count == 3 { vectors = v; cell = ProgramOutputText.cell(v[0], v[1], v[2]); i += 3 }
                } else if t.fastHasPrefix("convergence NOT achieved") { d.messages.append("The electronic self-consistency was not reached") }
            case UInt8(ascii: "l"):
                if t.fastHasPrefix("lattice parameter (alat)"), alat == 0, let a = ProgramOutputText.number(after: "=", in: t), a.isFinite, a > 0 { alat = a * bohrToAngstrom }
            case UInt8(ascii: "a"):
                if t.fastHasPrefix("atomic species ") {
                    while i < lines.count {   // "Ti   12.00    47.86700     Ti( 1.00)"
                        let tk = tokens(lines[i])
                        guard tk.count >= 4, let z = Double(tk[1]), Double(tk[2]) != nil else { break }
                        valence[String(tk[0])] = z
                        if let n = IOElements.atomicNumber(exact: String(tk[3].prefix { $0.isLetter })), n > 0 { species[String(tk[0])] = n }
                        i += 1
                    }
                }
            case UInt8(ascii: "s"):
                if t.fastHasPrefix("site n."), t.fastContains("alat units"), !finalScf {
                    var p: [Vec3] = [], z: [Int] = [], l: [String] = []
                    while i < lines.count, let q = bracketed(lines[i]) {
                        let tk = tokens(lines[i])
                        guard tk.count > 1 else { break }
                        guard let n = element(tk[1]) else { throw fail("unknown element '\(tk[1])'") }
                        p.append(q * alat); z.append(n); l.append(String(tk[1])); i += 1
                    }
                    if !p.isEmpty {
                        if z != elements { steps = [] }   // another structure in the same file: only the last one is shown
                        positions = p; elements = z; labels = l
                    }
                } else if t.fastHasPrefix("smearing contrib.") { smeared = smeared || abs(ProgramOutputText.number(after: "=", in: t) ?? 0) > 0 }
            case UInt8(ascii: "C"):
                if t.fastHasPrefix("CELL_PARAMETERS") {
                    let u = unit(t, "CELL_PARAMETERS")
                    var scale = 1.0
                    if u.name.hasPrefix("alat") { if let a = u.value, a.isFinite, a > 0 { alat = a * bohrToAngstrom }; scale = alat }
                    else if u.name.hasPrefix("bohr") { scale = bohrToAngstrom }
                    let rows = lines[i..<min(lines.count, i + 3)].compactMap { ProgramOutputText.vec(ProgramOutputText.numbers($0)) }
                    if rows.count == 3 { vectors = rows.map { $0 * scale }; cell = ProgramOutputText.cell(vectors[0], vectors[1], vectors[2]); i += 3 }
                }
            case UInt8(ascii: "A"):
                if t.fastHasPrefix("ATOMIC_POSITIONS") {
                    let u = unit(t, "ATOMIC_POSITIONS")
                    var p: [Vec3] = [], z: [Int] = [], l: [String] = []
                    while i < lines.count {
                        let tk = tokens(lines[i])
                        guard tk.count >= 4, tk[0].first?.isLetter == true, let q = ProgramOutputText.vec(ProgramOutputText.numbers(lines[i].drop { $0 == " " }.dropFirst(tk[0].count))),
                              let n = element(tk[0]) else { break }
                        if u.name.hasPrefix("crystal") {
                            guard vectors.count == 3 else { break }
                            p.append(vectors[0] * q.x + vectors[1] * q.y + vectors[2] * q.z)
                        } else { p.append(q * (u.name.hasPrefix("ang") ? 1 : u.name.hasPrefix("bohr") ? bohrToAngstrom : alat)) }
                        z.append(n); l.append(String(tk[0])); i += 1
                    }
                    if !p.isEmpty, elements.isEmpty || z == elements { positions = p; elements = z; labels = l }
                }
            case UInt8(ascii: "F"):
                if t.fastHasPrefix("Forces acting on atoms"), !steps.isEmpty {
                    var j = i, f: [Vec3] = []
                    while j < lines.count {
                        let l = trimBlanks(lines[j])
                        if l.isEmpty { if f.isEmpty { j += 1; if j > i + 3 { break }; continue } else { break } }
                        guard l.fastHasPrefix("atom "), let r = l.fastRange(of: "force ="), let v = ProgramOutputText.vec(ProgramOutputText.numbers(l[r.upperBound...])) else { break }
                        f.append(v); j += 1
                    }
                    if !f.isEmpty { steps[steps.count - 1].forces = f; i = j }
                } else if t.fastHasPrefix("Final scf calculation at the relaxed structure") { finalScf = true }
            case UInt8(ascii: "T"):
                if t.fastHasPrefix("Total force ="), !steps.isEmpty { steps[steps.count - 1].total = ProgramOutputText.number(after: "=", in: t) }
                else if !dynamics, t.fastHasPrefix("The maximum number of steps has been reached") { d.messages.append("The largest number of steps was reached before the relaxation converged") }
            case UInt8(ascii: "B"):
                if t.fastHasPrefix("BFGS Geometry Optimization") { relaxing = true }
            case UInt8(ascii: "b"):
                if t.fastHasPrefix("bfgs converged in") { relaxing = true; d.optimizationConverged = true }
            case UInt8(ascii: "D"):
                if t.fastHasPrefix("DFT-D3 Dispersion") { dispersion = "D3" }
            case UInt8(ascii: "E"):
                if t.fastHasPrefix("Exchange-correlation"), let r = t.fastRange(of: "=") { xc = functional(t[r.upperBound...]) ?? xc }
                else if t.fastHasPrefix("Entering Dynamics") { dynamics = true }
                else if t.fastHasPrefix("Error in routine"), d.messages.count < 5 {
                    d.messages.append(String(t) + (i < lines.count ? " " + trimBlanks(lines[i]) : ""))
                }
            case UInt8(ascii: "n"):
                if t.fastHasPrefix("number of electrons ") { electrons = ProgramOutputText.number(after: "=", in: t).flatMap { $0.isFinite && $0 >= 0 && $0 < 1e7 ? $0 : nil } }
                else if t.fastHasPrefix("number of k points=") { kPoints = ProgramOutputText.int(after: "=", in: t) }
            case UInt8(ascii: "k"):
                if t.fastHasPrefix("kinetic-energy cutoff ") { cutoff = ProgramOutputText.number(after: "=", in: t) }
                else if kPoints == 1 || kPoints == 2 && polarised, t.fastHasPrefix("k ="), t.fastContains("bands (ev)") {
                    let (v, j) = block(i)
                    levels[spin] = v; i = j
                }
            case UInt8(ascii: "o"):
                if t.fastHasPrefix("occupation numbers"), kPoints == 1 || kPoints == 2 && polarised {
                    let (v, j) = block(i)
                    occupations[spin] = v; i = j
                }
            case UInt8(ascii: "t"):
                if t.fastHasPrefix("total magnetization "), let m = ProgramOutputText.number(after: "=", in: t), abs(m) < 1e7 { magnetisation = m; polarised = true }
            case UInt8(ascii: "-"):
                if t.fastContains("SPIN UP") { spin = 0; polarised = true } else if t.fastContains("SPIN DOWN") { spin = 1; polarised = true }
                else if t.fastContains("Dispersion (Grimme-D2)") || t.fastContains("Dispersion Correction (Grimme-D2)") { dispersion = "D2" }
            case UInt8(ascii: "S"):
                if t.fastHasPrefix("Simplified LDA+U"), !plusU { plusU = true }
            case UInt8(ascii: "J"):
                if t.fastHasPrefix("JOB DONE") { d.normalTermination = true }
            default:
                if t.fastHasPrefix("Parameters for Dispersion") { dispersion = "D2" }
                else if t.fastHasPrefix("LDA+U calculation") || t.fastHasPrefix("Hubbard projectors") { plusU = true }
            }
            if c == UInt8(ascii: "A"), t.fastHasPrefix("A final scf calculation at the relaxed structure") { finalScf = true }
        }

        if steps.isEmpty, !positions.isEmpty { steps = [Step(elements: elements, positions: positions, cell: cell, energy: nil)] }
        guard !steps.isEmpty else { throw fail("no atom positions") }

        // Ry/bohr → Hartree/bohr. pw.x prints zero for the directions that if_pos holds fixed.
        let optimisation = relaxing || (!dynamics && steps.count > 1)
        let info = optimisation && steps.allSatisfy({ $0.forces.count == $0.positions.count })
            ? ProgramOutputText.forceInfo(positions: steps.map(\.positions), forces: steps.map(\.forces), toAU: 0.5) : []
        var charge = 0
        if let n = electrons, !labels.isEmpty, labels.allSatisfy({ valence[$0] != nil }) {
            let z = labels.reduce(0) { $0 + valence[$1]! }
            if abs(z - n) < 1e5 { charge = Int((z - n).rounded()) }
        }
        var mult = 1
        if polarised, let m = magnetisation, abs(m) < 1e5 { mult = Int(abs(m).rounded()) + 1 }
        else if !polarised, kPoints == 1, !smeared, let n = electrons, Int(n.rounded()) % 2 == 1 { mult = 2 }   // no meaning for a metal's cell
        var previous: Double?
        for (k, s) in steps.enumerated() {
            let atoms = zip(s.elements, s.positions).enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element.0, position: $0.element.1) }
            var f = ProgramOutputFrame(molecule: Molecule(atoms: atoms, charge: charge, multiplicity: mult, cell: s.cell), energy: s.energy)
            if optimisation {
                if info.count == steps.count { f.info = info[k] }
                f.info.gradientNorm = s.total.map { $0 / 2 }
                if let e = s.energy, let p = previous { f.info.energyChange = e - p }
                if k == steps.count - 1, d.optimizationConverged == true { f.info.converged = true }
            }
            previous = s.energy
            d.frames.append(f)
        }
        if relaxing, d.optimizationConverged == nil { d.optimizationConverged = false }

        // Levels of a Gamma-point run: occupations when printed, else filled from the bottom.
        if !levels[0].isEmpty {
            func rows(_ s: Int) -> [(energy: Double, occupied: Bool)] {
                let n = (electrons ?? 0) / 2, m = (magnetisation ?? 0) / 2
                let filled = Int((polarised ? (s == 0 ? n + m : n - m) : n + 0.25).rounded())   // an odd electron counts
                return levels[s].enumerated().map { k, e in
                    (e / ProgramOutputText.evPerHartree, occupations[s].count == levels[s].count ? occupations[s][k] > 0.5 : k < filled)
                }
            }
            d.alpha = rows(0)
            if !levels[1].isEmpty { d.beta = rows(1) }
        }

        var r = d.info
        r.method = (xc ?? "DFT") + (plusU ? "+U" : "")
        r.methodFamily = "DFT"
        r.reference = polarised ? "UKS" : "RKS"
        r.dispersion = dispersion
        r.basisSet = cutoff.map { "plane waves (\(String(format: "%g", $0)) Ry)" } ?? "plane waves"
        if let k = kPoints { r.integrationGrid = k == 1 ? "1 k-point" : "\(k) irreducible k-points" }
        r.jobTypes = [dynamics ? "Molecular dynamics" : relaxing ? (finalScf || Set(steps.compactMap { $0.cell.map { ($0.volume * 1e3).rounded() } }).count > 1 ? "Cell relaxation" : "Optimization") : "Single point"]
        r.charge = charge; r.multiplicity = mult
        r.electrons = electrons.map { Int($0.rounded()) }
        if smeared { r.energyLabel = "total energy with the smearing term −TS, as pw.x prints it" }
        d.info = r
        out.result = d.makeResult(program: "Quantum ESPRESSO", version: out.version)
        return out
    }
}
