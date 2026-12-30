import Foundation
import MolCore

/// MO coefficients printed in a Gaussian log (`pop=full`, or `pop=regular` for a subset of orbitals) turned into a
/// `Wavefunction`, so orbitals can be drawn without the checkpoint.
///
/// The basis comes from the `gfinput` / `gfprint` block ("AO basis set in the form of general basis input") when
/// the log has one, else from `StandardBasisLibrary` when the "Standard basis:" name is one VibeView carries.
/// d/f shells are pure or Cartesian as printed in "(5D, 7F)" / "(6D, 10F)"; g and higher are pure. The log prints the
/// coefficients of the same functions, in the same order and normalization, as the formatted checkpoint (verified
/// against formchk output in the `io.gaussian.logOrbitals*` checks), only rounded to 5 decimals.
///
/// Orbitals the log does not print (pop=regular) get zero coefficients; `printedOrbitals` lists the ones that are
/// real. Coefficients refer to the orientation printed last before them (Standard orientation unless `nosymm`).
public struct GaussianLogOrbitals: Sendable {
    public var wavefunction: Wavefunction
    /// 0-based alpha (restricted) and beta orbital indices that have printed coefficients.
    public var printedAlpha: [Int]
    public var printedBeta: [Int]
    /// Where the basis came from: "gfinput" or "library:<name>".
    public var basisSource: String
    public var basisName: String?

    /// What a log offers for orbitals, used to explain why surfaces cannot be drawn.
    public struct Diagnosis: Sendable, Equatable {
        public var hasCoefficients = false
        public var hasBasisPrintout = false
        public var basisName: String?
        public var basisIsGeneral = false
        public var basisFunctions: Int?
        public var usesECP = false
        public var libraryHasBasis = false
        /// Reason a wavefunction could not be built from printed coefficients (nil when it was).
        public var failure: String?
    }

    // MARK: Entry points

    /// nil when the log prints no MO coefficients or the basis cannot be rebuilt (see `diagnose`).
    public static func read(_ text: String) -> GaussianLogOrbitals? {
        guard text.fastContains("Molecular Orbital Coefficients:") else { return nil }
        return try? parse(text)
    }

    public static func diagnose(_ text: String) -> Diagnosis {
        var d = Diagnosis()
        let lines = splitLines(text)
        for l in lines {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasSuffix("Molecular Orbital Coefficients:") { d.hasCoefficients = true }
            else if t.hasPrefix("AO basis set in the form of general basis input") || t.hasPrefix("AO basis set:") { d.hasBasisPrintout = true }
            else if t.hasPrefix("Standard basis:") { d.basisName = standardBasisName(t) }
            else if t.hasPrefix("General basis read from cards") { d.basisIsGeneral = true }
            else if t.fastContains("basis functions,"), let n = tokens(t).first.flatMap({ Int($0) }) { d.basisFunctions = n }
            else if t.hasPrefix("Pseudopotential Parameters") || t.hasPrefix("ECP") && t.fastContains("pseudopotential") { d.usesECP = true }
        }
        if let n = d.basisName { d.libraryHasBasis = StandardBasisLibrary.knows(n) }
        do { _ = try parse(text) } catch { d.failure = (error as? MolIOError).map { "\($0)" } ?? "\(error)" }
        return d
    }

    /// "Standard basis: 6-31G(d) (6D, 7F)" → "6-31G(d)".
    static func standardBasisName(_ line: String) -> String? {
        let rest = line.dropFirst("Standard basis:".count).trimmingCharacters(in: .whitespaces)
        guard let first = rest.split(separator: " ").first else { return nil }
        return String(first)
    }

    struct Fail: Error, CustomStringConvertible { var description: String }

    // MARK: Parsing

    static func parse(_ text: String) throws -> GaussianLogOrbitals {
        let lines = splitLines(text)
        // Last MO coefficient block(s).
        var alphaStart: Int?, betaStart: Int?
        for (k, l) in lines.enumerated() {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t == "Molecular Orbital Coefficients:" || t == "Alpha Molecular Orbital Coefficients:" { alphaStart = k; betaStart = nil }
            else if t == "Beta Molecular Orbital Coefficients:" { betaStart = k }
        }
        guard let aStart = alphaStart else { throw Fail(description: "the log prints no MO coefficients (add pop=full to the route)") }

        // Geometry: last orientation table before the block (Standard preferred within the same step).
        var geomLine: Int?
        var k = aStart
        while k > 0 {
            k -= 1
            let t = lines[k].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("Standard orientation:") || t.hasPrefix("Input orientation:") || t.hasPrefix("Z-Matrix orientation:") {
                geomLine = k
                if t.hasPrefix("Standard") { break }
                // an Input orientation may be followed by its Standard orientation later; we scan backwards so the
                // first hit is the latest table, which is what the coefficients refer to.
                break
            }
        }
        guard let gl = geomLine else { throw Fail(description: "no orientation table before the MO coefficients") }
        var zs: [Int] = [], pos: [Vec3] = []
        var j = gl + 5
        while j < lines.count {
            let t = tokens(lines[j])
            if lines[j].fastContains("-----") { break }
            guard t.count >= 5, let z = Int(t[1]),
                  let x = Double(t[t.count - 3]), let y = Double(t[t.count - 2]), let w = Double(t[t.count - 1]) else { break }
            zs.append(z); pos.append(Vec3(x, y, w) * (1 / bohrToAngstrom))
            j += 1
        }
        guard !zs.isEmpty else { throw Fail(description: "empty orientation table") }

        // Electron counts and basis size (last values before the block).
        var nA: Int?, nB: Int?, nbfStated: Int?, pureD = true, pureF = true, basisName: String?
        var gfStart: Int?
        for i in 0..<aStart {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.fastContains("alpha electrons") && t.fastContains("beta electrons") {
                let tk = tokens(t)
                if tk.count >= 4 { nA = Int(tk[0]); nB = Int(tk[3]) }
            } else if t.fastContains("basis functions,"), let n = tokens(t).first.flatMap({ Int($0) }) {
                nbfStated = n
            } else if t.hasPrefix("Standard basis:") || t.hasPrefix("General basis read from cards") {
                if t.hasPrefix("Standard basis:") { basisName = standardBasisName(t) } else { basisName = nil }
                if t.fastContains("(6D") { pureD = false } else if t.fastContains("(5D") { pureD = true }
                if t.fastContains("10F)") { pureF = false } else if t.fastContains("7F)") { pureF = true }
            } else if t.hasPrefix("AO basis set in the form of general basis input") {
                gfStart = i
            }
        }

        // Basis shells per atom (gfinput) or from the library.
        var perAtom: [[RawShell]]
        var source: String
        if let g = gfStart {
            perAtom = try parseGeneralBasis(lines, from: g + 1, atomCount: zs.count)
            source = "gfinput"
        } else if let name = basisName, let lib = StandardBasisLibrary.shells(basis: name, atomicNumbers: zs) {
            perAtom = lib.map { $0.map { RawShell(type: $0.type, exponents: $0.exponents, coefficients: $0.coefficients, sp: $0.spCoefficients) } }
            source = "library:\(name)"
        } else if let name = basisName {
            throw Fail(description: "the log has no basis set printout (add gfinput to the route) and VibeView does not carry the \(name) basis for these elements")
        } else {
            throw Fail(description: "the log has no basis set printout: the basis was read from the input (gen), add gfinput to the route")
        }

        func build(pureD: Bool, pureF: Bool) -> BasisSet {
            var shells: [BasisSet.Shell] = []
            for (a, list) in perAtom.enumerated() {
                for s in list {
                    let l = s.l
                    let pure = l == 2 ? pureD : (l == 3 ? pureF : l >= 4)
                    shells.append(BasisSet.Shell(atomIndex: a, center: pos[a], angularMomentum: l, isSP: s.isSP, isPure: pure,
                                                 exponents: s.exponents, coefficients: s.coefficients, spCoefficients: s.isSP ? s.sp : nil))
                }
            }
            return BasisSet(shells: shells)
        }

        // Coefficient blocks.
        let alpha = try parseCoefficientBlock(lines, from: aStart + 1)
        let beta = try betaStart.map { try parseCoefficientBlock(lines, from: $0 + 1) }
        let nbf = alpha.rows
        if let b = beta, b.rows != nbf { throw Fail(description: "the beta coefficients have \(b.rows) rows, the alpha ones \(nbf)") }
        var basis = build(pureD: pureD, pureF: pureF)
        if basis.functionCount != nbf {
            // Labels decide when the header was not found or disagrees.
            let alternatives = [(pureD, pureF), (true, true), (false, false), (false, true), (true, false)]
            guard let alt = alternatives.first(where: { build(pureD: $0.0, pureF: $0.1).functionCount == nbf }) else {
                throw Fail(description: "the basis has \(basis.functionCount) functions but the log prints \(nbf) coefficient rows")
            }
            basis = build(pureD: alt.0, pureF: alt.1)
        }
        if let n = nbfStated, n != nbf { throw Fail(description: "the log states \(n) basis functions but prints \(nbf) coefficient rows") }
        // There are never more MOs than basis functions.
        if alpha.maxIndex > nbf || (beta?.maxIndex ?? 0) > nbf { throw Fail(description: "MO numbers beyond the \(nbf) basis functions") }

        // All orbital energies ("Alpha  occ. eigenvalues --" …), so orbitals without printed coefficients (pop=regular)
        // still sit at the right level; their number is the MO count (less than nbf after linear-dependency removal).
        let eig = orbitalEnergies(lines, before: aStart)
        let totalMOs = min(nbf, max(alpha.maxIndex, beta?.maxIndex ?? 0, eig.alpha.count, eig.beta.count))
        func set(_ b: CoefficientBlock, occupied: Int, energies: [Double]) -> MOCoefficients {
            let count = max(b.maxIndex, totalMOs)
            var c = [Double](repeating: 0, count: count * nbf)
            var e = [Double](repeating: 0, count: count)
            for (k, en) in energies.enumerated() where k < count { e[k] = en }
            for (mo, col) in b.columns { for mu in 0..<nbf { c[mo * nbf + mu] = col[mu] } }
            for (mo, en) in b.energies { e[mo] = en }
            return MOCoefficients(energies: e, coefficients: c, basisCount: nbf, occupiedCount: max(0, min(occupied, count)))
        }
        let occA = nA ?? alpha.occupiedGuess, occB = nB ?? (beta?.occupiedGuess ?? occA)
        let wf = Wavefunction(basis: basis, alpha: set(alpha, occupied: occA, energies: eig.alpha),
                              beta: beta.map { set($0, occupied: occB, energies: eig.beta) },
                              atomicNumbers: zs, nuclearPositions: pos, betaElectronCount: max(0, min(occB, nbf)))
        return GaussianLogOrbitals(wavefunction: wf, printedAlpha: alpha.columns.keys.sorted(),
                                   printedBeta: beta?.columns.keys.sorted() ?? [], basisSource: source, basisName: basisName)
    }

    /// The last run of "Alpha  occ. eigenvalues --" / "Alpha virt. eigenvalues --" (and Beta) lines before `end`.
    /// Fields are F10.5 and may touch ("-100.12345-20.12345"), so they are read 10 characters at a time.
    static func orbitalEnergies(_ lines: [Substring], before end: Int) -> (alpha: [Double], beta: [Double]) {
        var a: [Double] = [], b: [Double] = []
        var inRun = false
        for i in 0..<end {
            let l = lines[i]
            guard let r = l.fastRange(of: "eigenvalues --"), l.fastContains("occ.") || l.fastContains("virt.") else { inRun = false; continue }
            let isBeta = l.trimmingCharacters(in: .whitespaces).hasPrefix("Beta")
            if !inRun { a = []; b = [] ; inRun = true }
            var tail = Array(l[r.upperBound...])
            while let c = tail.last, c == " " || c == "\r" { tail.removeLast() }
            // F10.5 fields are right-aligned at the end of the line: read them from the right.
            var vals: [Double] = []
            var k = tail.count
            while k >= 10 {
                let f = String(tail[(k - 10)..<k]).trimmingCharacters(in: .whitespaces)
                guard let v = Double(f) else { break }
                vals.insert(v, at: 0)
                k -= 10
            }
            if vals.isEmpty || tail[0..<k].contains(where: { $0 != " " }) { vals = tokens(l[r.upperBound...]).compactMap { Double($0) } }
            if isBeta { b += vals } else { a += vals }
        }
        return (a, b)
    }

    struct RawShell {
        var type: String
        var exponents: [Double]
        var coefficients: [Double]
        var sp: [Double]?
        var isSP: Bool { type == "SP" || type == "L" }
        var l: Int {
            switch type {
            case "S": return 0
            case "P", "SP", "L": return 1
            case "D": return 2
            case "F": return 3
            case "G": return 4
            case "H": return 5
            case "I": return 6
            default: return -1
            }
        }
    }

    /// Gaussian general basis input as printed by gfinput: "  1 0" atom header, "S   3 1.00  0.0" shell lines,
    /// primitive lines, "****" after each atom. Ends at the first blank line.
    static func parseGeneralBasis(_ lines: [Substring], from start: Int, atomCount: Int) throws -> [[RawShell]] {
        var perAtom = [[RawShell]](repeating: [], count: atomCount)
        var atom = -1
        var i = start
        while i < lines.count {
            let t = tokens(lines[i])
            if t.isEmpty { break }
            if t[0] == "****" { atom = -1; i += 1; continue }
            if atom < 0 {
                guard let a = Int(t[0]), a >= 1, a <= atomCount else { break }
                atom = a - 1; i += 1; continue
            }
            let type = t[0].uppercased()
            // anything that is not a shell line ends the printout (no blank line / "****" before it)
            guard ["S", "P", "SP", "L", "D", "F", "G", "H", "I"].contains(type) else { break }
            guard t.count >= 2, let np = Int(t[1]), np >= 1, np <= 1000 else { throw Fail(description: "unreadable basis line \(i + 1): \(lines[i])") }
            var s = RawShell(type: type, exponents: [], coefficients: [], sp: type == "SP" ? [] : nil)
            guard s.l >= 0 else { throw Fail(description: "shell type \(type) is not supported") }
            let scale = t.count >= 3 ? (parseFortranDouble(t[2]) ?? 1) : 1
            for p in 0..<np {
                guard i + 1 + p < lines.count else { throw Fail(description: "basis set printout is cut off") }
                let pt = tokens(lines[i + 1 + p]).compactMap { parseFortranDouble($0) }
                guard pt.count >= 2 else { throw Fail(description: "unreadable primitive line \(i + 2 + p)") }
                s.exponents.append(pt[0] * scale * scale)
                s.coefficients.append(pt[1])
                if s.sp != nil { s.sp!.append(pt.count >= 3 ? pt[2] : 0) }
            }
            perAtom[atom].append(s)
            i += 1 + np
        }
        guard perAtom.contains(where: { !$0.isEmpty }) else { throw Fail(description: "empty basis set printout") }
        return perAtom
    }

    struct CoefficientBlock {
        var rows = 0
        /// 0-based MO index → coefficients (rows long).
        var columns: [Int: [Double]] = [:]
        var energies: [Int: Double] = [:]
        var occupiedFlags: [Int: Bool] = [:]
        var maxIndex: Int { (columns.keys.max() ?? -1) + 1 }
        var occupiedGuess: Int { occupiedFlags.filter { $0.value }.count }
    }

    /// Values of a fixed-width row: the last `n` fields of `width` characters (falls back to whitespace splitting).
    static func rowValues(_ line: Substring, count n: Int, width: Int = 10) -> [Double]? {
        var s = Substring(line)
        while let last = s.last, last == " " || last == "\t" || last == "\r" { s = s.dropLast() }
        let tk = tokens(s)
        if tk.count >= n, case let vals = tk.suffix(n).compactMap({ Double($0) }), vals.count == n { return vals }
        guard s.count >= n * width else { return nil }
        let chars = Array(s.suffix(n * width))
        var out: [Double] = []
        for c in 0..<n {
            guard let v = Double(String(chars[(c * width)..<((c + 1) * width)]).trimmingCharacters(in: .whitespaces)) else { return nil }
            out.append(v)
        }
        return out
    }

    /// Groups of up to 5 columns: orbital numbers, symmetry/occupation labels, "Eigenvalues --", one row per function.
    static func parseCoefficientBlock(_ lines: [Substring], from start: Int) throws -> CoefficientBlock {
        var b = CoefficientBlock()
        var i = start
        while i < lines.count {
            try ReadProgress.report(i - start, of: lines.count - start)
            let t = tokens(lines[i])
            // Header: only integers.
            guard !t.isEmpty, t.allSatisfy({ Int($0) != nil }) else { break }
            let idx = t.compactMap { Int($0) }.map { $0 - 1 }
            // MO numbers start at 1; a damaged header ("0", "-1", a huge number) would index outside the block.
            guard idx.allSatisfy({ $0 >= 0 && $0 < 1_000_000 }) else { throw Fail(description: "bad MO number in a coefficient header") }
            let n = idx.count
            i += 1
            // Optional symmetry / occupation line(s) until "Eigenvalues --".
            var occLine: Substring?
            while i < lines.count, !lines[i].fastContains("Eigenvalues --") {
                if occLine == nil { occLine = lines[i] }
                i += 1
                if i - start > 1_000_000 { break }
            }
            guard i < lines.count else { throw Fail(description: "MO coefficient block is cut off") }
            let eline = lines[i]
            let eTail = eline[eline.fastRange(of: "Eigenvalues --")!.upperBound...]
            let ev = tokens(eTail).compactMap { Double($0) }
            let evals = ev.count == n ? ev : (rowValues(eTail, count: n) ?? [])
            if let o = occLine {
                // "(A1)--O   (B2)--V" or "O  O  V"
                let marks = tokens(o).map { $0.hasSuffix("O") }
                if marks.count == n { for (c, m) in zip(idx, marks) { b.occupiedFlags[c] = m } }
            }
            i += 1
            var cols = [[Double]](repeating: [], count: n)
            var rows = 0
            while i < lines.count {
                let l = lines[i]
                let lt = tokens(l)
                guard let first = lt.first, Int(first) != nil, lt.count > n, !lt.allSatisfy({ Int($0) != nil }) else { break }
                guard let v = rowValues(l, count: n) else { break }
                for c in 0..<n { cols[c].append(v[c]) }
                rows += 1
                i += 1
            }
            guard rows > 0 else { throw Fail(description: "MO coefficient group without rows") }
            if b.rows == 0 { b.rows = rows } else if b.rows != rows { throw Fail(description: "MO coefficient groups disagree on the number of rows") }
            for c in 0..<n {
                b.columns[idx[c]] = cols[c]
                if c < evals.count { b.energies[idx[c]] = evals[c] }
            }
        }
        guard b.rows > 0 else { throw Fail(description: "empty MO coefficient block") }
        return b
    }
}
