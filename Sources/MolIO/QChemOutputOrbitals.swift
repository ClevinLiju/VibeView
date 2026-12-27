import Foundation
import MolCore
import MolSIMD

/// The orbitals of a Q-Chem output, turned into a `Wavefunction`, from what the job printed:
///
/// 1. `MOLDEN_FORMAT TRUE` with `PRINT_ORBITALS`: a Molden file at the end of the output (all digits, basis included;
///    without `PRINT_ORBITALS` it holds only the atoms). Q-Chem's
///    contraction coefficients multiply normalized primitives; `MoldenFile` finds that out by itself.
/// 2. `SCF_FINAL_PRINT 2` (or more): "Final Alpha MO Coefficients", 7 decimals, rows without labels.
/// 3. `PRINT_ORBITALS TRUE` (or a number of virtual orbitals): "… MOLECULAR ORBITAL COEFFICIENTS", 5 decimals, rows
///    "  17  O 1   d 3   …".
///
/// 2 and 3 need the basis set: printed with `PRINT_GENERAL_BASIS TRUE`, written in the input ($basis), or one of
/// `StandardBasisLibrary`. Function order (checked on real outputs of Q-Chem 5 and 6 by the orthonormality of the
/// orbitals): s; px, py, pz; pure functions m = −l … +l ("d 1" … "d 5"); Cartesian ones xx, xy, yy, xz, yz, zz, each
/// normalized. Their signs are the standard ones.
public struct QChemOutputOrbitals: Sendable {
    public enum Source: String, Sendable { case molden, finalPrint, printed }
    public var wavefunction: Wavefunction
    public var source: Source
    /// "printed", "input" or "library:<name>" ("molden" when the basis comes with the Molden section).
    public var basisSource: String

    public struct Diagnosis: Sendable, Equatable {
        public var hasCoefficients = false
        public var hasMolden = false
        public var failure: String?
    }

    struct Fail: Error, CustomStringConvertible { var description: String }

    private static let moldenMark = "[Molden Format]"
    private static let printedMark = "MOLECULAR ORBITAL COEFFICIENTS"
    private static let finalMark = "Final Alpha MO Coefficients"

    /// Cheap test: does the text print orbitals in one of the three forms?
    public static func hasOrbitals(_ text: String) -> Bool {
        text.fastContains(moldenMark) || text.fastContains(printedMark) || text.fastContains(finalMark)
    }

    public static func read(_ text: String) -> QChemOutputOrbitals? {
        guard hasOrbitals(text) else { return nil }
        return try? parse(text)
    }

    public static func diagnose(_ text: String) -> Diagnosis {
        var d = Diagnosis()
        d.hasMolden = text.fastContains(moldenMark)
        d.hasCoefficients = text.fastContains(printedMark) || text.fastContains(finalMark)
        if d.hasMolden || d.hasCoefficients {
            do { _ = try parse(text) } catch { d.failure = "\(error)" }
        }
        return d
    }

    // MARK: finding the orbitals

    private struct Candidate { var job: Int; var source: Source; var line: Int }

    public static func parse(_ text: String) throws -> QChemOutputOrbitals {
        let lines = splitLines(text)
        // Every geometry table starts a new calculation: orbitals belong to the last table before them.
        var tables: [Int] = [], candidates: [Candidate] = []
        for (k, l) in lines.enumerated() {
            if l.fastContains("Standard Nuclear Orientation") { tables.append(k) }
            else if l.fastContains(moldenMark) { candidates.append(Candidate(job: tables.count, source: .molden, line: k)) }
            else if l.fastContains(finalMark) { candidates.append(Candidate(job: tables.count, source: .finalPrint, line: k)) }
            else if l.fastContains(printedMark), !trimBlanks(l).hasPrefix("BETA") {
                candidates.append(Candidate(job: tables.count, source: .printed, line: k))
            }
        }
        guard !candidates.isEmpty else { throw Fail(description: "the output prints no MO coefficients") }
        // The last geometry wins; for the same one the most precise form, and the last of its kind.
        func rank(_ s: Source) -> Int { s == .molden ? 2 : s == .finalPrint ? 1 : 0 }
        candidates.sort { a, b in
            if a.job != b.job { return a.job > b.job }
            if a.source != b.source { return rank(a.source) > rank(b.source) }
            return a.line > b.line
        }
        // The structure on the screen is the last table's, so orbitals of an earlier geometry would be out of place.
        guard let last = tables.last else { throw Fail(description: "the output has no “Standard Nuclear Orientation” table") }
        let shown = try geometry(lines, table: last)
        var firstError: Error?
        for c in candidates {
            do {
                guard c.job > 0 else { throw Fail(description: "no geometry before the MO coefficients") }
                let mine = try geometry(lines, table: tables[c.job - 1])
                guard mine.zs == shown.zs, zip(mine.bohr, shown.bohr).allSatisfy({ simd_length($0 - $1) < 0.01 }) else {
                    throw Fail(description: "the printed orbitals belong to an earlier geometry, not to the last one")
                }
                let job = JobInfo(lines, from: tables[c.job - 1], to: c.line, next: c.job < tables.count ? tables[c.job] : lines.count)
                switch c.source {
                case .molden: return try fromMolden(lines, at: c.line, geometry: mine, job: job)
                case .finalPrint, .printed: return try fromCoefficients(lines, at: c.line, source: c.source, geometry: mine, job: job)
                }
            } catch { if firstError == nil { firstError = error } }
        }
        throw firstError ?? Fail(description: "the MO coefficients could not be read")
    }

    private struct Geometry { var zs: [Int]; var bohr: [Vec3] }

    /// "    1      N      -0.0000000000     0.0000000000     0.3240267236"
    private static func geometry(_ lines: [Substring], table: Int) throws -> Geometry {
        var g = Geometry(zs: [], bohr: [])
        var i = table + 1
        while i < lines.count, i < table + 4, !lines[i].fastContains("-----") { i += 1 }
        i += 1
        while i < lines.count {
            let t = tokens(lines[i])
            guard t.count >= 5, Int(t[0]) != nil, let x = parseFortranDouble(t[2]), let y = parseFortranDouble(t[3]),
                  let z = parseFortranDouble(t[4]) else { break }
            g.zs.append(IOElements.atomicNumber(label: String(t[1])) ?? 0)
            g.bohr.append(Vec3(x, y, z) * (1 / bohrToAngstrom))
            i += 1
        }
        guard !g.zs.isEmpty else { throw Fail(description: "empty coordinate table (line \(table + 1))") }
        return g
    }

    /// What the job says between its geometry and its orbitals; `next` is where the following geometry begins.
    private struct JobInfo {
        var alpha: Int?, beta: Int?, functions: Int?, basisName: String?
        /// Orbital energies: the last "Orbital Energies (a.u.)" list before the orbitals, else the first after them
        /// (`SCF_FINAL_PRINT` prints the orbitals before the list), else the "MO Eigenvalues" of the final print.
        var alphaEnergies: [Double] = [], betaEnergies: [Double] = []

        init(_ lines: [Substring], from: Int, to: Int, next: Int) {
            var energyLine: Int?, finalAlpha: Int?, finalBeta: Int?
            for i in from..<to {
                let l = lines[i]
                if l.fastContains("alpha and"), l.fastContains("beta electrons") {
                    let n = tokens(l).compactMap { Int($0) }
                    if n.count >= 2 { alpha = n[0]; beta = n[1] }
                } else if l.fastContains("Requested basis set is") {
                    basisName = tokens(l).last.map(String.init)
                } else if l.fastContains("shells and"), l.fastContains("basis functions") {
                    let n = tokens(l).compactMap { Int($0) }
                    if n.count >= 2 { functions = n[1] }
                } else if l.fastContains("Orbital Energies (a.u.)") { energyLine = i
                } else if l.fastContains("Final Alpha MO Eigenvalues") { finalAlpha = i
                } else if l.fastContains("Final Beta MO Eigenvalues") { finalBeta = i }
            }
            var end = to
            if energyLine == nil {
                end = next
                energyLine = (to..<next).first { lines[$0].fastContains("Orbital Energies (a.u.)") }
            }
            if let e = energyLine {
                let o = QChemOutput.orbitalEnergies(lines, from: e + 1, end: end)
                alphaEnergies = o.alpha.map(\.energy); betaEnergies = o.beta.map(\.energy)
            }
            // Seven decimals, written like a coefficient block of one row.
            func eigenvalues(_ line: Int?) -> [Double]? {
                guard let line, let b = try? QChemOutputOrbitals.block(lines, from: line + 1), !b.columns.isEmpty else { return nil }
                let e = (0..<b.columns.count).compactMap { b.columns[$0]?.first }
                return e.count == b.columns.count ? e : nil
            }
            if let e = eigenvalues(finalAlpha), e.count >= alphaEnergies.count { alphaEnergies = e }
            if let e = eigenvalues(finalBeta), e.count >= betaEnergies.count { betaEnergies = e }
        }
    }

    /// Energies for the orbitals with coefficients (the job's own list has more digits than the block) and, after
    /// them, for the orbitals without: those stay in the list and are marked as not printed.
    private static func complete(_ set: MOCoefficients, energies list: [Double], occupied: Int?) -> MOCoefficients {
        var out = set
        let n = set.basisCount
        for (k, e) in list.enumerated() {
            if k < out.energies.count { if abs(out.energies[k] - e) < 0.0011 { out.energies[k] = e } }
            else if k < n { out.energies.append(e) }
        }
        out.coefficients += [Double](repeating: 0, count: (out.energies.count - set.energies.count) * n)
        if let o = occupied, o <= out.energies.count { out.occupiedCount = o }
        return out
    }

    // MARK: Molden section

    private static func fromMolden(_ lines: [Substring], at start: Int, geometry g: Geometry, job: JobInfo) throws -> QChemOutputOrbitals {
        var end = start + 1
        while end < lines.count, !lines[end].hasPrefix("=====") { end += 1 }
        let m: MoldenFile
        do { m = try MoldenFile.parse(lines[start..<end].joined(separator: "\n")) } catch {
            throw Fail(description: "its Molden section is damaged (\((error as? LocalizedError)?.errorDescription ?? "\(error)"))")
        }
        guard var wf = m.wavefunction else { throw Fail(description: "its Molden section holds only the atoms") }
        guard wf.atomicNumbers == g.zs, zip(wf.nuclearPositions, g.bohr).allSatisfy({ simd_length($0 - $1) < 0.01 }) else {
            throw Fail(description: "its Molden section describes other atoms than the last geometry")
        }
        // Occup= is 1 for every occupied orbital, also for the doubly occupied ones of a restricted calculation.
        wf.beta = wf.beta.map { complete($0, energies: job.betaEnergies, occupied: job.beta) }
        wf.alpha = complete(wf.alpha, energies: job.alphaEnergies, occupied: job.alpha)
        wf.betaElectronCount = job.beta ?? wf.beta?.occupiedCount ?? wf.alpha.occupiedCount
        return QChemOutputOrbitals(wavefunction: wf, source: .molden, basisSource: "molden")
    }

    // MARK: printed coefficients

    struct Label: Equatable {
        var element: String
        /// "s", "px", "d3", "dxy"; empty in the unlabelled print.
        var function: String
    }

    struct Block {
        var labels: [Label] = []
        var columns: [Int: [Double]] = [:]
        var energies: [Int: Double] = [:]
        var end = 0
    }

    /// "  17  O 1   d 3   -0.00000 …" → its label and values; "    1       0.5753600 …" (no label) as well.
    static func row(_ line: Substring, count n: Int) -> (label: Label, values: [Double])? {
        let t = tokens(line)
        guard let first = t.first, Int(first) != nil, let v = t.firstIndex(where: { $0.contains(".") }), v >= 1,
              let values = OrcaOutputOrbitals.fixedDecimalValues(line[t[v].startIndex...], count: n) else { return nil }
        guard v >= 2 else { return (Label(element: "", function: ""), values) }
        // "Cl 12 px", "C 1 d 3", "N s", and "C100" should the atom's number touch the element
        let element = String(t[1].prefix { $0.isLetter }).lowercased()
        guard !element.isEmpty, v >= 3, let k = t[2..<v].firstIndex(where: { $0.first?.isLetter == true }) else { return nil }
        return (Label(element: element, function: t[k..<v].joined().lowercased()), values)
    }

    /// Groups of up to 6 columns: orbital numbers, "eigenvalues:", one row per function.
    static func block(_ lines: [Substring], from start: Int) throws -> Block {
        var b = Block()
        var i = start
        while i < lines.count, trimBlanks(lines[i]).isEmpty { i += 1 }
        while i + 1 < lines.count {
            try ReadProgress.report(i - start, of: lines.count - start)
            let t = tokens(lines[i])
            let idx = t.compactMap { Int($0) }
            guard !t.isEmpty, idx.count == t.count, idx.allSatisfy({ $0 >= 1 && $0 < 1_000_000 }) else { break }
            let n = idx.count
            i += 1
            if let r = lines[i].fastRange(of: "eigenvalues:") {
                if let e = OrcaOutputOrbitals.fixedDecimalValues(lines[i][r.upperBound...], count: n) {
                    for c in 0..<n { b.energies[idx[c] - 1] = e[c] }
                }
                i += 1
            }
            var labels: [Label] = []
            var cols = [[Double]](repeating: [], count: n)
            while i < lines.count, let r = row(lines[i], count: n) {
                labels.append(r.label)
                for c in 0..<n { cols[c].append(r.values[c]) }
                i += 1
            }
            if b.labels.isEmpty { b.labels = labels }
            guard !labels.isEmpty, labels == b.labels else {
                throw Fail(description: "the coefficients of orbitals \(idx[0])–\(idx[n - 1]) stop after \(labels.count) of \(b.labels.count) rows (line \(i + 1))")
            }
            for c in 0..<n { b.columns[idx[c] - 1] = cols[c] }
        }
        guard !b.labels.isEmpty else { throw Fail(description: "empty MO coefficient block (line \(start + 1))") }
        b.end = i
        return b
    }

    private static func fromCoefficients(_ lines: [Substring], at start: Int, source: Source, geometry g: Geometry,
                                         job: JobInfo) throws -> QChemOutputOrbitals {
        let alpha = try block(lines, from: start + 1)
        var beta: Block?
        var k = alpha.end
        while k < lines.count, trimBlanks(lines[k]).isEmpty { k += 1 }
        if k < lines.count {
            let t = trimBlanks(lines[k])
            if (t.hasPrefix("BETA") && t.fastContains(printedMark)) || t.hasPrefix("Final Beta MO Coefficients") {
                beta = try block(lines, from: k + 1)
            }
        }
        let nbf = alpha.labels.count
        if let n = job.functions, n != nbf {
            throw Fail(description: "the output states \(n) basis functions but prints \(nbf) coefficient rows")
        }
        if let b = beta, b.labels.count != nbf { throw Fail(description: "the beta coefficients have \(b.labels.count) rows, the alpha ones \(nbf)") }

        let (perAtom, basisSource) = try rawBasis(lines, before: start, zs: g.zs, name: job.basisName)
        let basis = try makeBasis(perAtom, geometry: g, labels: alpha.labels)
        // Row → function of the BasisSet order.
        var target: [Int] = []
        target.reserveCapacity(nbf)
        for (s, off) in basis.shellOffsets.enumerated() {
            let shell = basis.shells[s]
            let rows = alpha.labels[target.count..<(target.count + shell.functionCount)]
            for p in try order(shell, labels: Array(rows), element: IOElements.symbol(g.zs[shell.atomIndex]).lowercased()) { target.append(off + p) }
        }
        func set(_ b: Block, energies: [Double], occupied: Int?) throws -> MOCoefficients {
            let count = (b.columns.keys.max() ?? -1) + 1
            // There are never more MOs than basis functions.
            guard count <= nbf else { throw Fail(description: "MO numbers beyond the \(nbf) basis functions") }
            var c = [Double](repeating: 0, count: count * nbf), e = [Double](repeating: 0, count: count)
            for (mo, col) in b.columns { for r in 0..<nbf { c[mo * nbf + target[r]] = col[r] } }
            for mo in 0..<count { e[mo] = b.energies[mo] ?? (mo < energies.count ? energies[mo] : 0) }
            return complete(MOCoefficients(energies: e, coefficients: c, basisCount: nbf, occupiedCount: 0), energies: energies, occupied: occupied)
        }
        let nuclear = g.zs.reduce(0, +)
        let a = try set(alpha, energies: job.alphaEnergies, occupied: job.alpha ?? (nuclear + 1) / 2)
        let b = try beta.map { try set($0, energies: job.betaEnergies, occupied: job.beta ?? nuclear / 2) }
        let wf = Wavefunction(basis: basis, alpha: a, beta: b, atomicNumbers: g.zs, nuclearPositions: g.bohr,
                              betaElectronCount: job.beta ?? b?.occupiedCount ?? a.occupiedCount)
        return QChemOutputOrbitals(wavefunction: wf, source: source, basisSource: basisSource)
    }

    // MARK: basis set

    typealias RawShell = GaussianLogOrbitals.RawShell

    /// Shells per atom: the printed basis, else the $basis section of the input, else the library.
    private static func rawBasis(_ lines: [Substring], before end: Int, zs: [Int], name: String?) throws -> ([[RawShell]], String) {
        var printed: Int?, input: Int?
        for i in 0..<end {
            if lines[i].fastContains("Basis set in general basis input format") { printed = i }
            else if trimBlanks(lines[i]).lowercased() == "$basis", printed.map({ i - $0 > 3 }) ?? true { input = i }
        }
        if let p = printed, let start = (p..<min(p + 4, end)).first(where: { trimBlanks(lines[$0]).lowercased() == "$basis" }) {
            return (try generalBasis(lines, from: start + 1, zs: zs), "printed")
        }
        let general = name.map { ["non-standard", "nonstandard", "general", "gen", "mixed", "user-defined"].contains($0.lowercased()) } ?? true
        if !general, let n = name {
            if let s = library(n, zs) { return (s, "library:\(n)") }
            throw Fail(description: "the output does not print the basis set, and VibeView does not carry \(n) for these elements (PRINT_GENERAL_BASIS TRUE prints it)")
        }
        if let i = input { return (try generalBasis(lines, from: i + 1, zs: zs), "input") }
        throw Fail(description: "the output does not print the basis set (PRINT_GENERAL_BASIS TRUE prints it)")
    }

    private static func library(_ name: String, _ zs: [Int]) -> [[RawShell]]? {
        StandardBasisLibrary.shells(basis: name, atomicNumbers: zs)?.map {
            $0.map { RawShell(type: $0.type, exponents: $0.exponents, coefficients: $0.coefficients, sp: $0.spCoefficients) }
        }
    }

    /// "$basis" body: "C    0" (element) or "C    3" (atom 3), then shells "S   6   1.000000" with their primitives or
    /// a basis set name, "****" after each. The printout has one entry per atom, in the order of the atoms.
    static func generalBasis(_ lines: [Substring], from start: Int, zs: [Int]) throws -> [[RawShell]] {
        var entries: [(z: Int, atom: Int, shells: [RawShell])] = []
        var i = start, open = false
        while i < lines.count {
            let t = tokens(lines[i])
            i += 1
            if t.isEmpty || t[0].hasPrefix("!") { continue }
            if t[0].lowercased() == "$end" { break }
            if t[0] == "****" { open = false; continue }
            if !open {
                guard let z = IOElements.atomicNumber(label: String(t[0])) else { throw Fail(description: "unreadable basis set entry (line \(i))") }
                entries.append((z, t.count >= 2 ? Int(t[1]) ?? 0 : 0, []))
                open = true
                continue
            }
            let e = entries.count - 1
            let type = t[0].uppercased()
            guard ["S", "P", "SP", "L", "D", "F", "G", "H", "I"].contains(type), t.count >= 2, let np = Int(t[1]), np >= 1, np <= 1000 else {
                // BASIS MIXED: the name of a basis set in place of the shells
                let name = trimBlanks(lines[i - 1])
                guard let s = library(String(name), [entries[e].z]) else { throw Fail(description: "VibeView does not carry the \(name) basis for \(IOElements.symbol(entries[e].z))") }
                entries[e].shells += s[0]
                continue
            }
            var s = RawShell(type: type, exponents: [], coefficients: [], sp: type == "SP" || type == "L" ? [] : nil)
            let scale = t.count >= 3 ? (parseFortranDouble(t[2]) ?? 1) : 1
            for _ in 0..<np {
                guard i < lines.count, case let p = tokens(lines[i]).compactMap({ parseFortranDouble($0) }), p.count >= (s.isSP ? 3 : 2), p[0] > 0 else {
                    throw Fail(description: "unreadable primitive (line \(i + 1))")
                }
                s.exponents.append(p[0] * scale * scale)
                s.coefficients.append(p[1])
                if s.sp != nil { s.sp!.append(p[2]) }
                i += 1
            }
            entries[e].shells.append(s)
        }
        guard !entries.isEmpty else { throw Fail(description: "empty basis set section") }
        if entries.count == zs.count, entries.map(\.z) == zs, entries.allSatisfy({ $0.atom == 0 }) { return entries.map(\.shells) }
        return try zs.enumerated().map { a, z in
            guard let e = entries.first(where: { $0.atom == a + 1 && $0.z == z }) ?? entries.first(where: { $0.atom == 0 && $0.z == z }) else {
                throw Fail(description: "the basis set section has nothing for atom \(a + 1) (\(IOElements.symbol(z)))")
            }
            return e.shells
        }
    }

    /// Contracted functions of norm 1, pure or Cartesian as the rows' labels say, else as the number of rows allows.
    private static func makeBasis(_ perAtom: [[RawShell]], geometry g: Geometry, labels: [Label]) throws -> BasisSet {
        func build(_ pure: (Int) -> Bool) -> BasisSet {
            var shells: [BasisSet.Shell] = []
            for (a, list) in perAtom.enumerated() {
                for s in list {
                    func contraction(_ l: Int, _ c: [Double]) -> [Double] {
                        OrcaOutputOrbitals.normalizedContraction(OrcaOutputOrbitals.Shell(l: l, exps: s.exponents, coefs: c))
                    }
                    shells.append(BasisSet.Shell(atomIndex: a, center: g.bohr[a], angularMomentum: s.l, isSP: s.isSP,
                                                 isPure: s.l >= 2 && pure(s.l), exponents: s.exponents,
                                                 coefficients: contraction(s.isSP ? 0 : s.l, s.coefficients),
                                                 spCoefficients: s.isSP ? contraction(1, s.sp ?? []) : nil))
                }
            }
            return BasisSet(shells: shells)
        }
        let n = labels.count
        if labels[0].function.isEmpty {
            // PURECART is one digit per l; the usual cases first (6-31G* has Cartesian d and pure f functions).
            for bits in [0, 1, 15, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14] {
                let b = build { l in bits & (1 << (l - 2)) == 0 }
                if b.functionCount == n { return b }
            }
            throw Fail(description: "the basis set has \(build { _ in true }.functionCount) functions but the output prints \(n) coefficient rows")
        }
        let names = Array("spdfghi")
        let cartesian = Set(labels.compactMap { l -> Int? in
            guard let f = l.function.first, let k = names.firstIndex(of: f), k >= 2, !l.function.contains(where: { $0.isNumber }) else { return nil }
            return k
        })
        let b = build { !cartesian.contains($0) }
        guard b.functionCount == n else { throw Fail(description: "the basis set has \(b.functionCount) functions but the output prints \(n) coefficient rows") }
        return b
    }

    /// Position in the `BasisSet` order of each printed row of a shell.
    static func order(_ s: BasisSet.Shell, labels: [Label], element: String) throws -> [Int] {
        let l = s.angularMomentum
        let labelled = !(labels.first?.function.isEmpty ?? true)
        if labelled, let wrong = labels.first(where: { $0.element != element }) {
            throw Fail(description: "coefficient rows of \(wrong.element.capitalized) where the basis set has functions of \(element.capitalized) (atom \(s.atomIndex + 1))")
        }
        func fail(_ x: String) -> Fail { Fail(description: "a coefficient row is \(x) where the basis set has another function (atom \(s.atomIndex + 1))") }
        if s.isSP || l < 2 {
            let names = s.isSP ? ["s", "px", "py", "pz"] : l == 0 ? ["s"] : ["px", "py", "pz"]
            if labelled, labels.map(\.function) != names { throw fail(labels.map(\.function).joined(separator: " ")) }
            return Array(0..<names.count)
        }
        let letter = Array("spdfghi")[l]
        if s.isPure {
            let pure = BasisSet.pureOrder(l)
            return try (0..<(2 * l + 1)).map { r in
                if labelled, labels[r].function != "\(letter)\(r + 1)" { throw fail(labels[r].function) }
                return pure.firstIndex(of: r - l)!
            }
        }
        let cart = BasisSet.cartesianOrder(l)
        var printed: [(Int, Int, Int)] = []
        for z in 0...l { for y in 0...(l - z) { printed.append((l - z - y, y, z)) } }
        return try printed.enumerated().map { r, p in
            var q = p
            if labelled {
                let f = labels[r].function
                guard f.first == letter, f.count == l + 1, f.dropFirst().allSatisfy({ "xyz".contains($0) }) else { throw fail(f) }
                q = (f.filter { $0 == "x" }.count, f.filter { $0 == "y" }.count, f.filter { $0 == "z" }.count)
            }
            return cart.firstIndex { $0 == q }!
        }
    }
}
