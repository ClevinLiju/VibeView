import Foundation
import MolCore
import MolSIMD

// MOPAC output (.out) and archive (.arc). Layouts from MOPAC2012, MOPAC2016 and v22 files.
//
// MOPAC's result is the heat of formation (kcal/mol, 298 K); it is what the energy fields show, in Hartree, and
// `energyLabel` says so. The steps of an optimisation have no printed geometry, so the final structure is the only one.
// A FORCE run gives its modes in the orientation printed for the force calculation, which is then the structure shown.
// Not read: transition dipoles (their unit isn't stated, so there are no IR intensities) and the reduced masses,
// which follow a definition of MOPAC's own.

public struct MopacOutput: Sendable {
    public var version: String?
    /// kcal/mol, as printed.
    public var heatOfFormation: Double?
    public var totalEnergyEV: Double?
    public var result = CalculationResult()

    static let energyLabel = "heat of formation at 298 K, not a total energy"
    static func fail(_ m: String) -> MolIOError { .parse(format: "MOPAC output", line: nil, message: m) }

    public static func read(url: URL) throws -> MopacOutput { try parse(try readText(url)) }

    public static func looksLike(_ head: String) -> Bool {
        guard head.fastContains("MOPAC") else { return false }
        return head.fastContains("CALCULATION RESULTS") || head.fastContains("CALCULATION DONE:") || head.fastContains("SUMMARY OF ") && head.fastContains(" CALCULATION")
    }

    static let states = ["SINGLET", "DOUBLET", "TRIPLET", "QUARTET", "QUINTET", "SEXTET", "SEPTET", "OCTET", "NONET"]

    public static func parse(_ text: String) throws -> MopacOutput {
        let lines = splitLines(text)
        guard lines.prefix(200).contains(where: { $0.fastContains("MOPAC") }) else { throw fail("no MOPAC banner") }
        var out = MopacOutput()
        var d = ProgramOutputData()
        var elements: [Int] = [], positions: [Vec3] = [], cell: UnitCell?
        var charge = 0, mult: Int?, alphaCount: Int?, betaCount: Int?, doubly: Int?
        var method: String?, gradient: Double?, dielectric: Double?
        var modes: [NormalMode] = [], zpe: Double?, coulson: [Double] = []
        var forceFrame = false, optimised = false

        /// "  1   C   0.26948000  *   1.41009000  *   0.0 *" or "  1  C  0.2695  1.4101  0.0000"; Tv rows are lattice vectors.
        func table(_ from: Int) -> (z: [Int], p: [Vec3], tv: [Vec3], end: Int)? {
            var z: [Int] = [], p: [Vec3] = [], tv: [Vec3] = [], j = from
            while j < lines.count {
                let tk = tokens(lines[j]).filter { $0 != "*" && $0 != "+" }
                guard tk.count >= 5, Int(tk[0]) != nil, tk[1].first?.isLetter == true else {
                    if z.isEmpty, j < from + 5 { j += 1; continue }
                    break
                }
                guard let v = ProgramOutputText.vec(tk.suffix(3).compactMap { Double($0) }), v.x.isFinite, v.y.isFinite, v.z.isFinite else { return nil }
                if tk[1].lowercased() == "tv" { tv.append(v) }
                else if let n = IOElements.atomicNumber(exact: String(tk[1].prefix { $0.isLetter })), n > 0 { z.append(n); p.append(v) }
                j += 1
            }
            return z.isEmpty ? nil : (z, p, tv, j)
        }
        func take(_ t: (z: [Int], p: [Vec3], tv: [Vec3], end: Int)) {
            if t.tv.count == 3 { cell = ProgramOutputText.cell(t.tv[0], t.tv[1], t.tv[2]) }
            // The same structure again with four decimals: the precise one stays.
            if t.z == elements, !zip(t.p, positions).contains(where: { simd_length($0 - $1) > 2e-4 }) { return }
            elements = t.z; positions = t.p
        }
        func value(_ t: Substring) -> Double? { ProgramOutputText.number(after: "=", in: t).flatMap { $0.isFinite ? $0 : nil } }
        func levels(_ from: Int) -> [Double] {
            var v: [Double] = [], j = from
            while j < lines.count { let n = ProgramOutputText.numbers(lines[j]); if n.isEmpty { break }; v += n; j += 1 }
            return v
        }

        var i = 0, nextReport = 0
        while i < lines.count {
            if i >= nextReport { try ReadProgress.report(i, of: lines.count); nextReport = i + 4096 }
            let t = trimBlanks(lines[i])
            i += 1
            guard let c = t.utf8.first, c < 48 || c > 57 else { continue }
            switch c {
            case UInt8(ascii: "*"):
                if out.version == nil {
                    if let r = t.fastRange(of: "Version: ") ?? t.fastRange(of: "Version ") ?? t.fastRange(of: "MOPAC v") {
                        let v = t[r.upperBound...].prefix { $0.isNumber || $0 == "." || $0 == "M" }
                        if v.first?.isNumber == true { out.version = String(v) }
                    }
                }
                if t.fastHasPrefix("* JOB ENDED NORMALLY") { d.normalTermination = true }
                else if t.fastContains("CHARGE ON SYSTEM ="), let q = value(t), abs(q) < 1000 { charge = Int(q) }
                else if t.fastHasPrefix("*  EPS="), let e = value(t) { dielectric = e }
                else if mult == nil, let w = tokens(t).dropFirst().first, let k = states.firstIndex(of: String(w)) { mult = k + 1 }
            case UInt8(ascii: "C"):
                if t == "CARTESIAN COORDINATES" { if let g = table(i) { take(g); i = g.end } }
                else if t.fastHasPrefix("CURRENT BEST VALUE OF HEAT OF FORMATION"), out.heatOfFormation == nil { out.heatOfFormation = value(t) }
            case UInt8(ascii: "A"):
                if t.fastHasPrefix("ATOM   CHEMICAL"), t.hasSuffix("Z") { if let g = table(i) { take(g); i = g.end } }
                else if t.fastHasPrefix("ALPHA EIGENVALUES") { d.alpha = levels(i).map { ($0 / ProgramOutputText.evPerHartree, false) } }
            case UInt8(ascii: "B"):
                if t.fastHasPrefix("BETA EIGENVALUES") { d.beta = levels(i).map { ($0 / ProgramOutputText.evPerHartree, false) } }
            case UInt8(ascii: "E"):
                if t == "EIGENVALUES" { d.alpha = levels(i).map { ($0 / ProgramOutputText.evPerHartree, false) }; d.beta = [] }
                else if t.fastHasPrefix("EXCESS NUMBER OF OPTIMIZATION CYCLES") { optimised = true; d.optimizationConverged = false }
            case UInt8(ascii: "O"):
                if t.fastHasPrefix("ORIENTATION OF MOLECULE IN FORCE CALCULATION"), let g = table(i) { elements = g.z; positions = g.p; forceFrame = true; i = g.end }
            case UInt8(ascii: "F"), UInt8(ascii: "H"):
                if t.fastHasPrefix("FINAL HEAT OF FORMATION") || t.fastHasPrefix("HEAT OF FORMATION ") { out.heatOfFormation = value(t) ?? out.heatOfFormation }
                else if t.fastHasPrefix("FINAL GEOMETRY OBTAINED"), positions.isEmpty, let g = Self.archiveGeometry(lines[i...]) {
                    elements = g.elements; positions = g.positions; cell = g.cell
                } else if t.fastHasPrefix("HERBERTS TEST WAS SATISFIED") { optimised = true; d.optimizationConverged = true }
            case UInt8(ascii: "G"):
                if t.fastHasPrefix("GRADIENT NORM") { gradient = value(t) }
                else if t.fastHasPrefix("GEOMETRY OPTIMISED USING") || t.fastHasPrefix("GRADIENTS WERE INITIALLY ACCEPTABLY SMALL") { optimised = true; d.optimizationConverged = true }
            case UInt8(ascii: "P"):
                if t.fastHasPrefix("PETERS TEST WAS SATISFIED") { optimised = true; d.optimizationConverged = true }
                else if method == nil, t.fastContains(" CALCULATION") { method = tokens(t).first.map(String.init) }
            case UInt8(ascii: "T"):
                if t.fastHasPrefix("TOTAL ENERGY ") { out.totalEnergyEV = value(t) }
                else if t.fastHasPrefix("TOTAL JOB TIME:") || t.fastHasPrefix("TOTAL CPU TIME:") { d.info.wallTimeSeconds = ProgramOutputText.number(after: "TIME:", in: t).flatMap { $0.isFinite ? $0 : nil } }
            case UInt8(ascii: "W"):
                if t.fastHasPrefix("WALL-CLOCK TIME") { d.info.wallTimeSeconds = value(t) }
            case UInt8(ascii: "Z"):
                if t.fastHasPrefix("ZERO POINT ENERGY") { zpe = ProgramOutputText.number(after: "ENERGY", in: t).flatMap { $0.isFinite ? $0 : nil } }
            case UInt8(ascii: "S"):
                if t.fastHasPrefix("SUM  ") {
                    let v = ProgramOutputText.numbers(t.dropFirst(3))
                    if v.count == 4 { d.dipoleDebye = Vec3(v[0], v[1], v[2]) }
                } else if t.fastHasPrefix("SCF FIELD WAS NOT ACHIEVED") { d.messages.append("The electronic self-consistency was not reached") }
                else if t.fastHasPrefix("SUMMARY OF ") { method = tokens(t).dropFirst(2).first.map(String.init); d.normalTermination = true }
            case UInt8(ascii: "N"):
                if t.fastHasPrefix("NET ATOMIC CHARGES") {
                    var q: [Double] = [], j = i
                    while j < lines.count, j < i + 4 || !q.isEmpty {   // atom, element, charge, electrons …
                        let tk = tokens(lines[j])
                        if tk.count >= 4, Int(tk[0]) != nil, let v = Double(tk[2]), v.isFinite { q.append(v) } else if !q.isEmpty { break }
                        j += 1
                    }
                    coulson = q; i = max(i, j)
                } else if t.fastHasPrefix("NO. OF BETA"), let v = value(t), v >= 0, v < 1e6 { betaCount = Int(v) }
                else if t.fastHasPrefix("NO. OF ALPHA"), let v = value(t), v >= 0, v < 1e6 { alphaCount = Int(v) }
                else if t.fastHasPrefix("NO. OF FILLED LEVELS"), let v = value(t), v >= 0, v < 1e6 { doubly = Int(v) }
                else if t.fastHasPrefix("NORMAL COORDINATE ANALYSIS") { (modes, i) = normalCoordinates(lines, from: i, atoms: positions.count) }
            case UInt8(ascii: "="):
                if t.fastHasPrefix("== MOPAC DONE ==") { d.normalTermination = true }
            default: break
            }
            if t.fastContains("CALCULATION, NO. OF") {   // "RHF CALCULATION, NO. OF DOUBLY OCCUPIED LEVELS = 25", "UHF CALCULATION, NO. OF ALPHA ELECTRONS = 7"
                d.info.reference = tokens(t).first.map(String.init)
                if let v = value(t), v >= 0, v < 1e6 { if t.fastContains("ALPHA") { alphaCount = Int(v) } else if t.fastContains("DOUBLY") { doubly = Int(v) } }
            } else if c >= 65, method == nil, t.fastContains(" CALCULATION RESULTS") { method = tokens(t).first.map(String.init) }
        }
        guard !positions.isEmpty else { throw fail("no coordinates") }

        if let a = alphaCount, let b = betaCount, a >= b { mult = a - b + 1 }
        func occupy(_ l: inout [(energy: Double, occupied: Bool)], _ n: Int?) {
            guard let n else { l = []; return }   // no electron count, no HOMO
            for k in l.indices { l[k].occupied = k < n }
        }
        let open = !d.beta.isEmpty
        occupy(&d.alpha, open ? alphaCount : doubly); occupy(&d.beta, betaCount)
        let atoms = zip(elements, positions).enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element.0, position: $0.element.1) }
        let energy = out.heatOfFormation.map { $0 * ProgramOutputText.hartreePerKcal }
        var info = OptimizationStepInfo()
        if optimised {
            info.gradientNorm = gradient.map { $0 * ProgramOutputText.hartreePerKcal * bohrToAngstrom }   // kcal/mol/Å
            info.converged = d.optimizationConverged
        }
        d.frames = [ProgramOutputFrame(molecule: Molecule(atoms: atoms, charge: charge, multiplicity: mult ?? 1, cell: forceFrame ? nil : cell), energy: energy, info: info)]
        d.modes = modes.sorted { $0.frequency < $1.frequency }
        if let z = zpe {
            // H and G start from the total energy when it is printed: a heat of formation already holds thermal terms.
            var th = ThermochemistrySummary(zeroPointEnergy: z * ProgramOutputText.hartreePerKcal)
            th.electronicEnergy = out.totalEnergyEV.map { $0 / ProgramOutputText.evPerHartree } ?? energy
            d.thermo = th
        }
        if !modes.isEmpty, out.totalEnergyEV == nil {
            d.messages.append("The energy is a heat of formation at 298 K, which already contains thermal terms: H and G computed from it count them twice")
        }
        var r = d.info
        r.method = method
        r.methodFamily = "Semiempirical"
        r.reference = r.reference ?? (open ? "UHF" : nil)
        r.energyLabel = energy == nil ? nil : energyLabel
        if let e = dielectric { r.solvationModel = "COSMO"; r.dielectric = e }
        r.charge = charge; r.multiplicity = mult ?? 1
        r.jobTypes = (optimised ? ["Optimization"] : []) + (modes.isEmpty ? [] : ["Frequencies"])
        if r.jobTypes.isEmpty { r.jobTypes = ["Single point"] }
        d.info = r
        out.result = d.makeResult(program: "MOPAC", version: out.version)
        if coulson.count == atoms.count { out.result.extras?.charges["Coulson"] = coulson }
        return out
    }

    /// "NORMAL COORDINATE ANALYSIS": blocks of root numbers, symmetry labels, wavenumbers and 3N rows of displacements,
    /// up to the mass-weighted version of the same table. Imaginary modes have negative wavenumbers.
    static func normalCoordinates(_ lines: [Substring], from: Int, atoms n: Int) -> ([NormalMode], Int) {
        var modes: [NormalMode] = [], i = from
        while i < lines.count {
            var t = trimBlanks(lines[i])
            if t.fastHasPrefix("MASS-WEIGHTED COORDINATE") || t.fastHasPrefix("DESCRIPTION OF VIBRATIONS") { break }
            i += 1
            guard t.fastHasPrefix("Root No.") else { continue }
            let count = tokens(t.dropFirst(8)).count
            var labels: [String] = [], f: [Double] = []
            while i < lines.count, f.isEmpty {
                t = trimBlanks(lines[i])
                if t.fastHasPrefix("Root No.") || t.fastHasPrefix("MASS-WEIGHTED") { break }
                i += 1
                if t.isEmpty { continue }
                let v = ProgramOutputText.numbers(t)
                if v.count == count { f = v } else { labels = tokens(t).map(String.init) }   // "1 A1   1 B2   2 A1"
            }
            guard f.count == count, count > 0 else { continue }
            var u = [[Double]](repeating: [], count: count)
            while i < lines.count, u[0].count < 3 * n {
                t = trimBlanks(lines[i])
                if t.isEmpty { if u[0].isEmpty { i += 1; continue } else { break } }
                let v = ProgramOutputText.numbers(t)
                guard v.count == count + 1, v[0] == Double(u[0].count + 1) else { break }
                for k in 0..<count { u[k].append(v[k + 1]) }
                i += 1
            }
            guard n > 0, u[0].count == 3 * n else { continue }
            for k in 0..<count {
                modes.append(NormalMode(frequency: f[k], irIntensity: 0, symmetry: labels.count == 2 * count ? labels[2 * k + 1] : nil,
                                        displacements: (0..<n).map { Vec3(u[k][3 * $0], u[k][3 * $0 + 1], u[k][3 * $0 + 2]) }))
            }
        }
        return (modes, i)
    }

    /// The input-style geometry of an archive: "C  -4.51 +1  -0.66 +1  0.0 +1", or a Z-matrix with the numbers of the
    /// reference atoms after bond length, angle and dihedral.
    static func archiveGeometry(_ lines: ArraySlice<Substring>) -> (elements: [Int], positions: [Vec3], cell: UnitCell?)? {
        var rows: [(z: Int, v: Vec3, refs: [Int])] = [], tv: [Vec3] = []
        for (k, l) in lines.enumerated() {
            let tk = tokens(l)
            guard tk.count >= 4, tk[0].first?.isLetter == true, let v = ProgramOutputText.vec(tk.count >= 7 ? [tk[1], tk[3], tk[5]].compactMap { Double($0) } : tk[1...3].compactMap { Double($0) }),
                  v.x.isFinite, v.y.isFinite, v.z.isFinite else {
                if rows.isEmpty, k < 8 { continue }   // keywords, title, comment
                break
            }
            if tk[0].lowercased() == "tv" { tv.append(v); continue }
            guard let z = IOElements.atomicNumber(exact: String(tk[0].prefix { $0.isLetter })), z > 0 else { return nil }
            rows.append((z, v, tk.count >= 10 ? tk[7...9].compactMap { Int($0) } : []))
        }
        guard !rows.isEmpty else { return nil }
        let isZMatrix = rows.count > 1 && rows.dropFirst().allSatisfy { $0.refs.count == 3 && $0.refs[0] > 0 }
        guard isZMatrix else { return (rows.map(\.z), rows.map(\.v), tv.count == 3 ? ProgramOutputText.cell(tv[0], tv[1], tv[2]) : nil) }
        var p: [Vec3] = [.zero]
        for (k, r) in rows.enumerated().dropFirst() {
            let a = r.refs[0] - 1, b = r.refs[1] - 1, c = r.refs[2] - 1
            guard a < k else { return nil }
            let d = r.v.x, angle = r.v.y * .pi / 180, dihedral = r.v.z * .pi / 180
            if k == 1 { p.append(Vec3(d, 0, 0)); continue }
            guard b >= 0, b < k, b != a else { return nil }
            let ab = simd_normalize(p[a] - p[b])
            var plane: Vec3
            if k == 2 { plane = Vec3(0, 0, 1) } else {
                guard c >= 0, c < k, c != a, c != b else { return nil }
                plane = simd_cross(p[b] - p[c], ab)
            }
            guard simd_length(plane) > 1e-9 else { return nil }
            plane = simd_normalize(plane)
            let side = simd_cross(plane, ab), t = k == 2 ? 0 : dihedral
            p.append(p[a] - ab * (d * cos(angle)) + side * (d * sin(angle) * cos(t)) + plane * (d * sin(angle) * sin(t)))
        }
        guard p.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        return (rows.map(\.z), p, nil)
    }
}
