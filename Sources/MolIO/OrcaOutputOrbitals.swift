import Foundation
import MolCore

/// MO coefficients printed in an ORCA output (`%output Print[P_MOs] 1 end` or `! LargePrint`, "MOLECULAR ORBITALS"
/// block) with the basis printed by `! PrintBasis` / `Print[P_Basis] 2` ("BASIS SET IN INPUT FORMAT"), turned into a
/// `Wavefunction`.
///
/// ORCA function order and signs are mapped to the `BasisSet` conventions by the printed labels: p is printed
/// pz, px, py; pure functions m = 0, +1, −1, +2, −2, …; ORCA's |m| ≥ 3 functions have the opposite sign of the
/// standard real solid harmonics (as in its Molden files, see `MoldenFile`). Coefficients are printed with 6 decimals
/// in fields 10 characters wide, so a value ≤ −10 (or ≥ 100) fills its field and runs into the previous one
/// ("0.012345-12.345678"); large diffuse bases have such coefficients in the high virtual orbitals. Row labels are
/// "<atom><element> <function>" ("  0C   1s", "1000H  1s", "12Ru  1f+3").
public struct OrcaOutputOrbitals: Sendable {
    public var wavefunction: Wavefunction

    public struct Diagnosis: Sendable, Equatable {
        public var hasCoefficients = false
        public var hasBasisPrintout = false
        /// Keywords seen in the input echo ("|  1> ! B3LYP def2-TZVP LargePrint").
        public var inputHasLargePrint = false
        public var inputHasPrintBasis = false
        public var inputPrintsMOs = false
        public var failure: String?
    }

    struct Fail: Error, CustomStringConvertible { var description: String }

    public static func read(_ text: String) -> OrcaOutputOrbitals? {
        guard text.fastContains("MOLECULAR ORBITALS"), text.fastContains("BASIS SET IN INPUT FORMAT") else { return nil }
        return try? parse(text)
    }

    public static func diagnose(_ text: String) -> Diagnosis {
        var d = Diagnosis()
        for l in splitLines(text) {
            let t = trimBlanks(l)
            if t.hasPrefix("MOLECULAR ORBITALS") { d.hasCoefficients = true }
            else if t == "BASIS SET IN INPUT FORMAT" { d.hasBasisPrintout = true }
            else if t.hasPrefix("|"), let gt = t.firstIndex(of: ">") {
                // Input echo: "|  1> ! B3LYP def2-TZVP LargePrint" / "|  4>   Print[ P_MOs ] 1"
                let body = t[t.index(after: gt)...].lowercased().replacingOccurrences(of: " ", with: "")
                let code = body.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                if code.hasPrefix("!") {
                    if code.fastContains("largeprint") { d.inputHasLargePrint = true }
                    if code.fastContains("printbasis") { d.inputHasPrintBasis = true }
                    if code.fastContains("printmos") { d.inputPrintsMOs = true }
                }
                // "Print[ P_MOs ] 1" / "print[p_mos] true"; "Print[ P_Basis ] 2" (or higher)
                if let r = code.fastRange(of: "print[p_mos]") {
                    let v = code[r.upperBound...]
                    if !(v.hasPrefix("0") || v.hasPrefix("false")) { d.inputPrintsMOs = true }
                }
                if let r = code.fastRange(of: "print[p_basis]"), let v = Int(code[r.upperBound...].prefix { $0.isNumber }), v >= 2 {
                    d.inputHasPrintBasis = true
                }
            }
        }
        if d.hasCoefficients || d.hasBasisPrintout {
            do { _ = try parse(text) } catch { d.failure = "\(error)" }
        }
        return d
    }

    struct Shell { var l: Int; var exps: [Double]; var coefs: [Double] }

    /// Contraction coefficients (for normalized primitives) scaled so the contracted function has norm 1: the MO
    /// coefficients refer to normalized contracted functions, and the printout repeats the basis library's numbers.
    static func normalizedContraction(_ s: Shell) -> [Double] {
        let p = Double(s.l) + 1.5
        var n2 = 0.0
        for i in s.coefs.indices { for j in s.coefs.indices {
            n2 += s.coefs[i] * s.coefs[j] * pow(2 * (s.exps[i] * s.exps[j]).squareRoot() / (s.exps[i] + s.exps[j]), p)
        } }
        guard n2 > 1e-300, n2.isFinite else { return s.coefs }
        let k = 1 / n2.squareRoot()
        return s.coefs.map { $0 * k }
    }

    // MARK: number fields

    /// The `n` numbers of `s`, which are printed with a fixed number of decimals in fixed-width fields and may run
    /// together when a value fills its field ("0.466145-12.345678", "-0.000001123.456789"). Nil unless exactly `n`.
    static func fixedDecimalValues(_ s: Substring, count n: Int) -> [Double]? {
        let tk = tokens(s)
        if tk.count == n {
            let v = tk.compactMap { Double($0) }
            if v.count == n { return v }
        }
        // Decimals: the shortest run of digits after a '.' over the fields, else ORCA's 6 (coefficients) or 5
        // (energies, occupations): a field of merged positive values ("-0.000001123.456789") has a longer run.
        var dec = Int.max
        for t in tk {
            guard let dot = t.firstIndex(of: ".") else { return nil }
            dec = min(dec, t[t.index(after: dot)...].prefix { $0.isASCII && $0.isNumber }.count)
        }
        for d in [dec, 6, 5] where d > 0 && d < 20 {
            if let v = scan(tk, decimals: d), v.count == n { return v }
        }
        return nil
    }

    private static func scan(_ tk: [Substring], decimals dec: Int) -> [Double]? {
        var out: [Double] = []
        for t in tk {
            var i = t.startIndex
            while i < t.endIndex {
                let start = i
                if t[i] == "-" || t[i] == "+" { i = t.index(after: i) }
                while i < t.endIndex, t[i].isASCII, t[i].isNumber { i = t.index(after: i) }
                guard i < t.endIndex, t[i] == "." else { return nil }
                i = t.index(after: i)
                for _ in 0..<dec {
                    guard i < t.endIndex, t[i].isASCII, t[i].isNumber else { return nil }
                    i = t.index(after: i)
                }
                guard let v = Double(t[start..<i]) else { return nil }
                out.append(v)
            }
        }
        return out
    }

    /// "  0C   1s         0.466145 -0.002206" → ("1s", values); also "1000H  1s", "12Ru 10s", "3C 1dx2y2".
    static func coefficientRow(_ line: Substring, count n: Int) -> (label: String, values: [Double])? {
        // ASCII rows (all of them in practice) are scanned as bytes: this runs on every coefficient row, hundreds of
        // thousands in a big printout, and walking Characters dominated the read.
        let u = line.utf8
        let span: (Int, Int, Int)?? = u.withContiguousStorageIfAvailable { b -> (Int, Int, Int)? in
            let e = b.count
            var i = 0
            @inline(__always) func digit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
            @inline(__always) func letter(_ c: UInt8) -> Bool { (c | 0x20) >= 97 && (c | 0x20) <= 122 }
            guard !b.contains(where: { $0 >= 0x80 }) else { return (-1, -1, -1) }
            while i < e, b[i] == 32 || b[i] == 9 { i += 1 }
            let atomStart = i
            while i < e, digit(b[i]) { i += 1 }
            guard i > atomStart, i < e, letter(b[i]) else { return nil }
            while i < e, letter(b[i]) { i += 1 }
            while i < e, b[i] == 32 || b[i] == 9 { i += 1 }
            let labelStart = i
            guard i < e, digit(b[i]) else { return nil }
            var hasLetter = false
            while i < e, b[i] != 32, b[i] != 9 { if letter(b[i]) { hasLetter = true }; i += 1 }
            guard hasLetter else { return nil }
            return (labelStart, i, e)
        }
        switch span {
        case .some(.some(let s)) where s.0 >= 0:
            let lo = u.index(u.startIndex, offsetBy: s.0), hi = u.index(lo, offsetBy: s.1 - s.0)
            guard let v = fixedDecimalValues(line[hi...], count: n) else { return nil }
            return (String(line[lo..<hi]).lowercased(), v)
        case .some(.none): return nil
        default: break   // non-ASCII or bridged text: the Character scan below
        }
        var i = line.startIndex
        func skipSpaces() { while i < line.endIndex, line[i] == " " || line[i] == "\t" { i = line.index(after: i) } }
        skipSpaces()
        let atomStart = i
        while i < line.endIndex, line[i].isASCII, line[i].isNumber { i = line.index(after: i) }
        guard i > atomStart, i < line.endIndex, line[i].isLetter else { return nil }
        while i < line.endIndex, line[i].isLetter { i = line.index(after: i) }   // element (may touch the label)
        skipSpaces()
        let labelStart = i
        guard i < line.endIndex, line[i].isASCII, line[i].isNumber else { return nil }
        while i < line.endIndex, line[i] != " ", line[i] != "\t" { i = line.index(after: i) }
        let label = String(line[labelStart..<i]).lowercased()
        guard label.contains(where: { $0.isLetter }), let v = fixedDecimalValues(line[i...], count: n) else { return nil }
        return (label, v)
    }

    // MARK: parse

    static func parse(_ text: String) throws -> OrcaOutputOrbitals {
        let lines = splitLines(text)
        var starts: [Int] = []
        for (k, l) in lines.enumerated() where l.fastContains("MOLECULAR ORBITALS") && trimBlanks(l).hasPrefix("MOLECULAR ORBITALS") { starts.append(k) }
        guard !starts.isEmpty else { throw Fail(description: "the output prints no MO coefficients (add %output Print[P_MOs] 1 end)") }
        // The last complete printout wins (optimizations print one per cycle; a run stopped while printing leaves a
        // partial last one). Report the failure of the last block if none can be used.
        var firstError: Error?
        for ms in starts.reversed() {
            do { return try parse(lines, moStart: ms) } catch { if firstError == nil { firstError = error } }
        }
        throw firstError!
    }

    static func parse(_ lines: [Substring], moStart ms: Int) throws -> OrcaOutputOrbitals {
        // Geometry (Bohr), basis printout, basis groups and dimension: last ones before the MO block.
        var coordLine: Int?, basisLine: Int?, groupLine: Int?, basisDimension: Int?
        for k in 0..<ms {
            let t = trimBlanks(lines[k])
            if t == "CARTESIAN COORDINATES (A.U.)" { coordLine = k }
            else if t == "BASIS SET IN INPUT FORMAT" { basisLine = k }
            else if t == "BASIS SET INFORMATION" { groupLine = k }
            else if t.hasPrefix("Basis Dimension"), t.fastContains("...."), let n = tokens(lines[k]).last.flatMap({ Int($0) }) { basisDimension = n }
        }
        guard let cl = coordLine else { throw Fail(description: "no CARTESIAN COORDINATES (A.U.) before the MO coefficients") }
        guard let bl = basisLine else {
            throw Fail(description: "the output has no basis set printout (add ! PrintBasis; LargePrint alone does not print it)")
        }
        var symbols: [String] = [], zs: [Int] = [], pos: [Vec3] = []
        var i = cl + 3
        while i < lines.count {
            let t = tokens(lines[i])
            guard t.count >= 8, Int(t[0]) != nil, let x = Double(t[t.count - 3]), let y = Double(t[t.count - 2]), let z = Double(t[t.count - 1]) else { break }
            let sym = String(t[1])
            symbols.append(sym.lowercased())
            zs.append(IOElements.atomicNumber(label: sym) ?? 0)
            pos.append(Vec3(x, y, z))
            i += 1
        }
        guard !zs.isEmpty else { throw Fail(description: "empty coordinate table") }

        // "# Basis set for element : H" / "NewGTO H" … "S 3" / "   1   3.4252509100   0.1543289707" … "end;"
        var printed: [(element: String, shells: [Shell])] = []
        var el: String?
        i = bl + 1
        while i < ms {
            let t = tokens(lines[i])
            if t.first?.lowercased() == "newgto", t.count >= 2 { el = t[1].lowercased(); printed.append((el!, [])); i += 1; continue }
            if t.first?.lowercased().hasPrefix("end") == true { el = nil; i += 1; continue }
            if el != nil, t.count == 2, t[0].count == 1, let np = Int(t[1]), np >= 1, np <= 1000,
               let letter = t[0].lowercased().first, let l = "spdfghi".firstIndex(of: letter) {
                let lv = "spdfghi".distance(from: "spdfghi".startIndex, to: l)
                var s = Shell(l: lv, exps: [], coefs: [])
                for p in 0..<np {
                    guard i + 1 + p < lines.count else { throw Fail(description: "basis printout is cut off") }
                    let v = tokens(lines[i + 1 + p]).compactMap { Double($0) }
                    guard v.count >= 3 else { throw Fail(description: "unreadable primitive line \(i + 2 + p)") }
                    s.exps.append(v[1]); s.coefs.append(v[2])
                }
                printed[printed.count - 1].shells.append(s)
                i += 1 + np
                continue
            }
            if t.isEmpty || t.first == "#" { i += 1; continue }
            if lines[i].fastContains("-----") && !printed.isEmpty && el == nil { break }
            i += 1
        }
        let perAtom = try shellsPerAtom(printed, symbols: symbols, lines: lines, groupLine: groupLine, end: bl)
        var shells: [BasisSet.Shell] = []
        for (a, list) in perAtom.enumerated() {
            for sh in list {
                shells.append(BasisSet.Shell(atomIndex: a, center: pos[a], angularMomentum: sh.l, isPure: sh.l >= 2,
                                             exponents: sh.exps, coefficients: normalizedContraction(sh)))
            }
        }
        let basis = BasisSet(shells: shells)
        let nbf = basis.functionCount
        if let dim = basisDimension, dim != nbf {
            throw Fail(description: "the basis set printout adds up to \(nbf) functions, but the calculation used \(dim) (Basis Dimension)")
        }

        // MO block: groups of (indices, energies, occupations, dashes, rows). A second set (UHF beta) restarts at 0.
        struct Set { var cols: [Int: [Double]] = [:]; var energy: [Int: Double] = [:]; var occ: [Int: Double] = [:]; var labels: [String] = [] }
        var sets: [Set] = [Set()]
        i = ms + 1
        while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("---") || lines[i].trimmingCharacters(in: .whitespaces).isEmpty { i += 1 }
        while i < lines.count {
            try ReadProgress.report(i - ms, of: lines.count - ms)
            var t = tokens(lines[i])
            if t.isEmpty {
                // blank lines between the alpha and beta sets / at the end
                var k = i + 1
                while k < lines.count, tokens(lines[k]).isEmpty { k += 1 }
                guard k < lines.count, tokens(lines[k]).allSatisfy({ Int($0) != nil }) else { break }
                i = k; t = tokens(lines[i])
            }
            guard !t.isEmpty, t.allSatisfy({ Int($0) != nil }) else { break }
            let idx = t.compactMap { Int($0) }
            let n = idx.count
            // ORCA numbers MOs from 0, and there are never more MOs than basis functions.
            guard idx.allSatisfy({ $0 >= 0 && $0 < nbf }) else {
                throw Fail(description: "orbital numbers \(idx.first ?? 0)–\(idx.last ?? 0) are outside the \(nbf) basis functions (line \(i + 1))")
            }
            if let first = idx.first, first == 0, !sets[sets.count - 1].cols.isEmpty { sets.append(Set()) }
            guard i + 3 < lines.count,
                  let en = fixedDecimalValues(lines[i + 1], count: n) ?? GaussianLogOrbitals.rowValues(lines[i + 1], count: n),
                  let oc = fixedDecimalValues(lines[i + 2], count: n) ?? GaussianLogOrbitals.rowValues(lines[i + 2], count: n) else {
                throw Fail(description: "unreadable energy/occupation lines of orbitals \(idx.first!)–\(idx.last!) (line \(i + 2))")
            }
            i += 3
            if lines[i].fastContains("--------") { i += 1 }
            var cols = [[Double]](repeating: [], count: n)
            cols = cols.map { var c = $0; c.reserveCapacity(nbf); return c }
            var labels: [String] = []
            labels.reserveCapacity(nbf)
            while i < lines.count, labels.count < nbf, let r = coefficientRow(lines[i], count: n) {
                labels.append(r.label)
                for c in 0..<n { cols[c].append(r.values[c]) }
                i += 1
            }
            if labels.count < nbf {
                let what = i < lines.count ? lines[i].trimmingCharacters(in: .whitespaces) : "end of file"
                let shown = what.isEmpty ? "a blank line" : "“\(what.count > 70 ? what.prefix(70) + "…" : what)”"
                throw Fail(description: "the coefficients of orbitals \(idx.first!)–\(idx.last!) stop after \(labels.count) of the \(nbf) basis-function rows, at line \(i + 1): \(shown)")
            }
            if i < lines.count, coefficientRow(lines[i], count: n) != nil {
                throw Fail(description: "the output prints more coefficient rows than the \(nbf) functions of the basis set printout (orbitals \(idx.first!)–\(idx.last!))")
            }
            let s = sets.count - 1
            if sets[s].labels.isEmpty { sets[s].labels = labels }
            else if sets[s].labels != labels { throw Fail(description: "the row labels of orbitals \(idx.first!)–\(idx.last!) differ from the first block") }
            for c in 0..<n { sets[s].cols[idx[c]] = cols[c]; sets[s].energy[idx[c]] = en[c]; sets[s].occ[idx[c]] = oc[c] }
        }
        guard let labels = sets.first?.labels, !labels.isEmpty else { throw Fail(description: "empty MO coefficient block") }

        // Row → BasisSet function index and sign, from the labels shell by shell.
        var perm = [Int](repeating: 0, count: nbf), sign = [Double](repeating: 1, count: nbf)
        var row = 0
        let lname = Array("spdfghi")
        for (si, off) in basis.shellOffsets.enumerated() {
            let l = basis.shells[si].angularMomentum
            let n = basis.shells[si].functionCount
            for r in 0..<n {
                let lab = labels[row + r]
                let body = lab.drop { $0.isNumber }   // "pz", "dx2y2", "f+3"
                guard body.first == lname[min(l, lname.count - 1)] else {
                    throw Fail(description: "coefficient row \(row + r + 1) is \(lab) where the basis set printout has a\(l == 0 || l == 3 ? "n" : "") \(lname[min(l, lname.count - 1)]) function (atom \(basis.shells[si].atomIndex + 1))")
                }
                let target: Int
                var sg = 1.0
                switch l {
                case 0: target = 0
                case 1:
                    if body == "px" { target = 0 } else if body == "py" { target = 1 } else if body == "pz" { target = 2 }
                    else { throw Fail(description: "unexpected p label \(lab)") }
                case 2:
                    let d: [String: Int] = ["dz2": 0, "dxz": 1, "dyz": 2, "dx2y2": 3, "dxy": 4]
                    guard let k = d[String(body)] else { throw Fail(description: "unexpected d label \(lab)") }
                    target = k
                default:
                    // "1f+3", "2g-4", "1f0"
                    guard let m = Int(body.dropFirst()), (-l...l).contains(m), let k = BasisSet.pureOrder(l).firstIndex(of: m) else {
                        throw Fail(description: "unexpected label \(lab)")
                    }
                    target = k
                    if abs(m) >= 3 { sg = -1 }
                }
                perm[row + r] = off + target
                sign[row + r] = sg
            }
            row += n
        }
        func coefficients(_ s: Set) -> (MOCoefficients, Int, Int) {
            let count = (s.cols.keys.max() ?? -1) + 1
            var c = [Double](repeating: 0, count: count * nbf)
            var e = [Double](repeating: 0, count: count)
            for (mo, col) in s.cols { for r in 0..<nbf { c[mo * nbf + perm[r]] = col[r] * sign[r] } }
            for (mo, v) in s.energy { e[mo] = v }
            let occ = (0..<count).map { s.occ[$0] ?? 0 }
            let singlyOrMore = occ.filter { $0 > 0.5 }.count, doubly = occ.filter { $0 > 1.5 }.count
            return (MOCoefficients(energies: e, coefficients: c, basisCount: nbf, occupiedCount: singlyOrMore), singlyOrMore, doubly)
        }
        var (a, _, da) = coefficients(sets[0])
        if sets.count == 1 {
            // Electrons from the occupation sum, so natural orbitals (CASSCF: 1.93, 1.80, …, 0.07) give the
            // closed-shell HOMO/LUMO; integer occupations (RHF, ROHF 2,2,1) give the same counts as before.
            let sum = sets[0].occ.values.reduce(0, +)
            let total = sum.isFinite && sum >= 0 && sum < 1e7 ? Int(sum.rounded()) : 0
            if total > 0 {
                a = MOCoefficients(energies: a.energies, coefficients: a.coefficients, basisCount: nbf, occupiedCount: (total + 1) / 2)
                da = total / 2
            }
            let occ = (0..<a.orbitalCount).map { sets[0].occ[$0] ?? 0 }
            if occ.contains(where: { abs($0 - $0.rounded()) > 0.02 }) { a.occupations = occ }
        }
        if sets.count > 1 {
            let (b, nb, _) = coefficients(sets[1])
            return OrcaOutputOrbitals(wavefunction: Wavefunction(basis: basis, alpha: a, beta: b, atomicNumbers: zs, nuclearPositions: pos,
                                                                betaElectronCount: nb))
        }
        return OrcaOutputOrbitals(wavefunction: Wavefunction(basis: basis, alpha: a, atomicNumbers: zs, nuclearPositions: pos,
                                                            betaElectronCount: da))
    }

    /// Shells of each atom. One printout per element is the usual case; when an element has more than one basis
    /// (a different basis on some atoms), the printouts are matched to the atoms through "BASIS SET INFORMATION":
    /// "Group   1 Type O   : 6s3p contracted to 2s1p pattern {33/3}" and "Atom   0O    basis set group =>   1".
    static func shellsPerAtom(_ printed: [(element: String, shells: [Shell])], symbols: [String],
                              lines: [Substring], groupLine: Int?, end: Int) throws -> [[Shell]] {
        var byElement: [String: [[Shell]]] = [:]
        for p in printed { byElement[p.element, default: []].append(p.shells) }
        if byElement.values.allSatisfy({ $0.count == 1 }) {
            return try symbols.map { s in
                guard let list = byElement[s]?.first else { throw Fail(description: "no basis printed for element \(s)") }
                return list
            }
        }
        func pattern(_ shells: [Shell]) -> String {
            var counts = [Int](repeating: 0, count: 7)
            for s in shells { counts[min(s.l, 6)] += 1 }
            return zip(Array("spdfghi"), counts).filter { $0.1 > 0 }.map { "\($0.1)\($0.0)" }.joined()
        }
        guard let gl = groupLine else { throw Fail(description: "several basis sets for one element, and no BASIS SET INFORMATION to tell the atoms apart") }
        var groupPattern: [Int: String] = [:], atomGroup: [Int: Int] = [:]
        for k in gl..<end {
            let t = tokens(lines[k])
            if t.first == "Group", t.count >= 2, let g = Int(t[1]), let c = t.firstIndex(of: "to"), c + 1 < t.count {
                groupPattern[g] = String(t[c + 1]).lowercased()
            } else if t.first == "Atom", t.count >= 2, let g = t.last.flatMap({ Int($0) }), lines[k].fastContains("group =>") {
                let a = Int(t[1].prefix { $0.isNumber }) ?? -1
                atomGroup[a] = g
            }
        }
        return try symbols.enumerated().map { a, s in
            let candidates = byElement[s] ?? []
            guard !candidates.isEmpty else { throw Fail(description: "no basis printed for element \(s)") }
            if candidates.count == 1 { return candidates[0] }
            guard let g = atomGroup[a], let p = groupPattern[g],
                  let match = candidates.first(where: { pattern($0) == p }) else {
                throw Fail(description: "cannot tell which of the \(candidates.count) printed \(s) basis sets atom \(a + 1) uses")
            }
            return match
        }
    }
}
