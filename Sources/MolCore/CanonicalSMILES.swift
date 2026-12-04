import Foundation

// Canonical SMILES for structure -> name identification (engine `lookup.identify`) and the 2D panel. Stereo marks
// (@/@@, / \) are read from the 3D coordinates (or a given StereoSpec) after the canonical renumbering, so they
// depend only on the configuration; flat structures get none.
// Atoms are ranked by an iterative Morgan-style refinement of graph invariants, ties are broken one atom at a
// time, and the molecule is renumbered by rank before `SMILES.write`, whose output then depends only on the graph.
// Aromatic rings are written in lowercase, charges come from `formalCharges()`.

extension SMILES {
    /// A copy ready for identification: bond orders perceived when every bond is single (and hydrogens are
    /// present, so the valences are meaningful) and planar Hückel rings marked aromatic.
    public static func identificationCopy(_ mol: Molecule) -> Molecule {
        var m = mol
        let n = m.atoms.count
        m.bonds = m.bonds.filter { $0.a != $0.b && $0.a < n && $0.b < n }
        if !m.bonds.isEmpty, m.bonds.allSatisfy({ $0.order == .single }), m.atoms.contains(where: { $0.atomicNumber == 1 }) {
            m.perceiveBondOrders()
        }
        if n <= 2000 {
            var index: [Int64: Int] = [:]
            for (k, b) in m.bonds.enumerated() { index[Int64(min(b.a, b.b)) << 32 | Int64(max(b.a, b.b))] = k }
            for ring in m.aromaticRings() {
                for k in 0..<ring.count {
                    let i = ring[k], j = ring[(k + 1) % ring.count]
                    if let bi = index[Int64(min(i, j)) << 32 | Int64(max(i, j))] { m.bonds[bi].order = .aromatic }
                }
            }
        }
        return m
    }

    /// Canonical ranks (0 ..< kept count) of the atoms written in a SMILES string, hydrogens folded the way
    /// `SMILES.write` folds them. Folded hydrogens get -1.
    static func canonicalRanks(_ m: Molecule, formalCharges fc: [Int]) -> [Int] {
        let n = m.atoms.count
        let adj = m.adjacency()
        var folded = [Bool](repeating: false, count: n)
        var hCount = [Int](repeating: 0, count: n)
        for i in 0..<n where m.atoms[i].atomicNumber == 1 && adj[i].count == 1 {
            let p = adj[i][0]
            if m.atoms[p].atomicNumber > 1, fc[i] == 0 { folded[i] = true; hCount[p] += 1 }
        }
        let kept = (0..<n).filter { !folded[$0] }
        var code: [Int64: Int] = [:]
        var aromatic = [Bool](repeating: false, count: n)
        for b in m.bonds {
            let c: Int
            switch b.order { case .single: c = 1; case .double: c = 2; case .triple: c = 3; case .aromatic: c = 4 }
            code[Int64(min(b.a, b.b)) << 32 | Int64(max(b.a, b.b))] = c
            if b.order == .aromatic { aromatic[b.a] = true; aromatic[b.b] = true }
        }
        func bondCode(_ i: Int, _ j: Int) -> Int { code[Int64(min(i, j)) << 32 | Int64(max(i, j))] ?? 1 }
        let ring = m.ringAtomMask()
        let keptNeighbors = adj.map { $0.filter { !folded[$0] } }

        var rank = [Int](repeating: -1, count: n)
        /// Dense ranks from per-atom integer keys (lexicographic); returns the number of classes.
        func assign(_ keyOf: (Int) -> [Int]) -> Int {
            let keys = kept.map(keyOf)
            let order = kept.indices.sorted { a, b in
                let ka = keys[a], kb = keys[b]
                for t in 0..<min(ka.count, kb.count) where ka[t] != kb[t] { return ka[t] < kb[t] }
                return ka.count != kb.count ? ka.count < kb.count : kept[a] < kept[b]
            }
            var r = 0
            for (k, idx) in order.enumerated() {
                if k > 0, keys[order[k - 1]] != keys[idx] { r += 1 }
                rank[kept[idx]] = r
            }
            return kept.isEmpty ? 0 : r + 1
        }
        func refine(_ start: Int) -> Int {
            var classes = start
            while true {
                let next = assign { i in [rank[i]] + keptNeighbors[i].map { rank[$0] * 8 + bondCode(i, $0) }.sorted() }
                if next == classes { return classes }
                classes = next
            }
        }
        // Terminal atoms first, then lighter elements; =O before -OH and [O-] (higher bond order sum first).
        var classes = assign { i in
            [keptNeighbors[i].count, m.atoms[i].atomicNumber, -keptNeighbors[i].reduce(0) { $0 + (bondCode(i, $1) == 4 ? 3 : 2 * bondCode(i, $1)) },
             hCount[i], fc[i] + 16, aromatic[i] ? 1 : 0, ring[i] ? 1 : 0]
        }
        classes = refine(classes)
        while classes < kept.count {
            var count: [Int: Int] = [:]
            for i in kept { count[rank[i], default: 0] += 1 }
            guard let r = count.filter({ $0.value > 1 }).keys.min(),
                  let chosen = kept.first(where: { rank[$0] == r }) else { break }
            classes = assign { i in [rank[i] * 2 + (rank[i] == r && i != chosen ? 1 : 0)] }
            classes = refine(classes)
        }
        return rank
    }

    /// Canonical SMILES of a molecule (connectivity, bond orders, aromaticity, charges and, with `stereo`, the
    /// configuration read from 3D coordinates or from `spec`, whose indices are those of `mol`).
    /// Pass `prepared: true` when `mol` already comes from `identificationCopy`.
    public static func canonical(_ mol: Molecule, prepared: Bool = false, stereo: Bool = true, spec: StereoSpec? = nil) -> String {
        let m = prepared ? mol : identificationCopy(mol)
        let n = m.atoms.count
        guard n > 0 else { return "" }
        let fc = m.formalCharges()
        let rank = canonicalRanks(m, formalCharges: fc)
        let keptCount = rank.filter { $0 >= 0 }.count
        // New order: kept atoms by rank, then folded hydrogens by the rank of their parent.
        let adj = m.adjacency()
        var newIndex = rank
        let hydrogens = (0..<n).filter { rank[$0] < 0 }.sorted { (rank[adj[$0][0]], $0) < (rank[adj[$1][0]], $1) }
        for (k, i) in hydrogens.enumerated() { newIndex[i] = keptCount + k }
        var atoms = [Atom](repeating: m.atoms[0], count: n)
        var charges = [Int](repeating: 0, count: n)
        for i in 0..<n {
            var a = m.atoms[i]; a.id = newIndex[i]
            atoms[newIndex[i]] = a
            charges[newIndex[i]] = fc[i]
        }
        var bonds = m.bonds.map { b -> Bond in
            var c = b
            let x = newIndex[b.a], y = newIndex[b.b]
            c.a = min(x, y); c.b = max(x, y)
            return c
        }
        bonds.sort { ($0.a, $0.b) < ($1.a, $1.b) }
        let out = Molecule(atoms: atoms, bonds: bonds, charge: m.charge, multiplicity: m.multiplicity, title: "")
        var newSpec: StereoSpec? = nil
        if let spec {
            newSpec = StereoSpec(
                tetrahedral: spec.tetrahedral.filter { ([$0.center] + $0.neighbors).allSatisfy { $0 < n } }.map {
                    TetraStereo(center: newIndex[$0.center], neighbors: $0.neighbors.map { newIndex[$0] }, anticlockwise: $0.anticlockwise) },
                doubleBonds: spec.doubleBonds.filter { [$0.a, $0.b, $0.refA, $0.refB].allSatisfy { $0 < n } }.map {
                    DoubleBondStereo(a: newIndex[$0.a], b: newIndex[$0.b], refA: newIndex[$0.refA], refB: newIndex[$0.refB], cis: $0.cis) })
        }
        return write(out, formalCharges: charges, stereo: stereo, spec: newSpec)
    }
}

extension Molecule {
    /// Canonical SMILES (stereo from the 3D coordinates). See `SMILES.canonical`.
    public var canonicalSMILES: String { SMILES.canonical(self) }
}
