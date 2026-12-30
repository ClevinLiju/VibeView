import Foundation
import MolSIMD

// Stereochemistry: tetrahedral centres (SMILES @ / @@) and double-bond geometry (SMILES / \, cis/trans).
//
// Conventions follow OpenSMILES. A tetrahedral centre lists its four neighbours in "written" order; `anticlockwise`
// (@) means: looking from the first neighbour toward the centre, the other three run anticlockwise. With signed
// volume V = (p1 − p0) · ((p2 − p0) × (p3 − p0)) of the neighbour positions, anticlockwise ⇔ V < 0.
//
// A centre with a lone pair (sulfoxides, sulfonium ions, phosphines) has three neighbours. The centre itself stands for the
// fourth: it lies on the lone pair's side of the plane of the other three, so the volume has the right sign.

/// A tetrahedral stereocentre. Indices are atoms of the molecule it belongs to.
public struct TetraStereo: Sendable, Equatable {
    public var center: Int
    /// Four neighbours in the order the parity refers to; `center` itself in place of a lone pair.
    public var neighbors: [Int]
    /// true = SMILES @ (anticlockwise seen from neighbors[0]), false = @@.
    public var anticlockwise: Bool
    public init(center: Int, neighbors: [Int], anticlockwise: Bool) {
        self.center = center; self.neighbors = neighbors; self.anticlockwise = anticlockwise
    }

    /// The same centre expressed for another neighbour order (an odd permutation flips the parity).
    public func parity(for order: [Int]) -> Bool? {
        guard order.count == 4, neighbors.count == 4, Set(order).count == 4, Set(order) == Set(neighbors) else { return nil }
        var perm = order.map { neighbors.firstIndex(of: $0)! }
        var swaps = 0
        for i in 0..<4 {
            while perm[i] != i { perm.swapAt(i, perm[i]); swaps += 1 }
        }
        return swaps % 2 == 0 ? anticlockwise : !anticlockwise
    }
}

/// A double bond with fixed geometry: `refA` (a neighbour of `a`) and `refB` (a neighbour of `b`) are cis or trans.
public struct DoubleBondStereo: Sendable, Equatable {
    public var a: Int, b: Int
    public var refA: Int, refB: Int
    public var cis: Bool
    public init(a: Int, b: Int, refA: Int, refB: Int, cis: Bool) {
        self.a = a; self.b = b; self.refA = refA; self.refB = refB; self.cis = cis
    }

    /// cis/trans relation for other reference atoms (swapping one reference to the other substituent flips it).
    public func cis(refA ra: Int, refB rb: Int) -> Bool {
        var c = cis
        if ra != refA { c.toggle() }
        if rb != refB { c.toggle() }
        return c
    }
}

public struct StereoSpec: Sendable, Equatable {
    public var tetrahedral: [TetraStereo] = []
    public var doubleBonds: [DoubleBondStereo] = []
    public var isEmpty: Bool { tetrahedral.isEmpty && doubleBonds.isEmpty }
    public init(tetrahedral: [TetraStereo] = [], doubleBonds: [DoubleBondStereo] = []) {
        self.tetrahedral = tetrahedral; self.doubleBonds = doubleBonds
    }
}

public enum Stereo {
    /// Signed volume of four points (see the convention above).
    public static func signedVolume(_ p0: Vec3, _ p1: Vec3, _ p2: Vec3, _ p3: Vec3) -> Double {
        simd_dot(p1 - p0, simd_cross(p2 - p0, p3 - p0))
    }

    /// Parity of four neighbour positions: true = anticlockwise (@), nil when (nearly) flat.
    public static func anticlockwise(_ p: [Vec3], tolerance: Double = 1e-3) -> Bool? {
        guard p.count == 4 else { return nil }
        let v = signedVolume(p[0], p[1], p[2], p[3])
        return abs(v) < tolerance ? nil : v < 0
    }

    /// Symmetry classes of atoms (iterated neighbour invariants): equal rank = topologically equivalent.
    public static func ranks(_ m: Molecule) -> [Int] {
        let adj = m.adjacency()
        return ranks(m, adj, bondCodes(m, adj))
    }

    private static func ranks(_ m: Molecule, _ adj: [[Int]], _ codes: [[Int]]) -> [Int] {
        // initial invariant: element, degree, bond-order sum, stated isotope
        refine(compress(m.atoms.indices.map { [m.atoms[$0].atomicNumber, adj[$0].count, codes[$0].reduce(0, +), m.atoms[$0].isotope ?? 0] }), adj, codes)
    }

    /// For each atom, twice the order of the bond to each of its neighbours.
    private static func bondCodes(_ m: Molecule, _ adj: [[Int]]) -> [[Int]] {
        let n = m.atoms.count
        var order = [Int: Double]()
        for b in m.bonds { order[min(b.a, b.b) * n + max(b.a, b.b)] = b.order.rawValue }
        return (0..<n).map { i in adj[i].map { Int((order[min(i, $0) * n + max(i, $0)] ?? 1) * 2) } }
    }

    /// Tells atoms apart by their neighbours until that makes no more classes.
    private static func refine(_ start: [Int], _ adj: [[Int]], _ codes: [[Int]]) -> [Int] {
        var rank = start, classes = Set(rank).count
        for _ in rank.indices {   // (a chain needs half as many rounds as it has atoms)
            rank = compress(rank.indices.map { i in
                var key = [Int]()
                key.reserveCapacity(adj[i].count + 1)
                for (x, c) in zip(adj[i], codes[i]) { key.append(rank[x] * 8 + c) }
                key.sort()
                key.append(rank[i])
                return key
            })
            let now = Set(rank).count
            if now == classes { break }
            classes = now
        }
        return rank
    }

    /// Dense ranks in the order of the keys, so the numbers don't depend on the order of the atoms.
    private static func compress(_ keys: [[Int]]) -> [Int] {
        var index: [[Int]: Int] = [:]
        for k in keys { index[k] = 0 }
        for (r, k) in index.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }).enumerated() { index[k] = r }
        return keys.map { index[$0]! }
    }

    /// The four substituents of each atom that can be a tetrahedral stereocentre where they differ (empty for the others): the
    /// neighbours, and the atom itself for a lone pair.
    /// Four single bonds; at P, As, S and Se also double ones (phosphine oxides, sulfoximines), as those are P⁺–O⁻ as well as
    /// P=O; and three neighbours with a lone pair at P, As, S and Se (sulfoxides, sulfonium ions, phosphines), which don't turn
    /// inside out at room temperature as amines do.
    private static func tetrahedralLigands(_ m: Molecule, _ adj: [[Int]]) -> [[Int]] {
        var double = [Int](repeating: 0, count: m.atoms.count), other = double
        for b in m.bonds where b.order != .single {
            if b.order == .double { double[b.a] += 1; double[b.b] += 1 } else { other[b.a] += 1; other[b.b] += 1 }
        }
        /// =O and –OH (or –O⁻, =NH and –NH2) of one centre change places with a proton: two of an element on their own count as equal.
        func exchanging(_ c: Int) -> Bool {
            var seen = Set<[Int]>()
            return adj[c].contains { x in
                [7, 8, 16, 34].contains(m.atoms[x].atomicNumber) && adj[x].allSatisfy { $0 == c || m.atoms[$0].atomicNumber == 1 }
                    && !seen.insert([m.atoms[x].atomicNumber, m.atoms[x].isotope ?? 0]).inserted
            }
        }
        return m.atoms.indices.map { i in
            guard other[i] == 0, adj[i].count == 3 || adj[i].count == 4 else { return [] }
            switch m.atoms[i].atomicNumber {
            case 6, 7, 14: return adj[i].count == 4 && double[i] == 0 ? adj[i] : []
            case 15, 33, 16, 34:
                if adj[i].count == 4 { return double[i] <= 2 && !exchanging(i) ? adj[i] : [] }
                let phosphorus = [15, 33].contains(m.atoms[i].atomicNumber)
                guard double[i] <= (phosphorus ? 0 : 1), !exchanging(i), adj[i].allSatisfy({ m.atoms[$0].atomicNumber != 1 }) else { return [] }
                return adj[i] + [i]
            default: return []
            }
        }
    }

    /// Double bonds that can be cis or trans where their substituents allow it: one or two at each end, no ring smaller than 8.
    /// None at the C=NH of an amidine or a guanidine: the proton moves to the other nitrogen and back.
    private static func stiffBonds(_ m: Molecule, _ adj: [[Int]]) -> [(a: Int, b: Int)] {
        func substituted(_ x: Int, _ other: Int) -> Bool { (1...2).contains(adj[x].filter { $0 != other }.count) }
        func isH(_ i: Int) -> Bool { m.atoms[i].atomicNumber == 1 }
        func mobile(_ n: Int, _ c: Int) -> Bool {
            m.atoms[n].atomicNumber == 7 && adj[n].contains(where: isH)
                && adj[c].contains { x in x != n && [7, 8, 16].contains(m.atoms[x].atomicNumber) && adj[x].contains(where: isH) }
        }
        return m.bonds.filter { $0.order == .double && substituted($0.a, $0.b) && substituted($0.b, $0.a) && smallRing(adj, $0.a, $0.b) == nil
                && !mobile($0.a, $0.b) && !mobile($0.b, $0.a) }
            .map { ($0.a, $0.b) }
    }

    /// Double bonds that can carry cis/trans geometry (not in a ring smaller than 8; each end has two different
    /// substituents, or one).
    public static func candidateDoubleBonds(_ m: Molecule) -> [(a: Int, b: Int)] {
        let r = ranks(m), adj = m.adjacency()
        return stiffBonds(m, adj).filter { differ(adj, r, $0.a, $0.b) && differ(adj, r, $0.b, $0.a) }
    }

    /// Whether the substituents of x, an end of the double bond x=y, have different ranks (or there is one only).
    private static func differ(_ adj: [[Int]], _ r: [Int], _ x: Int, _ y: Int) -> Bool {
        let s = adj[x].filter { $0 != y }
        return s.count < 2 || r[s[0]] != r[s[1]]
    }

    /// The centres and the double bonds that have a configuration. Two substituents that are the same as graphs can be told
    /// apart by their own configuration (the middle carbon of xylitol lies between two mirror images), and atoms of a ring are
    /// cis or trans to each other where the two ways round it are the same (see `ringCenters`).
    /// `parity`: that of a centre for its four neighbours in the order given; `cis`: whether ra and rb of ra–a=b–rb are on one
    /// side; nil where the structure doesn't say.
    static func elements(_ m: Molecule, parity: (_ center: Int, _ order: [Int]) -> Bool?,
                         cis: (_ ra: Int, _ a: Int, _ b: Int, _ rb: Int) -> Bool?) -> (centers: [Int], doubleBonds: [(a: Int, b: Int)]) {
        let adj = m.adjacency(), codes = bondCodes(m, adj)
        let ligands = tetrahedralLigands(m, adj), bonds = stiffBonds(m, adj)
        let atoms = m.atoms.indices.filter { !ligands[$0].isEmpty }
        guard !atoms.isEmpty || !bonds.isEmpty else { return ([], []) }
        var r = ranks(m, adj, codes)
        func rank(_ x: Int, at c: Int) -> Int { x == c ? -1 : r[x] }   // (a lone pair comes first)
        while true {
            let centers = atoms.filter { i in Set(ligands[i].map { rank($0, at: i) }).count == 4 }
            let doubles = bonds.filter { differ(adj, r, $0.a, $0.b) && differ(adj, r, $0.b, $0.a) }
            var mark = [Int](repeating: 0, count: r.count)
            for c in centers { if let p = parity(c, ligands[c].sorted { rank($0, at: c) < rank($1, at: c) }) { mark[c] = p ? 1 : 2 } }
            for (a, b) in doubles {
                let ra = adj[a].filter { $0 != b }.max { r[$0] < r[$1] }!, rb = adj[b].filter { $0 != a }.max { r[$0] < r[$1] }!
                if let c = cis(ra, a, b, rb) { mark[a] = c ? 1 : 2; mark[b] = mark[a] }
            }
            let ring = ringCenters(m, adj, ligands, r, parity)
            let finer = refine(compress(r.indices.map { [r[$0], mark[$0]] + (ring.relations[$0] ?? []) }), adj, codes)
            if Set(finer).count == Set(r).count { return (Set(centers).union(ring.centers).sorted(), doubles) }
            r = finer
        }
    }

    /// Centres with two equal neighbours that have a configuration all the same, as another one of their kind is in the ring:
    /// those of 1,4-dimethylcyclohexane and inositol, and the two atoms that the rings of decalin share.
    /// `relations`: for each of those in one ring, how it lies to the others there (cis or trans). That tells a cis- from a
    /// trans-4-methylcyclohexyl group, so that a centre between the two is found.
    private static func ringCenters(_ m: Molecule, _ adj: [[Int]], _ ligands: [[Int]], _ r: [Int],
                                    _ parity: (Int, [Int]) -> Bool?) -> (centers: Set<Int>, relations: [Int: [Int]]) {
        var twins = [Int: [Int]]()   // the two equal neighbours of an atom whose other two differ
        for i in ligands.indices where !ligands[i].isEmpty {
            let t = adj[i].filter { x in adj[i].contains { $0 != x && r[$0] == r[x] } }
            if t.count == 2, adj[t[0]].count > 1, adj[t[1]].count > 1, parity(i, ligands[i]) != nil { twins[i] = t }   // (two hydrogens are in no ring)
        }
        guard twins.count > 1 else { return ([], [:]) }
        let rings = m.smallestSetOfSmallestRings(), n = m.atoms.count
        func key(_ i: Int, _ j: Int) -> Int { min(i, j) * n + max(i, j) }
        var smallest = [Int: Int]()   // the bonds in rings, with the size of the smallest one
        for ring in rings {
            for k in ring.indices {
                let bond = key(ring[k], ring[(k + 1) % ring.count])
                smallest[bond] = min(smallest[bond] ?? .max, ring.count)
            }
        }
        func inRings(_ i: Int) -> Int { adj[i].filter { smallest[key(i, $0)] != nil }.count }
        var out = Set<Int>(), relations = [Int: [Int]]()
        for ring in rings {
            let alike = ring.indices.filter { k in inRings(ring[k]) == 2 && twins[ring[k]]?.allSatisfy(ring.contains) == true }
            guard alike.count > 1 else { continue }
            out.formUnion(alike.map { ring[$0] })
            // Seen along the ring in one direction, the parity of each; seen the other way all of them turn round.
            let side = alike.map { k -> Bool in
                let i = ring[k], before = ring[(k + ring.count - 1) % ring.count], after = ring[(k + 1) % ring.count]
                let others = ligands[i].filter { $0 != before && $0 != after }.sorted { ($0 == i ? -1 : r[$0]) < ($1 == i ? -1 : r[$1]) }
                return parity(i, [before, after] + others) ?? false
            }
            for (x, k) in alike.enumerated() {
                let seen = alike.indices.filter { $0 != x }.map { y -> [Int] in
                    let gap = abs(alike[y] - k)
                    return [r[ring[alike[y]]], min(gap, ring.count - gap), side[x] == side[y] ? 1 : 2]
                }
                relations[ring[k], default: []] += [ring.count] + seen.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 }
            }
        }
        for b in m.bonds {   // (atoms shared by rings of three or four can only be cis)
            guard let x = twins[b.a], let y = twins[b.b], !x.contains(b.b), !y.contains(b.a), let size = smallest[key(b.a, b.b)], size > 4,
                  inRings(b.a) == 3, inRings(b.b) == 3, x.allSatisfy({ smallest[key(b.a, $0)] != nil }), y.allSatisfy({ smallest[key(b.b, $0)] != nil })
            else { continue }
            out.formUnion([b.a, b.b])
        }
        return (out, relations)
    }

    /// `spec` without what the molecule can't have, such as a mark on an atom with two equal substituents.
    public static func meaningful(_ spec: StereoSpec, in m: Molecule) -> StereoSpec {
        let n = m.atoms.count
        let centers = Dictionary(spec.tetrahedral.map { ($0.center, $0) }) { a, _ in a }
        let bonds = Dictionary(spec.doubleBonds.filter { $0.a < n && $0.b < n }.map { (min($0.a, $0.b) * n + max($0.a, $0.b), $0) }) { a, _ in a }
        let found = elements(m, parity: { centers[$0]?.parity(for: $1) }, cis: { ra, a, b, rb in
            bonds[min(a, b) * n + max(a, b)].map { $0.a == a ? $0.cis(refA: ra, refB: rb) : $0.cis(refA: rb, refB: ra) }
        })
        let real = Set(found.centers), stiff = Set(found.doubleBonds.map { min($0.a, $0.b) * n + max($0.a, $0.b) })
        return StereoSpec(tetrahedral: spec.tetrahedral.filter { real.contains($0.center) },
                          doubleBonds: spec.doubleBonds.filter { stiff.contains(min($0.a, $0.b) * n + max($0.a, $0.b)) })
    }

    /// Whether `ra` and `rb` lie on the same side of the double bond a=b (cis). Nil when the positions don't say: a twisted
    /// bond, atoms in one line (an allene, a SMILES that was never built) or on top of each other.
    static func isCis(_ m: Molecule, _ ra: Int, _ a: Int, _ b: Int, _ rb: Int) -> Bool? {
        let axis = m.atoms[b].position - m.atoms[a].position
        func offAxis(_ w: Vec3) -> Bool { simd_length(simd_cross(w, axis)) > 0.1 * simd_length(w) * simd_length(axis) }
        guard offAxis(m.atoms[ra].position - m.atoms[a].position), offAxis(m.atoms[rb].position - m.atoms[b].position) else { return nil }
        let d = abs(m.dihedral(ra, a, b, rb))
        return d.isFinite && abs(d - 90) > 20 ? d < 90 : nil
    }

    /// The neighbours of a and of b in the smallest ring of the bond a–b if that has at most seven atoms: a double bond is cis there.
    static func smallRing(_ adj: [[Int]], _ a: Int, _ b: Int) -> (a: Int, b: Int)? {
        var by = [a: a], front = [a]   // the neighbour of a on the way to each atom
        for step in 0..<6 {
            var next: [Int] = []
            for i in front { for j in adj[i] where !(step == 0 && j == b) {
                if j == b { return (by[i]!, i) }
                if by[j] == nil { by[j] = step == 0 ? j : by[i]!; next.append(j) }
            } }
            front = next
        }
        return nil
    }

    /// Stereo read from the coordinates. Flat structures have no tetrahedral centres, but their double bonds are cis or trans.
    public static func perceive(_ m: Molecule) -> StereoSpec {
        let ligands = tetrahedralLigands(m, m.adjacency())
        func parity(_ order: [Int]) -> Bool? { anticlockwise(order.map { m.atoms[$0].position }, tolerance: 0.05) }
        var drawn: [[Int]: DoubleBondStereo] = [:]
        let found = elements(m, parity: { parity($1) }, cis: { ra, a, b, rb in
            let c = isCis(m, ra, a, b, rb)
            drawn[[a, b]] = c.map { DoubleBondStereo(a: a, b: b, refA: ra, refB: rb, cis: $0) }
            return c
        })
        return StereoSpec(tetrahedral: found.centers.compactMap { c in
            let nb = ligands[c].sorted()
            return parity(nb).map { TetraStereo(center: c, neighbors: nb, anticlockwise: $0) }
        }, doubleBonds: found.doubleBonds.compactMap { drawn[[$0.a, $0.b]] })
    }

    /// Does the 3D geometry satisfy each stereo element? Returns the failing tetrahedral centres and double bonds.
    public static func violations(_ m: Molecule, _ spec: StereoSpec) -> (tetra: [TetraStereo], doubleBonds: [DoubleBondStereo]) {
        var bt: [TetraStereo] = [], bd: [DoubleBondStereo] = []
        for t in spec.tetrahedral {
            let ac = anticlockwise(t.neighbors.map { m.atoms[$0].position }, tolerance: 0.01)
            if ac != t.anticlockwise { bt.append(t) }
        }
        for d in spec.doubleBonds where isCis(m, d.refA, d.a, d.b, d.refB) != d.cis { bd.append(d) }   // (nil: neither)
        return (bt, bd)
    }
}
