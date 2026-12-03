import Foundation

// Substructure search: does a query (from SMILES) occur in a molecule? Heavy atoms only; aromaticity is perceived on
// both sides first, so "c1ccccc1" finds a Kekulé benzene ring in an SDF record. "*" in the query matches any atom.

public struct SubstructureQuery: Sendable {
    let z: [Int]
    let adj: [[(Int, BondOrder)]]

    /// nil when the SMILES doesn't parse.
    public init?(smiles: String) {
        guard let r = try? SMILES.parse(smiles, addHydrogens: false) else { return nil }
        self.init(molecule: r.molecule)
    }

    public init(molecule: Molecule) {
        let (z, adj) = SubstructureQuery.heavyGraph(molecule)
        self.z = z; self.adj = adj
    }

    public var atomCount: Int { z.count }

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

    /// True if the query maps onto distinct atoms of `target` with matching elements and bonds.
    public func matches(_ target: Molecule) -> Bool {
        guard !z.isEmpty else { return true }
        let (tz, tadj) = SubstructureQuery.heavyGraph(target)
        return matches(targetZ: tz, targetAdj: tadj)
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
        func bondOK(_ q: BondOrder, _ t: BondOrder) -> Bool { q == t }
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
                    guard let t = tadj[ti].first(where: { $0.0 == map[qn] }), bondOK(qo, t.1) else { ok = false; break }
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
