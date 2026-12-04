import Foundation
import MolSIMD

// Stereochemistry: tetrahedral centres (SMILES @ / @@) and double-bond geometry (SMILES / \, cis/trans).
//
// Conventions follow OpenSMILES. A tetrahedral centre lists its four neighbours in "written" order; `anticlockwise`
// (@) means: looking from the first neighbour toward the centre, the other three run anticlockwise. With signed
// volume V = (p1 − p0) · ((p2 − p0) × (p3 − p0)) of the neighbour positions, anticlockwise ⇔ V < 0.

/// A tetrahedral stereocentre. Indices are atoms of the molecule it belongs to.
public struct TetraStereo: Sendable, Equatable {
    public var center: Int
    /// Four neighbours in the order the parity refers to.
    public var neighbors: [Int]
    /// true = SMILES @ (anticlockwise seen from neighbors[0]), false = @@.
    public var anticlockwise: Bool
    public init(center: Int, neighbors: [Int], anticlockwise: Bool) {
        self.center = center; self.neighbors = neighbors; self.anticlockwise = anticlockwise
    }

    /// The same centre expressed for another neighbour order (an odd permutation flips the parity).
    public func parity(for order: [Int]) -> Bool? {
        guard order.count == 4, Set(order) == Set(neighbors) else { return nil }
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
        let n = m.atoms.count
        let adj = m.adjacency()
        var order = [Int: Double]()
        for b in m.bonds { order[min(b.a, b.b) * n + max(b.a, b.b)] = b.order.rawValue }
        func bo(_ i: Int, _ j: Int) -> Double { order[min(i, j) * n + max(i, j)] ?? 1 }
        // initial invariant: element, degree, bond-order sum
        var inv: [[Int]] = (0..<n).map { i in
            [m.atoms[i].atomicNumber, adj[i].count, Int(adj[i].reduce(0.0) { $0 + bo(i, $1) } * 2)]
        }
        var rank = compress(inv)
        for _ in 0..<n {
            inv = (0..<n).map { i in [rank[i]] + adj[i].map { rank[$0] * 8 + Int(bo(i, $0) * 2) }.sorted() }
            let next = compress(inv)
            if Set(next).count == Set(rank).count { rank = next; break }
            rank = next
        }
        return rank
    }

    private static func compress(_ keys: [[Int]]) -> [Int] {
        let sorted = Array(Set(keys.map { $0.map(String.init).joined(separator: ",") })).sorted()
        let idx = Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($1, $0) })
        return keys.map { idx[$0.map(String.init).joined(separator: ",")]! }
    }

    /// Atoms that can be tetrahedral stereocentres: four neighbours, single bonds only, all neighbours different.
    public static func candidateCenters(_ m: Molecule, ranks r: [Int]? = nil) -> [Int] {
        let r = r ?? ranks(m)
        let adj = m.adjacency()
        var out: [Int] = []
        for i in m.atoms.indices where adj[i].count == 4 && [6, 7, 14, 15, 16].contains(m.atoms[i].atomicNumber) {
            let singles = m.bonds.allSatisfy { ($0.a != i && $0.b != i) || $0.order == .single }
            guard singles else { continue }
            if Set(adj[i].map { r[$0] }).count == 4 { out.append(i) }
        }
        return out
    }

    /// Double bonds that can carry cis/trans geometry (not in a ring smaller than 8; each end has two different
    /// substituents, or one).
    public static func candidateDoubleBonds(_ m: Molecule, ranks r: [Int]? = nil) -> [(a: Int, b: Int)] {
        let r = r ?? ranks(m)
        let adj = m.adjacency()
        let rings = m.smallestSetOfSmallestRings()
        var out: [(Int, Int)] = []
        for b in m.bonds where b.order == .double {
            if rings.contains(where: { $0.count < 8 && $0.contains(b.a) && $0.contains(b.b) && ringHasEdge($0, b.a, b.b) }) { continue }
            let sa = adj[b.a].filter { $0 != b.b }, sb = adj[b.b].filter { $0 != b.a }
            guard (1...2).contains(sa.count), (1...2).contains(sb.count) else { continue }
            if sa.count == 2 && r[sa[0]] == r[sa[1]] { continue }
            if sb.count == 2 && r[sb[0]] == r[sb[1]] { continue }
            out.append((b.a, b.b))
        }
        return out
    }

    static func ringHasEdge(_ ring: [Int], _ i: Int, _ j: Int) -> Bool {
        for k in ring.indices {
            let a = ring[k], b = ring[(k + 1) % ring.count]
            if (a == i && b == j) || (a == j && b == i) { return true }
        }
        return false
    }

    /// Stereo read from 3D coordinates (empty for flat structures).
    public static func perceive(_ m: Molecule) -> StereoSpec {
        let r = ranks(m)
        let adj = m.adjacency()
        var spec = StereoSpec()
        for c in candidateCenters(m, ranks: r) {
            let nb = adj[c].sorted()
            if let ac = anticlockwise(nb.map { m.atoms[$0].position }, tolerance: 0.05) {
                spec.tetrahedral.append(TetraStereo(center: c, neighbors: nb, anticlockwise: ac))
            }
        }
        for (a, b) in candidateDoubleBonds(m, ranks: r) {
            let ra = adj[a].filter { $0 != b }.max { r[$0] < r[$1] }!
            let rb = adj[b].filter { $0 != a }.max { r[$0] < r[$1] }!
            let d = m.dihedral(ra, a, b, rb)
            guard abs(abs(d) - 90) > 20 else { continue }     // twisted: no defined geometry
            spec.doubleBonds.append(DoubleBondStereo(a: a, b: b, refA: ra, refB: rb, cis: abs(d) < 90))
        }
        return spec
    }

    /// Does the 3D geometry satisfy each stereo element? Returns the failing tetrahedral centres and double bonds.
    public static func violations(_ m: Molecule, _ spec: StereoSpec) -> (tetra: [TetraStereo], doubleBonds: [DoubleBondStereo]) {
        var bt: [TetraStereo] = [], bd: [DoubleBondStereo] = []
        for t in spec.tetrahedral {
            let ac = anticlockwise(t.neighbors.map { m.atoms[$0].position }, tolerance: 0.01)
            if ac != t.anticlockwise { bt.append(t) }
        }
        for d in spec.doubleBonds {
            let dih = m.dihedral(d.refA, d.a, d.b, d.refB)
            if (abs(dih) < 90) != d.cis { bd.append(d) }
        }
        return (bt, bd)
    }
}
