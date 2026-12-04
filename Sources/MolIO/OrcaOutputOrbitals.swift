import Foundation
import MolCore

/// MO coefficients printed in an ORCA output (`%output Print[P_MOs] 1 end`, "MOLECULAR ORBITALS" block) with the
/// basis printed by `! PrintBasis` / `Print[P_Basis] 2` ("BASIS SET IN INPUT FORMAT"), turned into a `Wavefunction`.
///
/// ORCA function order and signs are mapped to the `BasisSet` conventions by the printed labels: p is printed
/// pz, px, py; pure functions m = 0, +1, −1, +2, −2, …; ORCA's |m| ≥ 3 functions have the opposite sign of the
/// standard real solid harmonics (as in its Molden files, see `MoldenFile`). Coefficients are printed with 6 decimals.
public struct OrcaOutputOrbitals: Sendable {
    public var wavefunction: Wavefunction

    public struct Diagnosis: Sendable, Equatable {
        public var hasCoefficients = false
        public var hasBasisPrintout = false
        public var failure: String?
    }

    struct Fail: Error, CustomStringConvertible { var description: String }

    public static func read(_ text: String) -> OrcaOutputOrbitals? {
        guard text.contains("MOLECULAR ORBITALS"), text.contains("BASIS SET IN INPUT FORMAT") else { return nil }
        return try? parse(text)
    }

    public static func diagnose(_ text: String) -> Diagnosis {
        var d = Diagnosis()
        for l in splitLines(text) {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("MOLECULAR ORBITALS") { d.hasCoefficients = true }
            else if t == "BASIS SET IN INPUT FORMAT" { d.hasBasisPrintout = true }
        }
        do { _ = try parse(text) } catch { d.failure = "\(error)" }
        return d
    }

    struct Shell { var l: Int; var exps: [Double]; var coefs: [Double] }

    static func parse(_ text: String) throws -> OrcaOutputOrbitals {
        let lines = splitLines(text)
        var moStart: Int?
        for (k, l) in lines.enumerated() where l.trimmingCharacters(in: .whitespaces).hasPrefix("MOLECULAR ORBITALS") { moStart = k }
        guard let ms = moStart else { throw Fail(description: "the output prints no MO coefficients (add %output Print[P_MOs] 1 end)") }

        // Geometry (Bohr) and basis printout: last ones before the MO block.
        var coordLine: Int?, basisLine: Int?
        for k in 0..<ms {
            let t = lines[k].trimmingCharacters(in: .whitespaces)
            if t == "CARTESIAN COORDINATES (A.U.)" { coordLine = k }
            else if t == "BASIS SET IN INPUT FORMAT" { basisLine = k }
        }
        guard let cl = coordLine else { throw Fail(description: "no CARTESIAN COORDINATES (A.U.) before the MO coefficients") }
        guard let bl = basisLine else { throw Fail(description: "the output has no basis set printout (add ! PrintBasis)") }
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

        // "NewGTO H" … "S 3" / "   1   3.4252509100   0.1543289707" … "end;"
        var byElement: [String: [Shell]] = [:]
        var el: String?
        i = bl + 1
        while i < ms {
            let t = tokens(lines[i])
            if t.first?.lowercased() == "newgto", t.count >= 2 { el = t[1].lowercased(); byElement[el!] = []; i += 1; continue }
            if t.first?.lowercased().hasPrefix("end") == true { el = nil; i += 1; continue }
            if let e = el, t.count == 2, let np = Int(t[1]), let l = "spdfghi".firstIndex(of: Character(t[0].lowercased())) {
                let lv = "spdfghi".distance(from: "spdfghi".startIndex, to: l)
                var s = Shell(l: lv, exps: [], coefs: [])
                for p in 0..<np {
                    guard i + 1 + p < lines.count else { throw Fail(description: "basis printout is cut off") }
                    let v = tokens(lines[i + 1 + p]).compactMap { Double($0) }
                    guard v.count >= 3 else { throw Fail(description: "unreadable primitive line \(i + 2 + p)") }
                    s.exps.append(v[1]); s.coefs.append(v[2])
                }
                byElement[e, default: []].append(s)
                i += 1 + np
                continue
            }
            if t.isEmpty || t.first == "#" { i += 1; continue }
            if lines[i].contains("-----") && byElement.count > 0 && el == nil { break }
            i += 1
        }
        var shells: [BasisSet.Shell] = []
        for (a, s) in symbols.enumerated() {
            guard let list = byElement[s] else { throw Fail(description: "no basis printed for element \(s)") }
            for sh in list {
                shells.append(BasisSet.Shell(atomIndex: a, center: pos[a], angularMomentum: sh.l, isPure: sh.l >= 2,
                                             exponents: sh.exps, coefficients: sh.coefs))
            }
        }
        let basis = BasisSet(shells: shells)
        let nbf = basis.functionCount

        // MO block: groups of (indices, energies, occupations, dashes, rows). A second set (UHF beta) restarts at 0.
        struct Set { var cols: [Int: [Double]] = [:]; var energy: [Int: Double] = [:]; var occ: [Int: Double] = [:]; var labels: [String] = [] }
        var sets: [Set] = [Set()]
        i = ms + 1
        while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("---") || lines[i].trimmingCharacters(in: .whitespaces).isEmpty { i += 1 }
        while i < lines.count {
            var t = tokens(lines[i])
            if t.isEmpty {
                // blank lines between the alpha and beta sets / at the end
                var k = i + 1
                while k < lines.count, tokens(lines[k]).isEmpty { k += 1 }
                guard k < lines.count, tokens(lines[k]).allSatisfy({ Int($0) != nil }) else { break }
                i = k; t = tokens(lines[i])
            }
            guard t.allSatisfy({ Int($0) != nil }) else { break }
            let idx = t.compactMap { Int($0) }
            let n = idx.count
            if let first = idx.first, first == 0, !sets[sets.count - 1].cols.isEmpty { sets.append(Set()) }
            guard i + 3 < lines.count,
                  let en = GaussianLogOrbitals.rowValues(lines[i + 1], count: n),
                  let oc = GaussianLogOrbitals.rowValues(lines[i + 2], count: n) else { throw Fail(description: "unreadable MO header at line \(i + 1)") }
            i += 3
            if lines[i].contains("--------") { i += 1 }
            var cols = [[Double]](repeating: [], count: n)
            var labels: [String] = []
            while i < lines.count {
                let lt = tokens(lines[i])
                guard lt.count == n + 2, let f = lt.first, f.first?.isNumber == true, f.last?.isLetter == true,
                      let v = GaussianLogOrbitals.rowValues(lines[i], count: n) else { break }
                labels.append(lt[1].lowercased())
                for c in 0..<n { cols[c].append(v[c]) }
                i += 1
            }
            guard labels.count == nbf else {
                throw Fail(description: "the basis has \(nbf) functions but the output prints \(labels.count) coefficient rows")
            }
            let s = sets.count - 1
            sets[s].labels = labels
            for c in 0..<n { sets[s].cols[idx[c]] = cols[c]; sets[s].energy[idx[c]] = en[c]; sets[s].occ[idx[c]] = oc[c] }
        }
        guard let labels = sets.first?.labels, !labels.isEmpty else { throw Fail(description: "empty MO coefficient block") }

        // Row → BasisSet function index and sign, from the labels shell by shell.
        var perm = [Int](repeating: 0, count: nbf), sign = [Double](repeating: 1, count: nbf)
        var row = 0
        for (si, off) in basis.shellOffsets.enumerated() {
            let l = basis.shells[si].angularMomentum
            let n = basis.shells[si].functionCount
            for r in 0..<n {
                let lab = labels[row + r]
                let target: Int
                var sg = 1.0
                switch l {
                case 0: target = 0
                case 1:
                    if lab.hasSuffix("px") { target = 0 } else if lab.hasSuffix("py") { target = 1 } else if lab.hasSuffix("pz") { target = 2 }
                    else { throw Fail(description: "unexpected p label \(lab)") }
                case 2:
                    let d: [String: Int] = ["dz2": 0, "dxz": 1, "dyz": 2, "dx2y2": 3, "dxy": 4]
                    guard let k = d[String(lab.drop { $0.isNumber })] else {
                        throw Fail(description: "unexpected d label \(lab)")
                    }
                    target = k
                default:
                    // "1f+3", "2g-4", "1f0"
                    let body = lab.drop { $0.isNumber }.dropFirst()
                    guard let m = Int(body), abs(m) <= l, let k = BasisSet.pureOrder(l).firstIndex(of: m) else {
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
        let (a, na, da) = coefficients(sets[0])
        if sets.count > 1 {
            let (b, nb, _) = coefficients(sets[1])
            return OrcaOutputOrbitals(wavefunction: Wavefunction(basis: basis, alpha: a, beta: b, atomicNumbers: zs, nuclearPositions: pos,
                                                                betaElectronCount: nb))
        }
        _ = na
        return OrcaOutputOrbitals(wavefunction: Wavefunction(basis: basis, alpha: a, atomicNumbers: zs, nuclearPositions: pos,
                                                            betaElectronCount: da))
    }
}
