import Foundation
import MolCore

/// AIM wavefunction files: AIMPAC `.wfn` and AIMAll `.wfx` (written by Gaussian `output=wfn` / `output=wfx`,
/// ORCA `orca_2aim`, Multiwfn, Molpro, ...).
///
/// Both list every MO as coefficients of *unnormalized* Cartesian primitives x^i y^j z^k exp(−α r²) on the
/// nuclei. `wavefunction` turns them into a `BasisSet` of uncontracted Cartesian shells (one shell per centre,
/// angular momentum and exponent) with the coefficients rescaled to the `BasisSet` convention (normalized
/// primitives, each Cartesian component normalized on its own), so the usual orbital evaluator draws them.
///
/// Spin: `.wfx` states it per MO. `.wfn` does not; unrestricted files (all occupations ≤ 1) list the alpha MOs
/// first and the beta MOs after a jump in MO numbering or a drop in orbital energy, which is how they are split.
/// The files usually hold only occupied (or natural) orbitals, so there is no LUMO.
public struct AIMWavefunctionFile: Sendable {
    public struct Nucleus: Sendable, Equatable {
        public var name: String
        public var atomicNumber: Int
        /// Bohr.
        public var position: Vec3
        public var charge: Double
    }
    public struct Primitive: Sendable, Equatable {
        /// 0-based nucleus index.
        public var center: Int
        /// AIMPAC type 1…56 (s, x, y, z, xx, yy, zz, xy, xz, yz, xxx, …).
        public var type: Int
        public var exponent: Double
    }
    public struct MO: Sendable, Equatable {
        public var number: Int
        public var occupation: Double
        public var energy: Double
        /// nil: not stated (.wfn).
        public var isBeta: Bool?
        /// Coefficients of the unnormalized primitives (one per primitive).
        public var coefficients: [Double]
    }

    public enum Kind: String, Sendable { case wfn, wfx }

    public var kind: Kind
    public var title: String = ""
    public var nuclei: [Nucleus] = []
    public var primitives: [Primitive] = []
    public var mos: [MO] = []
    public var totalEnergy: Double?
    public var virialRatio: Double?
    public var netCharge: Int?
    public var multiplicity: Int?
    /// wfx: an <Additional Electron Density Function (EDF)> (core density replacing ECP electrons) was skipped.
    public var hasEDF = false

    // MARK: Primitive types

    /// Cartesian powers of AIMPAC primitive type `t` (1-based), nil when unknown.
    public static func powers(ofType t: Int) -> (Int, Int, Int)? {
        typeTable.indices.contains(t - 1) ? typeTable[t - 1] : nil
    }

    /// s; p x y z; d xx yy zz xy xz yz; f xxx yyy zzz xxy xxz yyz xyy xzz yzz xyz;
    /// g and h: ZZZZ, YZZZ, YYZZ, …, XXXX (x power ascending, then y ascending; same as `BasisSet.cartesianOrder`).
    static let typeTable: [(Int, Int, Int)] = {
        var t: [(Int, Int, Int)] = [(0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 0, 1),
                                    (2, 0, 0), (0, 2, 0), (0, 0, 2), (1, 1, 0), (1, 0, 1), (0, 1, 1),
                                    (3, 0, 0), (0, 3, 0), (0, 0, 3), (2, 1, 0), (2, 0, 1), (0, 2, 1),
                                    (1, 2, 0), (1, 0, 2), (0, 1, 2), (1, 1, 1)]
        for l in 4...5 { for i in 0...l { for j in 0...(l - i) { t.append((i, j, l - i - j)) } } }
        return t
    }()

    // MARK: Reading

    public static func read(url: URL) throws -> AIMWavefunctionFile { try parse(try readText(url)) }

    /// `.wfx` when the text has wfx tags, `.wfn` otherwise.
    public static func parse(_ text: String) throws -> AIMWavefunctionFile {
        if text.range(of: "<Number of Nuclei>", options: .caseInsensitive) != nil { return try parseWFX(text) }
        return try parseWFN(text)
    }

    static func err(_ kind: Kind, _ msg: String, line: Int? = nil) -> MolIOError {
        MolIOError.parse(format: kind.rawValue, line: line, message: msg)
    }

    /// Integers of a fixed-width "LABEL  i i i" line (I3 fields after the label; values above 99 may touch).
    static func fixedInts(_ s: Substring, labelWidth: Int) -> [Int] {
        let body = s.dropFirst(min(labelWidth, s.count))
        let t = tokens(body)
        if t.allSatisfy({ $0.count <= 3 }), t.allSatisfy({ Int($0) != nil }) { return t.compactMap { Int($0) } }
        // touching fields: read 3 characters at a time
        var out: [Int] = []
        var chars = Array(body)
        while chars.last == " " { chars.removeLast() }
        var k = 0
        while k < chars.count {
            let f = String(chars[k..<min(k + 3, chars.count)]).trimmingCharacters(in: .whitespaces)
            if let v = Int(f) { out.append(v) }
            k += 3
        }
        return out
    }

    public static func parseWFN(_ text: String) throws -> AIMWavefunctionFile {
        var f = AIMWavefunctionFile(kind: .wfn)
        let lines = splitLines(text)
        guard lines.count > 3 else { throw err(.wfn, "file too short") }
        f.title = lines[0].trimmingCharacters(in: .whitespaces)
        // "GAUSSIAN   5 MOL ORBITALS   21 PRIMITIVES   3 NUCLEI"
        var hdr = 1
        while hdr < min(lines.count, 6), !lines[hdr].uppercased().contains("PRIMITIVES") { hdr += 1 }
        guard hdr < lines.count else { throw err(.wfn, "missing 'MOL ORBITALS … PRIMITIVES … NUCLEI' header") }
        let ht = tokens(lines[hdr]).map { $0.uppercased() }
        func before(_ word: String) -> Int? {
            guard let k = ht.firstIndex(of: word), k > 0 else { return nil }
            return Int(ht[k - 1])
        }
        guard let nMO = before("MOL"), let nPrim = before("PRIMITIVES"), let nNuc = before("NUCLEI"), nPrim > 0, nNuc > 0 else {
            throw err(.wfn, "unreadable header line", line: hdr + 1)
        }
        var i = hdr + 1
        // Nuclei: "  O    1    (CENTRE  1)   0.00000000  0.00000000  0.22166488  CHARGE =  8.0"
        for _ in 0..<nNuc {
            guard i < lines.count else { throw err(.wfn, "missing nucleus lines") }
            let l = lines[i]; i += 1
            guard let close = l.firstIndex(of: ")") else { throw err(.wfn, "bad nucleus line", line: i) }
            let name = tokens(l[..<close]).first.map(String.init) ?? "X"
            let rest = l[l.index(after: close)...]
            let parts = rest.components(separatedBy: "CHARGE")
            let xyz = tokens(parts[0]).compactMap { parseFortranDouble($0) }
            guard xyz.count >= 3, xyz.prefix(3).allSatisfy(\.isFinite) else { throw err(.wfn, "bad nucleus coordinates", line: i) }
            var charge = 0.0
            if parts.count > 1 { charge = parseFortranDouble(parts[1].replacingOccurrences(of: "=", with: " ").trimmingCharacters(in: .whitespaces)) ?? 0 }
            var z = IOElements.atomicNumber(label: name) ?? 0
            if !charge.isFinite { charge = 0 }
            if z == 0, charge > 0, charge < 118.5 { z = Int(charge.rounded()) }
            f.nuclei.append(Nucleus(name: name, atomicNumber: z, position: Vec3(xyz[0], xyz[1], xyz[2]), charge: charge))
        }
        var centers: [Int] = [], types: [Int] = [], exps: [Double] = []
        while i < lines.count {
            let l = lines[i]
            let u = l.uppercased()
            if u.hasPrefix("CENTRE ASSIGNMENTS") || u.hasPrefix("CENTER ASSIGNMENTS") { centers += fixedInts(l, labelWidth: 20) }
            else if u.hasPrefix("TYPE ASSIGNMENTS") { types += fixedInts(l, labelWidth: 20) }
            else if u.hasPrefix("EXPONENTS") { exps += tokens(l.dropFirst(9)).compactMap { parseFortranDouble($0) } }
            else if u.hasPrefix("MO ") || u.hasPrefix("MO\t") { break }
            i += 1
        }
        guard centers.count >= nPrim, types.count >= nPrim, exps.count >= nPrim else {
            throw err(.wfn, "expected \(nPrim) primitives, read \(centers.count) centres, \(types.count) types, \(exps.count) exponents")
        }
        for p in 0..<nPrim {
            guard centers[p] >= 1, centers[p] <= nNuc else { throw err(.wfn, "primitive \(p + 1) on centre \(centers[p])") }
            guard powers(ofType: types[p]) != nil else { throw err(.wfn, "primitive type \(types[p]) is not supported (s to h only)") }
            f.primitives.append(Primitive(center: centers[p] - 1, type: types[p], exponent: exps[p]))
        }
        // MOs: "MO    1     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =  -20.241863"
        while i < lines.count {
            let l = lines[i]
            let u = l.uppercased()
            if u.hasPrefix("END DATA") { i += 1; break }
            guard u.hasPrefix("MO") else { i += 1; continue }
            let numTok = tokens(l.dropFirst(2)).first
            let number = numTok.flatMap { Int($0) } ?? (f.mos.count + 1)
            func value(after key: String) -> Double? {
                guard let r = u.range(of: key) else { return nil }
                let off = u.distance(from: u.startIndex, to: r.upperBound)
                let tail = l.dropFirst(off).replacingOccurrences(of: "=", with: " ")
                return tokens(tail).first.flatMap { parseFortranDouble($0) }
            }
            let occ = value(after: "OCC NO") ?? 0
            let ene = value(after: "ENERGY") ?? 0
            i += 1
            var c: [Double] = []
            c.reserveCapacity(nPrim)
            while c.count < nPrim, i < lines.count {
                // D16.8 fields; negative values may touch the previous one in some writers, so split on "D±xx".
                for t in tokens(lines[i]) {
                    if let v = parseFortranDouble(t) { c.append(v) } else { c += splitTouching(t) }
                }
                i += 1
            }
            guard c.count >= nPrim else { throw err(.wfn, "MO \(number): \(c.count) of \(nPrim) coefficients") }
            f.mos.append(MO(number: number, occupation: occ, energy: ene, isBeta: nil, coefficients: Array(c.prefix(nPrim))))
        }
        guard !f.mos.isEmpty else { throw err(.wfn, "no MOs") }
        if f.mos.count != nMO { /* trust what was read; some writers count differently */ }
        // " THE  HF ENERGY =    -74.963630821849 THE VIRIAL(-V/T)=   2.00517896"
        while i < lines.count {
            let u = lines[i].uppercased()
            if u.contains("ENERGY ="), let r = u.range(of: "ENERGY =") {
                let tail = u[r.upperBound...]
                f.totalEnergy = tokens(tail).first.flatMap { parseFortranDouble($0) }
                if let v = u.range(of: "=", range: r.upperBound..<u.endIndex).flatMap({ _ in u.range(of: "(-V/T)") }) {
                    f.virialRatio = tokens(u[v.upperBound...].replacingOccurrences(of: "=", with: " ")).first.flatMap { parseFortranDouble($0) }
                }
                break
            }
            i += 1
        }
        f.assignWFNSpins()
        return f
    }

    /// "0.123D+01-0.456D+00" → [1.23, -0.456].
    static func splitTouching(_ t: Substring) -> [Double] {
        var out: [Double] = []
        var cur = ""
        var prev: Character = " "
        for ch in t {
            if ch == "-", !cur.isEmpty, prev != "D", prev != "d", prev != "E", prev != "e" {
                if let v = parseFortranDouble(cur) { out.append(v) }
                cur = ""
            }
            cur.append(ch); prev = ch
        }
        if let v = parseFortranDouble(cur) { out.append(v) }
        return out
    }

    /// Unrestricted .wfn: every occupation ≤ 1 and the MO numbers jump (Gaussian numbers beta MOs from N+1) or
    /// the energies drop back: MOs from there on are beta.
    mutating func assignWFNSpins() {
        guard mos.count > 1, mos.allSatisfy({ $0.occupation <= 1.0001 }) else { return }
        for k in 1..<mos.count {
            let jump = mos[k].number != mos[k - 1].number &+ 1
            let drop = mos[k].energy < mos[k - 1].energy - 1e-6 && mos[k - 1].energy != 0
            if jump || drop {
                for j in mos.indices { mos[j].isBeta = j >= k }
                return
            }
        }
    }

    public static func parseWFX(_ text: String) throws -> AIMWavefunctionFile {
        var f = AIMWavefunctionFile(kind: .wfx)
        // Tag → content lines (first occurrence), plus the MO coefficient section kept in order.
        var sections: [String: [Substring]] = [:]
        var stack: [String] = []
        var moNumbers: [Int] = []
        var moCoefs: [[Double]] = []
        var inMO = false, inMONumber = false
        for raw in splitLines(text) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("<"), line.hasSuffix(">"), !line.hasPrefix("<?"), !line.hasPrefix("<!") {
                let closing = line.hasPrefix("</")
                let name = String(line.dropFirst(closing ? 2 : 1).dropLast()).trimmingCharacters(in: .whitespaces).lowercased()
                if closing {
                    if let k = stack.lastIndex(of: name) { stack.removeSubrange(k...) }
                    if name == "molecular orbital primitive coefficients" { inMO = false }
                    if name == "mo number" { inMONumber = false }
                } else {
                    stack.append(name)
                    if name == "molecular orbital primitive coefficients" { inMO = true }
                    if name == "mo number", inMO { inMONumber = true }
                    if name.hasPrefix("additional electron density function") { f.hasEDF = true }
                }
                continue
            }
            guard let top = stack.last else { continue }
            if inMO {
                if inMONumber {
                    if let n = Int(line) { moNumbers.append(n); moCoefs.append([]) }
                } else if !moCoefs.isEmpty {
                    for t in tokens(Substring(line)) { if let v = parseFortranDouble(t) { moCoefs[moCoefs.count - 1].append(v) } }
                }
                continue
            }
            // Ignore everything inside the EDF block (its primitives are not orbitals).
            if stack.contains(where: { $0.hasPrefix("additional electron density function") }) { continue }
            if sections[top] == nil || stack.count == 1 { sections[top, default: []].append(Substring(line)) }
        }
        func strings(_ k: String) -> [Substring] { (sections[k] ?? []).flatMap { tokens($0) } }
        func ints(_ k: String) -> [Int] { strings(k).compactMap { Int($0) } }
        func doubles(_ k: String) -> [Double] { strings(k).compactMap { parseFortranDouble($0) } }
        f.title = (sections["title"] ?? []).joined(separator: " ")
        guard let nNuc = ints("number of nuclei").first, nNuc > 0 else { throw err(.wfx, "missing <Number of Nuclei>") }
        guard let nPrim = ints("number of primitives").first, nPrim > 0 else { throw err(.wfx, "missing <Number of Primitives>") }
        let names = strings("nuclear names")
        let zs = ints("atomic numbers")
        let qs = doubles("nuclear charges")
        let xyz = doubles("nuclear cartesian coordinates")
        guard nNuc <= xyz.count / 3 else { throw err(.wfx, "<Nuclear Cartesian Coordinates> has \(xyz.count / 3) of \(nNuc) nuclei") }
        for k in 0..<nNuc {
            let name = k < names.count ? String(names[k]) : "X\(k + 1)"
            var z = k < zs.count ? zs[k] : (IOElements.atomicNumber(label: name) ?? 0)
            if !(0...118).contains(z) { z = 0 }
            f.nuclei.append(Nucleus(name: name, atomicNumber: z, position: Vec3(xyz[3 * k], xyz[3 * k + 1], xyz[3 * k + 2]),
                                    charge: k < qs.count ? qs[k] : Double(z)))
        }
        let centers = ints("primitive centers"), types = ints("primitive types"), exps = doubles("primitive exponents")
        guard centers.count >= nPrim, types.count >= nPrim, exps.count >= nPrim else {
            throw err(.wfx, "expected \(nPrim) primitives, read \(centers.count) centres, \(types.count) types, \(exps.count) exponents")
        }
        for p in 0..<nPrim {
            guard centers[p] >= 1, centers[p] <= nNuc else { throw err(.wfx, "primitive \(p + 1) on centre \(centers[p])") }
            guard powers(ofType: types[p]) != nil else { throw err(.wfx, "primitive type \(types[p]) is not supported (s to h only)") }
            f.primitives.append(Primitive(center: centers[p] - 1, type: types[p], exponent: exps[p]))
        }
        let occ = doubles("molecular orbital occupation numbers")
        let ene = doubles("molecular orbital energies")
        // Spin types: one line per MO, "Alpha and Beta" / "Alpha" / "Beta".
        let spinLines = (sections["molecular orbital spin types"] ?? []).map { $0.lowercased() }
        guard !moCoefs.isEmpty else { throw err(.wfx, "missing <Molecular Orbital Primitive Coefficients>") }
        for (k, c) in moCoefs.enumerated() {
            guard c.count >= nPrim else { throw err(.wfx, "MO \(moNumbers[k]): \(c.count) of \(nPrim) coefficients") }
            var beta: Bool? = nil
            if k < spinLines.count {
                let s = spinLines[k]
                beta = s.contains("alpha") ? false : (s.contains("beta") ? true : nil)
            }
            f.mos.append(MO(number: moNumbers[k], occupation: k < occ.count ? occ[k] : 0, energy: k < ene.count ? ene[k] : 0,
                            isBeta: beta, coefficients: Array(c.prefix(nPrim))))
        }
        f.totalEnergy = doubles("energy").first
        f.virialRatio = doubles("virial ratio (-v/t)").first
        f.netCharge = ints("net charge").first
        f.multiplicity = ints("electronic spin multiplicity").first
        return f
    }

    // MARK: Conversion

    /// Electrons (sum of occupations).
    public var electronCount: Double { mos.reduce(0) { $0 + $1.occupation } }

    public var isUnrestricted: Bool { mos.contains { $0.isBeta == true } }

    /// Geometry in Å with charge and multiplicity from the occupations.
    public var molecule: Molecule {
        var m = Molecule(title: title)
        for (k, n) in nuclei.enumerated() {
            var a = Atom(id: k, atomicNumber: n.atomicNumber, position: n.position * bohrToAngstrom)
            a.label = n.name
            m.atoms.append(a)
        }
        let zsum = nuclei.reduce(0.0) { $0 + $1.charge }
        let net = zsum - electronCount
        m.charge = netCharge ?? (net.isFinite && abs(net) < 1e6 ? Int(net.rounded()) : 0)
        if let mult = multiplicity { m.multiplicity = max(1, mult) } else {
            let (na, nb) = electronCounts
            m.multiplicity = max(1, abs(na - nb) + 1)
        }
        return m
    }

    /// (alpha, beta) electron counts from the occupations.
    var electronCounts: (Int, Int) {
        if isUnrestricted {
            let a = mos.filter { $0.isBeta != true }.reduce(0.0) { $0 + $1.occupation }
            let b = mos.filter { $0.isBeta == true }.reduce(0.0) { $0 + $1.occupation }
            func count(_ x: Double) -> Int { x.isFinite && abs(x) < 1e7 ? Int(x.rounded()) : 0 }
            return (count(a), count(b))
        }
        let doubly = mos.filter { $0.occupation > 1.5 }.count
        let singly = mos.filter { $0.occupation > 0.5 && $0.occupation <= 1.5 }.count
        return (doubly + singly, doubly)
    }

    /// Basis of uncontracted Cartesian shells plus, per primitive, its function index and coefficient factor
    /// (BasisSet coefficient = AIM coefficient × factor).
    public func basisMapping() -> (basis: BasisSet, function: [Int], factor: [Double]) {
        struct Key: Hashable { var center: Int; var l: Int; var exponent: Double }
        var shellOf: [Key: Int] = [:]
        var shells: [BasisSet.Shell] = []
        var primShell: [Int] = []
        for p in primitives {
            let pw = Self.powers(ofType: p.type)!
            let l = pw.0 + pw.1 + pw.2
            let key = Key(center: p.center, l: l, exponent: p.exponent)
            if let s = shellOf[key] { primShell.append(s); continue }
            shellOf[key] = shells.count
            primShell.append(shells.count)
            shells.append(BasisSet.Shell(atomIndex: p.center, center: nuclei[p.center].position, angularMomentum: l,
                                         isPure: false, exponents: [p.exponent], coefficients: [1]))
        }
        let basis = BasisSet(shells: shells)
        let offsets = basis.shellOffsets
        var function: [Int] = [], factor: [Double] = []
        for (k, p) in primitives.enumerated() {
            let pw = Self.powers(ofType: p.type)!
            let l = pw.0 + pw.1 + pw.2
            let idx = BasisSet.cartesianOrder(l).firstIndex { $0 == pw }!
            function.append(offsets[primShell[k]] + idx)
            // Normalized component: N = (2α/π)^{3/4} (4α)^{l/2} / sqrt((2i−1)!!(2j−1)!!(2k−1)!!).
            let a = p.exponent
            let n = pow(2 * a / .pi, 0.75) * pow(4 * a, Double(l) / 2)
                / (Self.dfact(2 * pw.0 - 1) * Self.dfact(2 * pw.1 - 1) * Self.dfact(2 * pw.2 - 1)).squareRoot()
            factor.append(1 / n)
        }
        return (basis, function, factor)
    }

    static func dfact(_ n: Int) -> Double {
        var r = 1.0, k = n
        while k > 1 { r *= Double(k); k -= 2 }
        return r
    }

    /// The MOs as a `Wavefunction` (uncontracted Cartesian basis). Alpha (or restricted) MOs keep the file
    /// order with occupied ones first; occupation counts follow `MoldenFile` (doubly + singly occupied).
    public var wavefunction: Wavefunction? {
        guard !mos.isEmpty, !primitives.isEmpty else { return nil }
        let (basis, function, factor) = basisMapping()
        let nbf = basis.functionCount
        func set(_ list: [MO], occupied: Int) -> MOCoefficients {
            // occupied first (stable), so occupiedCount marks them
            let sorted = list.enumerated().sorted { a, b in
                let oa = a.element.occupation > 0.5, ob = b.element.occupation > 0.5
                return oa != ob ? oa : a.offset < b.offset
            }.map(\.element)
            var c = [Double](repeating: 0, count: sorted.count * nbf)
            for (r, mo) in sorted.enumerated() {
                for (p, v) in mo.coefficients.enumerated() where v != 0 { c[r * nbf + function[p]] += v * factor[p] }
            }
            return MOCoefficients(energies: sorted.map(\.energy), coefficients: c, basisCount: nbf, occupiedCount: occupied)
        }
        let (na, nb) = electronCounts
        let z = nuclei.map(\.atomicNumber), pos = nuclei.map(\.position)
        if isUnrestricted {
            let a = mos.filter { $0.isBeta != true }, b = mos.filter { $0.isBeta == true }
            let oa = a.filter { $0.occupation > 0.5 }.count, ob = b.filter { $0.occupation > 0.5 }.count
            return Wavefunction(basis: basis, alpha: set(a, occupied: oa), beta: set(b, occupied: ob),
                                atomicNumbers: z, nuclearPositions: pos, betaElectronCount: ob)
        }
        return Wavefunction(basis: basis, alpha: set(mos, occupied: na), atomicNumbers: z, nuclearPositions: pos,
                            betaElectronCount: nb)
    }

    /// Orbital list for the level diagram (1-based per spin, as `MoldenFile` does).
    public var orbitals: [OrbitalInfo] {
        var out: [OrbitalInfo] = []
        var ia = 0, ib = 0
        let unr = isUnrestricted
        // same order as `wavefunction`: occupied first within each spin
        let ordered = mos.enumerated().sorted { a, b in
            let sa = a.element.isBeta == true, sb = b.element.isBeta == true
            if sa != sb { return !sa }
            let oa = a.element.occupation > 0.5, ob = b.element.occupation > 0.5
            return oa != ob ? oa : a.offset < b.offset
        }.map(\.element)
        for mo in ordered {
            let beta = mo.isBeta == true
            if beta { ib += 1 } else { ia += 1 }
            out.append(OrbitalInfo(index: beta ? ib : ia, energy: mo.energy, occupied: mo.occupation > 0.5,
                                   spin: unr ? (beta ? .beta : .alpha) : .restricted))
        }
        return out
    }

    public var result: CalculationResult {
        var r = CalculationResult()
        r.steps = [molecule]
        if let e = totalEnergy { r.energies = [e] }
        r.orbitals = orbitals
        r.normalTermination = true
        var ex = CalculationExtras()
        ex.program = kind == .wfx ? "wfx" : "wfn"
        if let e = totalEnergy { ex.finalEnergy = e }
        r.extras = ex
        return r
    }
}
