import Foundation
import MolSIMD

// Superposition of one molecule onto another (for overlaid layers): find which atoms correspond, then the
// rotation + translation that minimises their RMSD (Kabsch).
//
// Atoms are matched by file order when both structures list the same elements in the same order (conformers,
// optimisation frames, the same molecule from two programs). Otherwise, or when it gives a lower RMSD, the bond
// graphs are matched: every mapping that preserves elements and bonds is tried (up to a limit), so symmetric
// groups (a flipped phenyl, swapped methyls) are paired the way that fits best.

public enum AlignmentAtoms: String, Sendable, CaseIterable, Codable {
    /// Heavy atoms only (hydrogens follow the fit but don't count).
    case heavy
    /// Every atom, hydrogens included.
    case all
    public var title: String { self == .heavy ? "Heavy atoms" : "All atoms" }
}

public struct AlignmentResult: Sendable, Equatable {
    public enum Method: String, Sendable { case order, connectivity }
    /// moving atom index → reference atom index, for the atoms used in the fit.
    public var mapping: [Int: Int]
    public var rotation: simd_double3x3
    public var translation: Vec3
    /// RMSD (Å) over the fitted atoms after superposition.
    public var rmsd: Double
    /// RMSD over the heavy atoms of the mapping after superposition (equals `rmsd` for a heavy-atom fit).
    public var heavyRMSD: Double
    public var matchedAtoms: Int
    public var method: Method

    /// Apply the fit to a point of the moving structure.
    public func apply(_ p: Vec3) -> Vec3 { rotation * p + translation }
    /// The moving molecule superposed on the reference.
    public func transformed(_ m: Molecule) -> Molecule {
        var out = m
        for i in out.atoms.indices { out.atoms[i].position = apply(out.atoms[i].position); out.atoms[i].turnDisplacement(rotation) }
        return out
    }
}

public enum AlignmentError: Error, CustomStringConvertible, Equatable {
    case empty
    case noCorrespondence(String)
    public var description: String {
        switch self {
        case .empty: "nothing to align"
        case .noCorrespondence(let s): s
        }
    }
}

public enum MoleculeAlignment {
    /// Superpose `moving` onto `reference`. `matchByConnectivity` allows atom reordering through the bond graph;
    /// `matchByOrder: false` skips the file-order mapping (bond-graph matching only).
    public static func align(_ moving: Molecule, onto reference: Molecule, atoms mode: AlignmentAtoms = .heavy,
                             matchByConnectivity: Bool = true, matchByOrder: Bool = true, maxMappings: Int = 2000) throws -> AlignmentResult {
        let mHeavy = moving.atoms.indices.filter { moving.atoms[$0].atomicNumber != 1 }
        let rHeavy = reference.atoms.indices.filter { reference.atoms[$0].atomicNumber != 1 }
        // Molecules made only of H (H2) fall back to all atoms.
        let useHeavy = mode == .heavy && !mHeavy.isEmpty && !rHeavy.isEmpty
        let mSet = useHeavy ? mHeavy : Array(moving.atoms.indices)
        let rSet = useHeavy ? rHeavy : Array(reference.atoms.indices)
        guard !mSet.isEmpty, !rSet.isEmpty else { throw AlignmentError.empty }

        var best: AlignmentResult?
        func consider(_ map: [Int: Int], _ method: AlignmentResult.Method) {
            let r = fit(moving, reference, map, method: method)
            if best == nil || r.rmsd < best!.rmsd - 1e-9 { best = r }
        }

        // 1. File order.
        if matchByOrder && mSet.count == rSet.count && zip(mSet, rSet).allSatisfy({ moving.atoms[$0].atomicNumber == reference.atoms[$1].atomicNumber }) {
            consider(Dictionary(uniqueKeysWithValues: zip(mSet, rSet)), .order)
        }
        // 2. Bond graph (heavy-atom skeleton first; hydrogens are then paired per heavy atom).
        if matchByConnectivity {
            // For an all-atom fit, match the heavy skeleton, then pair the hydrogens.
            let heavyFirst = mode == .all && !mHeavy.isEmpty && !rHeavy.isEmpty
            let sm = useHeavy || heavyFirst ? mHeavy : mSet, sr = useHeavy || heavyFirst ? rHeavy : rSet
            if sm.count == sr.count {
                var maps: [[Int: Int]] = []
                GraphMatcher(moving, sm, reference, sr).enumerate(limit: maxMappings) { maps.append($0) }
                // Each map is one fit; a large molecule with many equivalent groups has thousands. The first ones are as
                // good as any, so the search ends after 3 s once something fits.
                let start = Date()
                for (k, map) in maps.enumerated() {
                    if k > 0, best != nil, Date().timeIntervalSince(start) > 3 { break }
                    if heavyFirst {
                        if let full = addHydrogens(moving, reference, map) { consider(full, .connectivity) }
                    } else {
                        consider(map, .connectivity)
                    }
                }
            }
        }
        guard let result = best else {
            let what = useHeavy ? "heavy atoms" : "atoms"
            let detail = mSet.count != rSet.count
                ? "different numbers of \(what) (\(mSet.count) vs \(rSet.count))"
                : "the \(what) don't correspond (different elements or bonds)"
            throw AlignmentError.noCorrespondence("can't align: \(detail)")
        }
        return result
    }

    /// Kabsch fit for a mapping (moving → reference).
    static func fit(_ moving: Molecule, _ reference: Molecule, _ map: [Int: Int], method: AlignmentResult.Method) -> AlignmentResult {
        let keys = map.keys.sorted()
        let a = keys.map { moving.atoms[$0].position }
        let b = keys.map { reference.atoms[map[$0]!].position }
        let k = Geometry.kabsch(moving: a, target: b)
        var heavyS = 0.0, heavyN = 0
        for key in keys where moving.atoms[key].atomicNumber != 1 {
            let d = k.rotation * moving.atoms[key].position + k.translation - reference.atoms[map[key]!].position
            heavyS += simd_dot(d, d); heavyN += 1
        }
        return AlignmentResult(mapping: map, rotation: k.rotation, translation: k.translation, rmsd: k.rmsd,
                               heavyRMSD: heavyN > 0 ? (heavyS / Double(heavyN)).squareRoot() : k.rmsd,
                               matchedAtoms: map.count, method: method)
    }

    /// Extend a heavy-atom mapping with hydrogens. After the heavy-atom fit, hydrogens are paired by position
    /// (closest pairs first), preferring hydrogens on matched heavy atoms. Positions rather than bonds, so noisy or
    /// oddly bonded hydrogens still pair up. Nil when the hydrogen counts differ.
    static func addHydrogens(_ moving: Molecule, _ reference: Molecule, _ heavy: [Int: Int]) -> [Int: Int]? {
        let hM = moving.atoms.indices.filter { moving.atoms[$0].atomicNumber == 1 }
        let hR = reference.atoms.indices.filter { reference.atoms[$0].atomicNumber == 1 }
        guard hM.count == hR.count else { return nil }
        let pre = fit(moving, reference, heavy, method: .connectivity)
        let am = moving.adjacency(), ar = reference.adjacency()
        func parent(_ adj: [[Int]], _ mol: Molecule, _ h: Int) -> Int? { adj[h].first { mol.atoms[$0].atomicNumber != 1 } }
        let parentR = Dictionary(uniqueKeysWithValues: hR.map { ($0, parent(ar, reference, $0) ?? -1) })
        var out = heavy
        var usedM = Set<Int>(), usedR = Set<Int>()
        /// Pairs hydrogens closest first; `candidates` gives the reference hydrogens to try for one.
        func pair(_ hs: [Int], _ candidates: (_ mappedParent: Int?) -> [Int]) {
            var pairs: [(Double, Int, Int)] = []
            for h in hs {
                let p = pre.apply(moving.atoms[h].position)
                let pm = parent(am, moving, h).flatMap { heavy[$0] }
                for r in candidates(pm) {
                    var d = simd_distance(p, reference.atoms[r].position)
                    if let pm, pm != parentR[r] { d += 0.75 }   // other heavy atom: allowed, but less likely
                    pairs.append((d, h, r))
                }
            }
            pairs.sort { $0.0 < $1.0 }
            for (_, h, r) in pairs where !usedM.contains(h) && !usedR.contains(r) {
                out[h] = r; usedM.insert(h); usedR.insert(r)
                if usedM.count == hM.count { break }
            }
        }
        if hM.count > 1500 {
            // Every pair would be gigabytes for a protein: first those on matched heavy atoms, then what is left.
            let byParent = Dictionary(grouping: hR) { parentR[$0]! }
            pair(hM) { $0.flatMap { byParent[$0] } ?? [] }
            let restM = hM.filter { !usedM.contains($0) }, restR = hR.filter { !usedR.contains($0) }
            guard restM.count <= 1500 else { return nil }
            pair(restM) { _ in restR }
        } else {
            pair(hM) { _ in hR }
        }
        return out
    }
}

/// Backtracking subgraph isomorphism over the induced subgraphs on `ma` and `ra` (elements and bonds preserved).
struct GraphMatcher {
    let m: Molecule, r: Molecule
    let ma: [Int], ra: [Int]
    let adjM: [Set<Int>], adjR: [Set<Int>]
    let degM: [Int: Int], degR: [Int: Int]

    init(_ m: Molecule, _ ma: [Int], _ r: Molecule, _ ra: [Int]) {
        self.m = m; self.r = r; self.ma = ma; self.ra = ra
        let sm = Set(ma), sr = Set(ra)
        adjM = m.adjacency().map { Set($0.filter { sm.contains($0) }) }
        adjR = r.adjacency().map { Set($0.filter { sr.contains($0) }) }
        var dm: [Int: Int] = [:], dr: [Int: Int] = [:]
        for i in ma { dm[i] = adjM[i].count }
        for i in ra { dr[i] = adjR[i].count }
        degM = dm; degR = dr
    }

    func enumerate(limit: Int, _ found: ([Int: Int]) -> Void) {
        guard ma.count == ra.count else { return }
        // Quick reject: element/degree multisets must agree.
        func sig(_ mol: Molecule, _ s: [Int], _ deg: [Int: Int]) -> [Int] { s.map { mol.atoms[$0].atomicNumber * 64 + deg[$0]! }.sorted() }
        guard sig(m, ma, degM) == sig(r, ra, degR) else { return }
        // Order reference atoms by BFS so each new atom has mapped neighbours (rarest element first).
        var order: [Int] = []
        var seen = Set<Int>()
        let counts = Dictionary(grouping: ra, by: { r.atoms[$0].atomicNumber }).mapValues(\.count)
        for s in ra.sorted(by: { (counts[r.atoms[$0].atomicNumber]!, -degR[$0]!) < (counts[r.atoms[$1].atomicNumber]!, -degR[$1]!) }) where !seen.contains(s) {
            var q = [s]; seen.insert(s); var h = 0
            while h < q.count {
                let u = q[h]; h += 1; order.append(u)
                for v in adjR[u].sorted() where !seen.contains(v) { seen.insert(v); q.append(v) }
            }
        }
        var rToM: [Int: Int] = [:]
        var usedM = Set<Int>()
        var count = 0
        // At most 1.5 s once there is a mapping, 5 s to find the first: boxes of many identical molecules have
        // factorially many partial mappings, and none may work out.
        let start = Date()
        var ticks = 0
        /// Atoms of `m` that can stand for the k-th reference atom, given what is mapped so far.
        func candidates(_ k: Int) -> [Int] {
            let ri = order[k]
            let z = r.atoms[ri].atomicNumber, d = degR[ri]!
            let mappedNbrs = adjR[ri].compactMap { rToM[$0] }
            let pool = mappedNbrs.first.map { Array(adjM[$0]) } ?? ma
            return pool.filter { mi in
                guard !usedM.contains(mi), m.atoms[mi].atomicNumber == z, degM[mi] == d,
                      // every mapped neighbour of ri must be a neighbour of mi, and vice versa
                      mappedNbrs.allSatisfy({ adjM[mi].contains($0) }) else { return false }
                return adjM[mi].filter { usedM.contains($0) }.count == mappedNbrs.count
            }
        }
        guard !order.isEmpty else { found([:]); return }
        // An explicit stack: one level per atom would overflow a thread's stack on a protein.
        var levels: [(candidates: [Int], next: Int, placed: Int?)] = [(candidates(0), 0, nil)]
        while !levels.isEmpty {
            let k = levels.count - 1
            if let mi = levels[k].placed { rToM[order[k]] = nil; usedM.remove(mi); levels[k].placed = nil }
            ticks += 1
            if count >= limit || (ticks & 63 == 0 && Date().timeIntervalSince(start) > (count > 0 ? 1.5 : 5)) { return }
            guard levels[k].next < levels[k].candidates.count else { levels.removeLast(); continue }
            let mi = levels[k].candidates[levels[k].next]
            levels[k].next += 1
            levels[k].placed = mi
            rToM[order[k]] = mi; usedM.insert(mi)
            if k + 1 == order.count {
                count += 1
                var out: [Int: Int] = [:]
                for (rr, mm) in rToM { out[mm] = rr }
                found(out)
            } else {
                levels.append((candidates(k + 1), 0, nil))
            }
        }
    }
}
