import Foundation

// Substructure search (ported from the macOS app, MolCore/Substructure.swift): does a query (from SMILES) occur in a
// molecule? Heavy atoms only; aromaticity is perceived on both sides first, so "c1ccccc1" finds a Kekulé benzene ring
// in an SDF record. "*" in the query matches any atom.
//
// Windows additions (a small SMARTS-like layer, rewritten to SMILES before parsing):
//   [#N]        atom by atomic number ("[#7]" = any nitrogen)
//   ~           any bond (single, double, triple or aromatic)
// Bond orders otherwise match exactly (aromatic only matches aromatic).

public struct SubstructureQuery: Sendable {
    let z: [Int]
    let adj: [[(Int, BondOrder)]]
    /// Query bonds written "~" (any order), as unordered heavy-atom index pairs.
    let anyBonds: Set<Int>

    /// nil when the query doesn't parse.
    public init?(smiles: String) {
        let (text, anyCount) = SubstructureQuery.rewrite(smiles)
        guard !text.isEmpty, let r = try? SMILES.parse(text, addHydrogens: false) else { return nil }
        self.init(molecule: r.molecule, anyBondMarker: anyCount > 0)
    }

    public init(molecule: Molecule) { self.init(molecule: molecule, anyBondMarker: false) }

    /// `anyBondMarker`: bonds written "~" were rewritten to "#" before parsing; every triple bond of the query then
    /// matches any bond order.
    init(molecule: Molecule, anyBondMarker: Bool) {
        let (z, adj) = SubstructureQuery.heavyGraph(molecule)
        self.z = z; self.adj = adj
        var any = Set<Int>()
        if anyBondMarker {
            for (i, nb) in adj.enumerated() { for (j, o) in nb where o == .triple && i < j { any.insert(i * 65_536 + j) } }
        }
        self.anyBonds = any
    }

    public var atomCount: Int { z.count }

    /// SMARTS-like pieces to SMILES: "[#7]" → "N", "~" → "#". Returns the text and how many "~" were seen.
    /// (A query that also contains a real triple bond "#" next to "~" is ambiguous; "~" wins: both match any bond.)
    static func rewrite(_ q: String) -> (String, Int) {
        let chars = Array(q.trimmingCharacters(in: .whitespacesAndNewlines))
        var out = "", any = 0
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "[", i + 1 < chars.count, chars[i + 1] == "#",
               let close = chars[(i + 2)...].firstIndex(of: "]"),
               let n = Int(String(chars[(i + 2)..<close])), n > 0, n < 119 {
                let sym = Elements.symbol(n)
                out += ["B", "C", "N", "O", "P", "S", "F", "Cl", "Br", "I"].contains(sym) ? sym : "[\(sym)]"
                i = close + 1; continue
            }
            if c == "~" { out.append("#"); any += 1; i += 1; continue }
            out.append(c); i += 1
        }
        return (out, any)
    }

    /// Heavy-atom graph with aromatic bonds marked.
    static func heavyGraph(_ m: Molecule) -> ([Int], [[(Int, BondOrder)]]) {
        var mol = m
        mol.markAromaticBonds()
        let heavy = mol.atoms.indices.filter { mol.atoms[$0].atomicNumber != 1 }
        var idx = [Int: Int]()
        for (k, i) in heavy.enumerated() { idx[i] = k }
        var adj = [[(Int, BondOrder)]](repeating: [], count: heavy.count)
        for b in mol.bonds {
            guard let a = idx[b.a], let c = idx[b.b] else { continue }
            adj[a].append((c, b.order)); adj[c].append((a, b.order))
        }
        return (heavy.map { mol.atoms[$0].atomicNumber }, adj)
    }

    /// A molecule's heavy-atom graph, computed once and reused for many queries (collections).
    public struct Target: Sendable {
        let z: [Int]
        let adj: [[(Int, BondOrder)]]
        public init(_ m: Molecule) { (z, adj) = SubstructureQuery.heavyGraph(m) }
        public var heavyAtomCount: Int { z.count }
    }

    /// True if the query maps onto distinct atoms of `target` with matching elements and bonds.
    public func matches(_ target: Molecule) -> Bool {
        guard !z.isEmpty else { return true }
        return matches(Target(target))
    }

    public func matches(_ t: Target) -> Bool {
        guard !z.isEmpty else { return true }
        return matches(targetZ: t.z, targetAdj: t.adj)
    }

    func matches(targetZ tz: [Int], targetAdj tadj: [[(Int, BondOrder)]]) -> Bool {
        guard z.count <= tz.count else { return false }
        // query atoms in BFS order, rarest element first
        var order: [Int] = [], seen = Set<Int>()
        let start = z.indices.max { (z[$0] == 6 ? 0 : 1, adj[$0].count) < (z[$1] == 6 ? 0 : 1, adj[$1].count) }!
        for s in [start] + Array(z.indices) where !seen.contains(s) {
            var q = [s]; seen.insert(s); var h = 0
            while h < q.count { let u = q[h]; h += 1; order.append(u); for (v, _) in adj[u] where !seen.contains(v) { seen.insert(v); q.append(v) } }
        }
        var map = [Int](repeating: -1, count: z.count)
        var used = [Bool](repeating: false, count: tz.count)
        let any = anyBonds
        func bondOK(_ qa: Int, _ qb: Int, _ q: BondOrder, _ t: BondOrder) -> Bool {
            if !any.isEmpty, any.contains(min(qa, qb) * 65_536 + max(qa, qb)) { return true }
            return q == t
        }
        func atomOK(_ qi: Int, _ ti: Int) -> Bool { (z[qi] == 0 || z[qi] == tz[ti]) && adj[qi].count <= tadj[ti].count }
        var steps = 0
        func step(_ k: Int) -> Bool {
            steps += 1
            if steps > 200_000 { return false }       // pathological queries: give up rather than hang
            if k == order.count { return true }
            let qi = order[k]
            // candidates: neighbours of an already-mapped neighbour's image, else every atom
            let mappedNbr = adj[qi].first { map[$0.0] >= 0 }
            let cands: [Int] = mappedNbr.map { nb in tadj[map[nb.0]].map(\.0) } ?? Array(tz.indices)
            for ti in cands where !used[ti] && atomOK(qi, ti) {
                var ok = true
                for (qn, qo) in adj[qi] where map[qn] >= 0 {
                    guard let t = tadj[ti].first(where: { $0.0 == map[qn] }), bondOK(qi, qn, qo, t.1) else { ok = false; break }
                }
                guard ok else { continue }
                map[qi] = ti; used[ti] = true
                if step(k + 1) { return true }
                map[qi] = -1; used[ti] = false
            }
            return false
        }
        return step(0)
    }
}
