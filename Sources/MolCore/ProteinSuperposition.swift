import Foundation
import MolSIMD

// Superposition of two proteins by sequence: a global alignment (Needleman–Wunsch with affine gaps, Gotoh 1982; BLOSUM62, gap opening 10 and
// extension 0.5, gaps at the ends free, as EMBOSS needle does), then a Kabsch fit of the Cα atoms of the aligned residues. Pairs that lie
// apart after the fit (a moved domain, a loop) are left out step by step: the worst tenth of the pairs, or half of those beyond 2 Å if
// those are fewer, until all remaining ones are within 2 Å (the scheme of UCSF Chimera's MatchMaker, Meng et al., BMC Bioinformatics 2006, 7, 339).

/// One chain: one-letter codes, and the position of each residue's Cα.
public struct ProteinChain: Sendable {
    public var id: String
    public var letters: [Character]
    public var ca: [Vec3]
    public init(id: String, letters: [Character], ca: [Vec3]) { self.id = id; self.letters = letters; self.ca = ca }
}

public struct ProteinFit: Sendable {
    public var rotation: simd_double3x3
    public var translation: Vec3
    /// Å over the `matched` Cα pairs that were kept.
    public var rmsd: Double
    public var matched: Int
    /// Aligned residue pairs, and the RMSD over all of them.
    public var aligned: Int
    public var alignedRMSD: Double
    /// Percent of the aligned pairs with the same residue.
    public var identity: Double
    public var movingChain: String
    public var targetChain: String
    public func apply(_ p: Vec3) -> Vec3 { rotation * p + translation }
}

public enum ProteinSuperposition {
    /// BLOSUM62 (Henikoff & Henikoff, PNAS 1992, 89, 10915), in the order of `alphabet`.
    static let alphabet = Array("ARNDCQEGHILKMFPSTWYVBZX")
    static let blosum62: [[Int32]] = """
     4 -1 -2 -2  0 -1 -1  0 -2 -1 -1 -1 -1 -2 -1  1  0 -3 -2  0 -2 -1  0
    -1  5  0 -2 -3  1  0 -2  0 -3 -2  2 -1 -3 -2 -1 -1 -3 -2 -3 -1  0 -1
    -2  0  6  1 -3  0  0  0  1 -3 -3  0 -2 -3 -2  1  0 -4 -2 -3  3  0 -1
    -2 -2  1  6 -3  0  2 -1 -1 -3 -4 -1 -3 -3 -1  0 -1 -4 -3 -3  4  1 -1
     0 -3 -3 -3  9 -3 -4 -3 -3 -1 -1 -3 -1 -2 -3 -1 -1 -2 -2 -1 -3 -3 -2
    -1  1  0  0 -3  5  2 -2  0 -3 -2  1  0 -3 -1  0 -1 -2 -1 -2  0  3 -1
    -1  0  0  2 -4  2  5 -2  0 -3 -3  1 -2 -3 -1  0 -1 -3 -2 -2  1  4 -1
     0 -2  0 -1 -3 -2 -2  6 -2 -4 -4 -2 -3 -3 -2  0 -2 -2 -3 -3 -1 -2 -1
    -2  0  1 -1 -3  0  0 -2  8 -3 -3 -1 -2 -1 -2 -1 -2 -2  2 -3  0  0 -1
    -1 -3 -3 -3 -1 -3 -3 -4 -3  4  2 -3  1  0 -3 -2 -1 -3 -1  3 -3 -3 -1
    -1 -2 -3 -4 -1 -2 -3 -4 -3  2  4 -2  2  0 -3 -2 -1 -2 -1  1 -4 -3 -1
    -1  2  0 -1 -3  1  1 -2 -1 -3 -2  5 -1 -3 -1  0 -1 -3 -2 -2  0  1 -1
    -1 -1 -2 -3 -1  0 -2 -3 -2  1  2 -1  5  0 -2 -1 -1 -1 -1  1 -3 -1 -1
    -2 -3 -3 -3 -2 -3 -3 -3 -1  0  0 -3  0  6 -4 -2 -2  1  3 -1 -3 -3 -1
    -1 -2 -2 -1 -3 -1 -1 -2 -2 -3 -3 -1 -2 -4  7 -1 -1 -4 -3 -2 -2 -1 -2
     1 -1  1  0 -1  0  0  0 -1 -2 -2  0 -1 -2 -1  4  1 -3 -2 -2  0  0  0
     0 -1  0 -1 -1 -1 -1 -2 -2 -1 -1 -1 -1 -2 -1  1  5 -2 -2  0 -1 -1  0
    -3 -3 -4 -4 -2 -2 -3 -2 -2 -3 -2 -3 -1  1 -4 -3 -2 11  2 -3 -4 -3 -2
    -2 -2 -2 -3 -2 -1 -2 -3  2 -1 -1 -2 -1  3 -3 -2 -2  2  7 -1 -3 -2 -1
     0 -3 -3 -3 -1 -2 -2 -3 -3  3  1 -2  1 -1 -2 -2  0 -3 -1  4 -3 -2 -1
    -2 -1  3  4 -3  0  1 -1  0 -3 -4  0 -3 -3 -2  0 -1 -4 -3 -3  4  1 -1
    -1  0  0  1 -3  3  4 -2  0 -3 -3  1 -1 -3 -1  0 -1 -3 -2 -2  1  4 -1
     0 -1 -1 -1 -2 -1 -1 -1 -1 -1 -1 -1 -1 -1 -2  0  0 -2 -1 -1 -1 -1 -1
    """.split(whereSeparator: \.isNewline).map { $0.split(separator: " ").map { Int32($0)! } }
    private static let column: [Character: Int] = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })

    /// Score of two one-letter codes; unknown ones (and U, O) count as X.
    public static func score(_ a: Character, _ b: Character) -> Int { Int(blosum62[column[a] ?? 22][column[b] ?? 22]) }

    /// Longest table of an alignment (one byte per cell).
    static let cellLimit = 60_000_000

    /// Aligned positions of two sequences and the alignment's score; nil when they are too long or `cancelled`.
    public static func align(_ a: [Character], _ b: [Character], cancelled: () -> Bool = { false }) -> (pairs: [(Int, Int)], score: Double)? {
        let n = a.count, m = b.count, w = m + 1
        guard n > 0, m > 0 else { return ([], 0) }
        guard n * m <= cellLimit else { return nil }
        // Scores are doubled, so that the extension of 0.5 is a whole number. Three states: 0 match, 1 gap in b, 2 gap in a.
        let open: Int32 = 20, extend: Int32 = 1, low = Int32.min / 2
        let x = a.map { column[$0] ?? 22 }, y = b.map { column[$0] ?? 22 }
        var trace = [UInt8](repeating: 0, count: (n + 1) * w)   // bits 0–1: state before the match; 2–3: before the gap in b; 4–5: before the gap in a
        var M = [Int32](repeating: low, count: w), X = M, Y = M
        M[0] = 0
        for j in 1..<w { Y[j] = 0; trace[j] = j == 1 ? 0 : 2 << 4 }
        func top(_ p: Int32, _ q: Int32, _ r: Int32) -> (Int32, UInt8) { p >= q && p >= r ? (p, 0) : q >= r ? (q, 1) : (r, 2) }
        for i in 1...n {
            if i % 64 == 0, cancelled() { return nil }
            var M1 = [Int32](repeating: low, count: w), X1 = M1, Y1 = M1
            X1[0] = 0; trace[i * w] = (i == 1 ? 0 : 1) << 2
            let row = blosum62[x[i - 1]]
            for j in 1..<w {
                let (d, from) = top(M[j - 1], X[j - 1], Y[j - 1])
                M1[j] = d + 2 * row[y[j - 1]]
                let freeB = j == m, freeA = i == n   // gaps beyond an end cost nothing
                let (g, gf) = top(M[j] - (freeB ? 0 : open), X[j] - (freeB ? 0 : extend), Y[j] - (freeB ? 0 : open))
                let (h, hf) = top(M1[j - 1] - (freeA ? 0 : open), X1[j - 1] - (freeA ? 0 : open), Y1[j - 1] - (freeA ? 0 : extend))
                X1[j] = g; Y1[j] = h
                trace[i * w + j] = from | gf << 2 | hf << 4
            }
            (M, X, Y) = (M1, X1, Y1)
        }
        var (best, state) = top(M[m], X[m], Y[m])
        if best <= low { best = 0 }
        var pairs: [(Int, Int)] = [], i = n, j = m
        while i > 0 && j > 0 {
            let t = trace[i * w + j]
            switch state {
            case 0: pairs.append((i - 1, j - 1)); state = t & 3; i -= 1; j -= 1
            case 1: state = t >> 2 & 3; i -= 1
            default: state = t >> 4 & 3; j -= 1
            }
        }
        return (pairs.reversed(), Double(best) / 2)
    }

    /// Fits a chain of `moving` onto one of `target`: the named ones, else the two whose sequences are most alike.
    public static func fit(_ moving: [ProteinChain], onto target: [ProteinChain], movingChain: String? = nil, targetChain: String? = nil,
                           cutoff: Double = 2.0, cancelled: () -> Bool = { false }) throws -> ProteinFit {
        func usable(_ all: [ProteinChain], _ id: String?, _ what: String) throws -> [ProteinChain] {
            let long = all.filter { $0.letters.count >= 3 }
            guard !long.isEmpty else { throw AlignmentError.noCorrespondence("\(what) has no protein chain (at least three residues with a Cα atom)") }
            guard let id else { return long }
            let named = long.filter { $0.id == id }
            guard !named.isEmpty else { throw AlignmentError.noCorrespondence("\(what) has no protein chain \(id); it has \(long.map(\.id).joined(separator: ", "))") }
            return named
        }
        let from = try usable(moving, movingChain, "the layer"), to = try usable(target, targetChain, "the structure")
        var best: (ProteinChain, ProteinChain, [(Int, Int)], Double)?, known: [String: (pairs: [(Int, Int)], score: Double)] = [:]
        for a in from { for b in to {
            let key = String(a.letters) + "|" + String(b.letters)   // copies of a chain are aligned once
            guard let r = known[key] ?? align(a.letters, b.letters, cancelled: cancelled) else { throw AlignmentError.noCorrespondence("the chains are too long to align") }
            known[key] = r
            if r.score > best?.3 ?? 0 { best = (a, b, r.pairs, r.score) }
        } }
        guard let (a, b, pairs, _) = best, pairs.count >= 3 else {
            throw AlignmentError.noCorrespondence((from + to).contains { $0.letters.allSatisfy { $0 == "X" } }
                ? "the residues have no names, so the sequences can't be compared" : "the sequences have nothing in common")
        }
        let p = pairs.map { a.ca[$0.0] }, q = pairs.map { b.ca[$0.1] }
        var kept = Array(pairs.indices)
        var k = Geometry.kabsch(moving: p, target: q)
        let all = k.rmsd
        while kept.count > 3 {
            let off = kept.map { simd_distance(k.rotation * p[$0] + k.translation, q[$0]) }
            let beyond = off.filter { $0 > cutoff }.count
            guard beyond > 0 else { break }
            let drop = max(1, min(kept.count / 10, (beyond + 1) / 2, kept.count - 3))
            let order = kept.indices.sorted { off[$0] < off[$1] }
            kept = order.dropLast(drop).map { kept[$0] }.sorted()
            k = Geometry.kabsch(moving: kept.map { p[$0] }, target: kept.map { q[$0] })
        }
        let same = pairs.filter { a.letters[$0.0] == b.letters[$0.1] && a.letters[$0.0] != "X" }.count
        return ProteinFit(rotation: k.rotation, translation: k.translation, rmsd: k.rmsd, matched: kept.count, aligned: pairs.count, alignedRMSD: all,
                          identity: 100 * Double(same) / Double(pairs.count), movingChain: a.id, targetChain: b.id)
    }
}
