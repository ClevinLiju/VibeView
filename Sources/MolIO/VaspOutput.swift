import Foundation
import MolCore
import MolSIMD

// VASP output: OUTCAR and vasprun.xml. Layouts taken from VASP 5.2-6.4 files (the pymatgen and NOMAD test sets).
//
// Read: elements (TITEL / VRHFIN / atominfo), the cell, positions, forces and energy of every ionic step, the
// optimiser's end, the vibrations of IBRION = 5-8, Born charges (IR intensities), Kohn-Sham levels of runs with one
// k-point, the magnetisation, and the setup (functional, cutoff, k-points, +U, dispersion).
//
// Energies are energy(sigma->0), VASP's extrapolation of the electronic smearing to zero width, in Hartree.
// The displaced structures of a finite-difference run are not a path: only the undisplaced one is kept.

public struct VaspOutput: Sendable {
    public var version: String?
    public var result = CalculationResult()

    static func fail(_ m: String) -> MolIOError { .parse(format: "VASP output", line: nil, message: m) }

    public static func read(url: URL) throws -> VaspOutput { try parse(try readText(url)) }

    /// Content test used by format detection.
    public static func looksLike(_ head: String) -> Bool { looksLikeXML(head) || looksLikeOutcar(head) }

    static func looksLikeXML(_ head: String) -> Bool {
        head.fastContains("<modeling>") && (head.fastContains(">vasp") || head.fastContains("<incar>") || head.fastContains("<kpoints>"))
    }

    static func looksLikeOutcar(_ head: String) -> Bool {
        let first = trimBlanks(head.prefix(400).drop { $0 == "\n" || $0 == "\r\n" || $0 == "\r" || $0 == " " })
        if first.hasPrefix("vasp.") { return true }
        return head.fastContains(" INCAR:") && head.fastContains(" POTCAR:")
    }

    /// The names VASP gives its outputs (OUTCAR, OUTCAR.relax1, job_OUTCAR, vasprun.xml).
    public static func matchesFileName(_ name: String) -> Bool {
        let u = name.uppercased()
        return u.hasPrefix("OUTCAR") || u.hasSuffix("OUTCAR") || (u.hasPrefix("VASPRUN") && u.contains(".XML"))
    }

    public static func parse(_ text: String) throws -> VaspOutput {
        let xml = looksLikeXML(String(text.prefix(4096))) || text.fastContains("<modeling>")
        return xml ? try parseXML(text) : try parseOutcar(text)
    }

    // MARK: what both files give

    private struct Step {
        var positions: [Vec3]
        var cell: UnitCell?
        var energy: Double?          // eV
        var forces: [Vec3] = []      // eV/Å
    }

    private struct Run {
        var version: String?
        var elements: [Int] = []
        var masses: [Double] = []
        var steps: [Step] = []
        var parameters: [String: String] = [:]
        var valence: Double?         // Σ ZVAL
        var kPoints: Int?
        var magnetisation: Double?
        var converged = false, finished = false
        var wall: Double?
        var levels: [[(energy: Double, occupation: Double)]] = [[], []]   // eV, by spin
        var frequencies: [Double] = []
        var vectors: [[Vec3]] = []
        var born: [[Vec3]] = []
        var spins: [Double] = []
        var messages: [String] = []

        func int(_ k: String) -> Int? { parameters[k].flatMap { Int($0) } }
        func double(_ k: String) -> Double? { parameters[k].flatMap { parseFortranDouble($0) }.flatMap { $0.isFinite ? $0 : nil } }
        func flag(_ k: String) -> Bool { parameters[k].map { $0.uppercased().replacingOccurrences(of: ".", with: "").hasPrefix("T") } ?? false }
        var ibrion: Int { int("IBRION") ?? -1 }
        var isVibration: Bool { (5...8).contains(ibrion) || !frequencies.isEmpty }
        var isMD: Bool { ibrion == 0 }

        mutating func set(_ key: String, _ value: Substring) {
            // The parameter list repeats INCAR's METAGGA cut to five letters ("R2SCA").
            if key == "METAGGA", let old = parameters[key], old.count > value.count, old.hasPrefix(value) { return }
            parameters[key] = String(value)
        }

        func functional() -> (name: String, hybrid: Bool) {
            var tag = (parameters["GGA"] ?? "--").uppercased()
            if tag == "--" || tag.isEmpty { tag = (parameters["LEXCH"] ?? "").uppercased() }
            let names = ["PE": "PBE", "8": "PBE", "PS": "PBEsol", "14": "PBEsol", "RP": "RPBE", "11": "RPBE", "RE": "revPBE", "9": "revPBE",
                         "91": "PW91", "7": "PW91", "AM": "AM05", "13": "AM05", "CA": "LDA", "2": "LDA", "PZ": "LDA",
                         "OR": "optPBE", "BO": "optB88", "MK": "optB86b", "B3": "B3LYP", "B5": "B3LYP"]
            var name = names[tag] ?? "DFT"
            let meta = (parameters["METAGGA"] ?? "F").uppercased()
            if !["F", "--", "", "NONE", ".FALSE.", "T"].contains(meta) {
                let known = ["R2SCA": "r2SCAN", "R2SCAN": "r2SCAN", "RSCAN": "rSCAN", "SCAN": "SCAN", "TPSS": "TPSS", "RTPSS": "revTPSS",
                             "MBJ": "mBJ", "M06L": "M06-L", "MS0": "MS0", "MS1": "MS1", "MS2": "MS2", "HLE17": "HLE17"]
                name = known[meta] ?? meta
            }
            let hybrid = flag("LHFCALC")
            if hybrid, name != "B3LYP" {
                let screen = abs(double("HFSCREEN") ?? 0), exact = double("AEXX") ?? 0.25
                if exact > 0.999 { name = "HF" }
                else if name == "PBE", abs(exact - 0.25) < 1e-6 {
                    name = screen < 1e-6 ? "PBE0" : abs(screen - 0.2) < 0.011 ? "HSE06" : abs(screen - 0.3) < 1e-6 ? "HSE03" : "HSE (ω = \(screen) Å⁻¹)"
                } else { name += " hybrid" }
            }
            return (name, hybrid)
        }

        func result() throws -> CalculationResult {
            guard !elements.isEmpty else { throw VaspOutput.fail("no element names (TITEL, VRHFIN or atominfo)") }
            var used = steps.filter { $0.positions.count == elements.count }
            guard !used.isEmpty else { throw VaspOutput.fail("no atom positions") }
            if isVibration { used = [used[0]] }

            let electrons = double("NELECT").flatMap { $0 >= 0 && $0 < 1e7 ? $0 : nil }
            var charge = 0
            if let z = valence, let n = electrons, abs(z - n) < 1e5 { charge = Int((z - n).rounded()) }
            let polarised = int("ISPIN") == 2
            var mult = 1
            if polarised, let m = magnetisation, abs(m) < 1e5 { mult = Int(abs(m).rounded()) + 1 }
            else if polarised, kPoints == 1, !levels[0].isEmpty, levels[0].count == levels[1].count {   // vasprun.xml: from the occupations
                let n = levels.map { $0.reduce(0) { $0 + $1.occupation } }
                if abs(n[0] - n[1]) < 1e5 { mult = Int(abs(n[0] - n[1]).rounded()) + 1 }
            }
            else if !polarised, let n = electrons, Int(n.rounded()) % 2 == 1 { mult = 2 }

            var d = ProgramOutputData()
            let isRelaxation = !isMD && !isVibration && ((int("NSW") ?? 0) > 0 && [1, 2, 3, 44].contains(ibrion) || used.count > 1)
            let info = isRelaxation && used.allSatisfy({ $0.forces.count == elements.count })
                ? ProgramOutputText.forceInfo(positions: used.map(\.positions), forces: used.map(\.forces), toAU: ProgramOutputText.auPerEVPerAngstrom) : []
            var previous: Double?
            for (k, s) in used.enumerated() {
                let atoms = zip(elements, s.positions).enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element.0, position: $0.element.1) }
                var f = ProgramOutputFrame(molecule: Molecule(atoms: atoms, charge: charge, multiplicity: mult, cell: s.cell),
                                           energy: s.energy.map { $0 / ProgramOutputText.evPerHartree })
                if info.count == used.count {
                    f.info = info[k]
                    if let e = f.energy, let p = previous { f.info.energyChange = e - p }
                    if k == used.count - 1, converged { f.info.converged = true }
                }
                previous = f.energy
                d.frames.append(f)
            }
            if isRelaxation { d.optimizationConverged = converged }

            if kPoints == 1 {
                func rows(_ s: Int) -> [(energy: Double, occupied: Bool)] {
                    let half = polarised ? 0.5 : 1.0   // vasprun.xml counts 0…1, OUTCAR 0…2 without spin
                    let top = levels[s].map(\.occupation).max() ?? 0
                    // GW runs hold tens of thousands of empty bands.
                    let shown = levels[s].prefix((levels[s].lastIndex { $0.occupation > 0.01 } ?? 0) + 500)
                    return shown.map { ($0.energy / ProgramOutputText.evPerHartree, $0.occupation > (top > 1.5 ? half : 0.5)) }
                }
                d.alpha = rows(0)
                if polarised { d.beta = rows(1) }
            }
            if polarised, spins.count == elements.count { d.spins = spins }
            if !frequencies.isEmpty {
                d.modes = ProgramOutputText.modes(massWeighted: vectors, frequencies: frequencies,
                                                  masses: masses.count == elements.count ? masses : elements.map { Elements.element($0).mass },
                                                  born: born)
            }
            d.normalTermination = finished
            d.messages = messages

            var i = CalculationInfo()
            let f = functional()
            i.method = f.name + (flag("LDAU") ? "+U" : "")
            i.methodFamily = f.name == "HF" ? "HF" : "DFT"
            if f.hybrid, f.name != "HF" { i.exactExchange = double("AEXX") }
            i.reference = polarised ? "UKS" : "RKS"
            i.basisSet = double("ENCUT").map { "PAW (\(String(format: "%g", $0)) eV)" } ?? "PAW"
            i.dispersion = ["1": "D2", "10": "D2", "11": "D3", "12": "D3BJ", "13": "D4", "2": "TS", "20": "TS", "21": "TS", "202": "MBD", "263": "MBD"][parameters["IVDW"] ?? ""]
                ?? (flag("LUSE_VDW") ? "vdW-DF" : nil)
            if let k = kPoints { i.integrationGrid = k == 1 ? "1 k-point" : "\(k) irreducible k-points" }
            i.jobTypes = [isMD ? "Molecular dynamics" : isVibration ? (ibrion >= 7 ? "Vibrations (linear response)" : "Vibrations (finite differences)")
                          : isRelaxation ? "Optimization" : "Single point"]
            i.charge = charge; i.multiplicity = mult
            i.electrons = electrons.map { Int($0.rounded()) }
            i.wallTimeSeconds = wall
            i.energyLabel = "energy(sigma->0), extrapolated to zero smearing"
            d.info = i
            return d.makeResult(program: "VASP", version: version)
        }
    }

    /// "5.4.4.18Apr17-6-g9f103f2a35" → "5.4.4".
    static func release(_ s: Substring) -> String {
        (tokens(s).first ?? "").split(separator: ".").prefix { $0.allSatisfy(\.isNumber) }.joined(separator: ".")
    }

    /// "PAW_PBE Fe_pv 06Sep2000" → 26, "PAW_PBE H.5 …" → 1.
    static func element(potcar s: Substring) -> Int? {
        for t in tokens(s) {
            let u = t.uppercased()
            if u.hasPrefix("PAW") || u == "US" || u == "NC" || u.hasPrefix("LDA") { continue }
            let letters = t.prefix { $0.isLetter }
            if let z = IOElements.atomicNumber(exact: String(letters)), z > 0 { return z }
            return nil
        }
        return nil
    }

    // MARK: OUTCAR

    private static let keys = ["IBRION", "NSW", "ISPIN", "NELECT", "GGA", "METAGGA", "LEXCH", "LHFCALC", "HFSCREEN", "AEXX", "ENCUT", "IVDW", "LUSE_VDW", "LDAU"]

    private static func parseOutcar(_ text: String) throws -> VaspOutput {
        let lines = splitLines(text)
        var run = Run()
        var titles: [Int?] = [], shells: [Int?] = [], headers: [Int?] = []
        var masses: [Double] = [], valences: [Double] = []
        var counts: [Int] = [], declared: Int?
        var cell: UnitCell?
        var initial: Step?, current: Step?
        var ionic = 0, spin = 0

        func close() {
            if let s = current, !s.positions.isEmpty { run.steps.append(s) }
            current = nil
        }
        /// n rows of numbers after a dashed line.
        func table(_ from: Int, columns: Int) -> ([[Double]], Int) {
            var j = from, rows: [[Double]] = []
            while j < lines.count {
                let v = ProgramOutputText.numbers(lines[j])
                guard v.count >= columns else { break }
                rows.append(v); j += 1
            }
            return (rows, j)
        }

        var i = 0, nextReport = 0
        while i < lines.count {
            if i >= nextReport { try ReadProgress.report(i, of: lines.count); nextReport = i + 4096 }
            let t = trimBlanks(lines[i])
            i += 1
            guard let c = t.utf8.first else { continue }
            // Most lines are band energies and charge tables: digits, minus signs.
            if c >= 48 && c <= 57 || c == 46 { continue }
            if c == 45 {   // "-----… Iteration   3(   1)  -----"
                if let r = t.fastRange(of: "Iteration") {
                    if let n = Int(t[r.upperBound...].prefix { $0 != "(" }.filter { $0 != " " }), n != ionic { close(); ionic = n }
                } else if t.fastContains("EDIFF was not reached"), run.messages.isEmpty {
                    run.messages.append("The electronic self-consistency was not reached in at least one step")
                }
                continue
            }
            switch c {
            case UInt8(ascii: "v"):
                if run.version == nil, t.fastHasPrefix("vasp.") { run.version = tokens(t).first.map { release($0.dropFirst(5)) } }
            case UInt8(ascii: "T"):
                if t.fastHasPrefix("TITEL"), let e = t.firstIndex(of: "=") { titles.append(element(potcar: t[t.index(after: e)...])) }
            case UInt8(ascii: "V"):
                if t.fastHasPrefix("VRHFIN"), let e = t.firstIndex(of: "=") {
                    shells.append(IOElements.atomicNumber(exact: String(t[t.index(after: e)...].drop { $0 == " " }.prefix { $0.isLetter })))
                } else if t.fastHasPrefix("VERY BAD NEWS"), run.messages.count < 5 { run.messages.append(String(t)) }
            case UInt8(ascii: "P"):
                if t.fastHasPrefix("POTCAR:") { headers.append(element(potcar: t.dropFirst(7))) }
                else if t.fastHasPrefix("POMASS ="), t.fastContains("ZVAL") {   // "POMASS =  55.847; ZVAL   =  14.000    mass and valenz"
                    let v = t.split(separator: "=").dropFirst().compactMap { Double(trimBlanks($0.prefix { "0123456789. ".contains($0) })) }
                    if v.count >= 2, v[0].isFinite, v[0] > 0, v[1].isFinite { masses.append(v[0]); valences.append(v[1]) }
                } else if t.fastHasPrefix("POSITION"), t.fastContains("TOTAL-FORCE") {
                    let (rows, j) = table(i + 1, columns: 6)
                    if !rows.isEmpty {
                        if current?.positions.isEmpty == false { close() }   // machine-learned steps have no "Iteration" line
                        var s = Step(positions: rows.map { Vec3($0[0], $0[1], $0[2]) }, cell: cell)
                        s.energy = current?.energy
                        if !run.isMD { s.forces = rows.map { Vec3($0[3], $0[4], $0[5]) } }
                        current = s
                    }
                    i = j
                }
            case UInt8(ascii: "i"):
                if t.fastHasPrefix("ions per type =") {
                    var n = tokens(t.dropFirst(15)).compactMap { Int($0) }
                    while i < lines.count, let d = declared, n.reduce(0, { $0 &+ $1 }) < d {   // many types: the list goes on
                        let more = tokens(lines[i]).map { Int($0) }
                        guard !more.isEmpty, more.allSatisfy({ $0 != nil }) else { break }
                        n += more.compactMap { $0 }; i += 1
                    }
                    counts = n
                }
            case UInt8(ascii: "n"):
                if t.fastHasPrefix("number of dos"), let r = t.fastRange(of: "NIONS =") { declared = tokens(t[r.upperBound...]).first.flatMap { Int($0) } }
                else if polarisedLine(t), let r = t.fastRange(of: "magnetization") { run.magnetisation = tokens(t[r.upperBound...]).first.flatMap { Double($0) }.flatMap { $0.isFinite ? $0 : nil } }
            case UInt8(ascii: "k"):
                if t.fastHasPrefix("k-points"), let r = t.fastRange(of: "NKPTS =") { run.kPoints = tokens(t[r.upperBound...]).first.flatMap { Int($0) } }
                else if run.kPoints == 1, t.fastHasPrefix("k-point"), i < lines.count, lines[i].fastContains("band energies") {
                    let (rows, j) = table(i + 1, columns: 3)
                    run.levels[spin] = rows.map { ($0[1], $0[2]) }
                    i = j
                }
            case UInt8(ascii: "s"):
                if t.fastHasPrefix("spin component"), let n = tokens(t).last.flatMap({ Int($0) }), n == 1 || n == 2 { spin = n - 1 }
            case UInt8(ascii: "d"):
                if t.fastHasPrefix("direct lattice vectors") {
                    let (rows, j) = table(i, columns: 3)
                    if rows.count >= 3, let a = ProgramOutputText.vec(rows[0]), let b = ProgramOutputText.vec(rows[1]), let c = ProgramOutputText.vec(rows[2]),
                       let u = ProgramOutputText.cell(a, b, c) { cell = u }
                    i = j
                }
            case UInt8(ascii: "p"):
                // The input structure: all there is when the run stopped before its first ionic step.
                if t.fastHasPrefix("position of ions in cartesian coordinates"), run.steps.isEmpty, current == nil {
                    let (rows, j) = table(i, columns: 3)
                    if !rows.isEmpty { initial = Step(positions: rows.map { Vec3($0[0], $0[1], $0[2]) }, cell: cell) }
                    i = j
                }
            case UInt8(ascii: "e"), UInt8(ascii: "M"):   // "ML energy  without entropy=": a machine-learned step
                // Two spaces after "energy": the line of the finished ionic step (one space: an electronic step).
                if t.fastHasPrefix("energy  without entropy") || t.fastHasPrefix("ML energy  without entropy"), let r = t.fastRange(of: "energy(sigma->0) =") {
                    if let e = tokens(t[r.upperBound...]).first.flatMap({ Double($0) }), e.isFinite {
                        if current == nil { current = Step(positions: [], cell: cell) }
                        current?.energy = e
                    }
                }
            case UInt8(ascii: "m"):
                if t.fastHasPrefix("magnetization (x)") {
                    var j = i, total: [Double] = []
                    while j < lines.count, j < i + 4, !lines[j].fastContains("----") { j += 1 }
                    j += 1
                    while j < lines.count {
                        let v = ProgramOutputText.numbers(lines[j])
                        guard v.count >= 3 else { break }
                        total.append(v[v.count - 1]); j += 1
                    }
                    if !total.isEmpty { run.spins = total; i = j }
                }
            case UInt8(ascii: "r"):
                if t.fastHasPrefix("reached required accuracy") { run.converged = true }
            case UInt8(ascii: "G"):
                if t.fastHasPrefix("General timing and accounting") { run.finished = true }
            case UInt8(ascii: "B"):
                if t.fastHasPrefix("BORN EFFECTIVE CHARGES"), t.fastContains("cummulative") {
                    var j = i + 1, z: [[Vec3]] = []
                    while j + 3 < lines.count, trimBlanks(lines[j]).fastHasPrefix("ion") {
                        let rows = (1...3).map { ProgramOutputText.numbers(lines[j + $0]) }
                        guard rows.allSatisfy({ $0.count >= 4 }) else { break }
                        z.append(rows.map { Vec3($0[1], $0[2], $0[3]) }); j += 4
                    }
                    if !z.isEmpty { run.born = z; i = j }
                }
            case UInt8(ascii: "E"):
                if t.fastHasPrefix("Elapsed time (sec):") { run.wall = ProgramOutputText.number(after: ":", in: t) }
                else if t.fastHasPrefix("Eigenvectors and eigenvalues of the dynamical matrix") {
                    let (f, v, p, j) = dynamicalMatrix(lines, from: i)
                    if !f.isEmpty {
                        run.frequencies = f; run.vectors = v
                        if initial == nil, let p { initial = Step(positions: p, cell: cell) }
                    }
                    i = j
                }
            default: break
            }
            if c >= 65, c <= 90, let e = t.fastRange(of: "="), let k = key(t[..<e.lowerBound]) {
                if let v = tokens(t[e.upperBound...]).first { run.set(k, v) }
            } else if c == UInt8(ascii: "L"), t.fastHasPrefix("LDA+U is selected") { run.set("LDAU", "T") }
        }
        close()
        if run.steps.isEmpty, var s = initial { s.energy = nil; run.steps = [s] }

        func species() -> [Int] {
            let n = counts.count
            for list in [titles, shells, Array(headers.suffix(n))] where list.count == n && !list.contains(where: { $0 == nil }) { return list.compactMap { $0 } }
            return []
        }
        let z = species()
        let atoms = run.steps.first?.positions.count ?? 0
        guard z.count == counts.count, !z.isEmpty, counts.allSatisfy({ $0 >= 0 && $0 <= atoms }), counts.reduce(0, +) == atoms else {
            throw fail(atoms == 0 ? "no atom positions" : "the element list does not match the \(atoms) atoms")
        }
        for (k, n) in counts.enumerated() {
            run.elements += [Int](repeating: z[k], count: n)
            if masses.count == counts.count { run.masses += [Double](repeating: masses[k], count: n) }
        }
        if valences.count == counts.count { run.valence = zip(valences, counts).reduce(0) { $0 + $1.0 * Double($1.1) } }
        return VaspOutput(version: run.version, result: try run.result())
    }

    @inline(__always) private static func polarisedLine(_ t: Substring) -> Bool { t.fastHasPrefix("number of electron ") }

    /// The parameter named left of "=", when it is one the reader wants.
    private static func key(_ s: Substring) -> String? {
        let k = trimBlanks(s)
        guard k.utf8.count <= 8, let c = k.utf8.first, c >= 65, c <= 90 else { return nil }
        return keys.first { k == $0 }
    }

    /// "  3 f  = 8.9 THz 56.0 2PiTHz 297.2 cm-1 36.8 meV" (f/i for imaginary), then x y z dx dy dz for every ion.
    private static func dynamicalMatrix(_ lines: [Substring], from: Int) -> ([Double], [[Vec3]], [Vec3]?, Int) {
        var f: [Double] = [], v: [[Vec3]] = [], positions: [Vec3]?
        var j = from, blank = 0
        while j < lines.count {
            let t = trimBlanks(lines[j])
            if t.isEmpty { blank += 1; j += 1; if blank > 6 { break }; continue }
            if t.fastHasPrefix("---") { j += 1; continue }
            let tk = tokens(t)
            guard tk.count >= 6, Int(tk[0]) != nil, tk[1] == "f" || tk[1].hasPrefix("f/i"),
                  let u = tk.firstIndex(of: "cm-1"), u > 2, let nu = Double(tk[u - 1]), nu.isFinite else { break }
            blank = 0
            j += 2
            var e: [Vec3] = [], p: [Vec3] = []
            while j < lines.count {
                let n = ProgramOutputText.numbers(lines[j])
                guard n.count >= 6 else { break }
                p.append(Vec3(n[0], n[1], n[2])); e.append(Vec3(n[3], n[4], n[5])); j += 1
            }
            if let first = v.first, first.count != e.count { break }   // cut off inside a mode
            if e.isEmpty { break }
            f.append(tk[1].hasPrefix("f/i") ? -nu : nu); v.append(e)
            if positions == nil { positions = p }
        }
        return (f, v, positions, j)
    }

    // MARK: vasprun.xml

    /// VASP writes one element per line, so the file is read line by line: a run that was cut off (no closing tags, which
    /// an XML parser refuses) still gives its finished steps.
    private static func parseXML(_ text: String) throws -> VaspOutput {
        let lines = splitLines(text)
        var run = Run()
        var types: [(count: Int, mass: Double, valence: Double)] = []
        var basis: [Vec3] = [], points: [Vec3] = [], forces: [Vec3] = []
        var array = "", list = ""
        var inCalculation = false, inElectronicStep = false, inLevels = false, spin = 0
        var electronic: (free: Double?, zero: Double?) = (nil, nil), ionic: (free: Double?, zero: Double?) = (nil, nil)
        var initial: Step?
        var kPointLists = 0, kPoints = 0
        var unitTHz2 = false
        var eigenvalues: [Double] = []

        func attribute(_ t: Substring, _ name: String) -> Substring? {
            guard let r = t.fastRange(of: name + "=\"") else { return nil }
            return t[r.upperBound...].prefix { $0 != "\"" }
        }
        func content(_ t: Substring) -> Substring {
            guard let a = t.fastRange(of: ">") else { return "" }
            let rest = t[a.upperBound...]
            return rest.fastRange(of: "</").map { rest[..<$0.lowerBound] } ?? rest
        }
        func cells(_ t: Substring) -> [Substring] {   // <rc><c>Fe</c><c>   1</c></rc>
            var out: [Substring] = [], rest = t
            while let a = rest.fastRange(of: "<c>") {
                rest = rest[a.upperBound...]
                guard let b = rest.fastRange(of: "</c>") else { break }
                out.append(trimBlanks(rest[..<b.lowerBound])); rest = rest[b.upperBound...]
            }
            return out
        }
        /// The structure just read: fractional positions in the basis.
        func structure() -> (positions: [Vec3], cell: UnitCell)? {
            guard basis.count == 3, !points.isEmpty, let u = ProgramOutputText.cell(basis[0], basis[1], basis[2]) else { return nil }
            return (points.map { u.cartesian($0) }, u)
        }
        func closeCalculation() {
            guard inCalculation else { return }
            inCalculation = false; inElectronicStep = false
            guard let s = structure() else { return }
            var step = Step(positions: s.positions, cell: s.cell, forces: run.isMD || forces.count != s.positions.count ? [] : forces)
            // e_0_energy of the ionic step is wrong in many versions (0, or without the dispersion energy): take the
            // extrapolation from the last electronic step and add it to the free energy, which is right.
            if let f = ionic.free {
                if let ef = electronic.free, let ez = electronic.zero { step.energy = f + (ez - ef) }
                else if let z = ionic.zero, z != 0 { step.energy = z } else { step.energy = f }
            }
            run.steps.append(step)
        }

        var i = 0, nextReport = 0
        while i < lines.count {
            if i >= nextReport { try ReadProgress.report(i, of: lines.count); nextReport = i + 4096 }
            let t = trimBlanks(lines[i])
            i += 1
            guard t.utf8.count > 2, t.utf8.first == UInt8(ascii: "<") else { continue }
            let c = t.utf8[t.utf8.index(after: t.utf8.startIndex)]
            switch c {
            case UInt8(ascii: "r"):
                if inLevels, run.kPoints == 1, t.fastHasPrefix("<r>") {
                    let v = ProgramOutputText.numbers(content(t))
                    if v.count >= 2 { run.levels[spin].append((v[0], v[1])) }
                } else if t.fastHasPrefix("<rc>") {
                    let v = cells(t)
                    if array == "atoms", let s = v.first {
                        // Some versions write "X" for xenon and "r" for zirconium.
                        let name = trimBlanks(s)
                        guard let z = IOElements.atomicNumber(exact: name == "X" ? "Xe" : name == "r" ? "Zr" : String(name.prefix { $0.isLetter })), z > 0 else { throw fail("unknown element '\(s)'") }
                        run.elements.append(z)
                    } else if array == "atomtypes", v.count >= 4, let n = Int(v[0]), let m = Double(v[2]), let z = Double(v[3]), n >= 0, m.isFinite, z.isFinite {
                        types.append((n, m, z))
                    }
                }
            case UInt8(ascii: "v"):
                if t.fastHasPrefix("<varray") {
                    list = attribute(t, "name").map(String.init) ?? ""
                    switch list {
                    case "basis": basis = []
                    case "positions": points = []
                    case "forces": forces = []
                    case "eigenvectors": run.vectors = []
                    case "kpointlist": kPointLists += 1
                    default: break
                    }
                } else if t.fastHasPrefix("<v>") {
                    switch list {
                    case "basis", "positions", "forces":
                        guard let p = ProgramOutputText.vec(ProgramOutputText.numbers(content(t))) else { break }
                        if list == "basis" { basis.append(p) } else if list == "positions" { points.append(p) } else { forces.append(p) }
                    case "kpointlist": if kPointLists == 1 { kPoints += 1 }
                    case "eigenvectors":
                        let v = ProgramOutputText.numbers(content(t))
                        run.vectors.append(stride(from: 0, to: v.count - v.count % 3, by: 3).map { Vec3(v[$0], v[$0 + 1], v[$0 + 2]) })
                    default:
                        if array == "born_charges", let p = ProgramOutputText.vec(ProgramOutputText.numbers(content(t))) {
                            if let last = run.born.last, last.count < 3 { run.born[run.born.count - 1].append(p) } else { run.born.append([p]) }
                        }
                    }
                } else if t.fastHasPrefix("<v name=\"eigenvalues\"") { eigenvalues = ProgramOutputText.numbers(content(t)) }
            case UInt8(ascii: "i"):
                guard t.fastHasPrefix("<i "), let name = attribute(t, "name") else { break }
                if inCalculation {
                    if name == "e_fr_energy" || name == "e_0_energy" {
                        guard let v = Double(trimBlanks(content(t))), v.isFinite else { break }
                        if inElectronicStep { if name == "e_fr_energy" { electronic.free = v } else { electronic.zero = v } }
                        else if name == "e_fr_energy" { ionic.free = v } else { ionic.zero = v }
                    } else if name == "unit" { unitTHz2 = content(t).fastContains("THz^2") }
                } else if name == "unit" { unitTHz2 = content(t).fastContains("THz^2") }
                else if name == "version", run.version == nil { run.version = release(content(t)) }
                else if let k = key(name) ?? (name == "ENMAX" ? "ENCUT" : nil), let v = tokens(content(t)).first { run.set(k, v) }
            case UInt8(ascii: "a"):
                if t.fastHasPrefix("<array") {
                    array = attribute(t, "name").map(String.init) ?? ""
                    if array == "born_charges" { run.born = [] }
                }
            case UInt8(ascii: "s"):
                if t.fastHasPrefix("<scstep") { inElectronicStep = true }
                else if inLevels, t.fastHasPrefix("<set"), let n = attribute(t, "comment"), n.hasPrefix("spin"), let k = n.last?.wholeNumberValue, k == 1 || k == 2 {
                    spin = k - 1; run.levels[spin] = []
                }
            case UInt8(ascii: "c"):
                if t.fastHasPrefix("<calculation") {
                    closeCalculation()
                    inCalculation = true
                    basis = []; points = []; forces = []; electronic = (nil, nil); ionic = (nil, nil)
                }
            case UInt8(ascii: "e"):
                if t.fastHasPrefix("<eigenvalues>") { inLevels = true; spin = 0; run.kPoints = kPoints }
            case UInt8(ascii: "/"):
                if t.fastHasPrefix("</varray") { list = "" }
                else if t.fastHasPrefix("</array") { array = "" }
                else if t.fastHasPrefix("</scstep") { inElectronicStep = false }
                else if t.fastHasPrefix("</eigenvalues") { inLevels = false }
                else if t.fastHasPrefix("</calculation") { closeCalculation() }
                else if t.fastHasPrefix("</structure") {
                    if initial == nil, !inCalculation, let s = structure() { initial = Step(positions: s.positions, cell: s.cell) }
                } else if t.fastHasPrefix("</modeling") { run.finished = true }
            default: break
            }
        }
        closeCalculation()
        if run.steps.isEmpty, let s = initial { run.steps = [s] }
        run.kPoints = kPoints > 0 ? kPoints : nil
        if types.allSatisfy({ $0.count <= run.elements.count }), types.reduce(0, { $0 + $1.count }) == run.elements.count {
            run.masses = types.flatMap { [Double](repeating: $0.mass, count: $0.count) }
            run.valence = types.reduce(0) { $0 + $1.valence * Double($1.count) }
        }
        // There is no "converged" mark: a relaxation that ended before NSW steps stopped because it had converged.
        if run.finished, let n = run.int("NSW"), run.steps.count > 0, run.steps.count < n { run.converged = true }
        // Eigenvalues of the (negative) mass-weighted Hessian: eV/(Å²·amu), or THz² since VASP 6.
        // ν = √(eV/(Å²·amu)) / 2π = 15.633302 THz; 1 THz = 33.3564095 cm⁻¹.
        if !eigenvalues.isEmpty, eigenvalues.count == run.vectors.count {
            let unit = (unitTHz2 ? 1 : 15.633302) * 33.3564095
            run.frequencies = eigenvalues.map { ($0 > 0 ? -1 : 1) * abs($0).squareRoot() * unit }
        } else { run.vectors = [] }
        return VaspOutput(version: run.version, result: try run.result())
    }
}
