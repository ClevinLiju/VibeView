import Foundation
import Accelerate
import MolCore
import MolIO

/// Localised orbitals followed along a reaction path (IRC, scan or optimisation frames), after the idea of
/// G. Knizia and J. E. M. N. Klein, Angew. Chem. Int. Ed. 54, 5518 (2015): with intrinsic bond orbitals at every
/// frame, each orbital is matched to the one in the next frame it overlaps most, so it can be watched as bonds form
/// and break. Orbitals whose atom populations change most along the path are the ones taking part in the reaction;
/// the rest are spectators.
public enum PathOrbitals {
    public struct Track: Sendable, Equatable {
        /// Index (0-based) of this orbital among each frame's localised orbitals.
        public var orbitalInFrame: [Int]
        /// Largest change of its atom populations from the first frame, ½ Σ_A |n_A(f) − n_A(0)| (0 to 1 electron
        /// pair moved).
        public var change: Double
        /// Name at the first and the last frame ("C1–O2 bond", "O2 lone pair").
        public var startLabel: String
        public var endLabel: String
        public var title: String { startLabel == endLabel ? startLabel : "\(startLabel) → \(endLabel)" }
    }

    public struct Result: Sendable {
        /// Localised orbitals per frame; their coefficients' signs are made continuous along each track, and the
        /// frame wavefunctions carry them as the occupied orbitals.
        public var frames: [OrbitalLocalization.Result]
        /// Tracks, the most changing first.
        public var tracks: [Track]
    }

    /// Overlap between the orbitals of two frames, ⟨a_i|b_j⟩ (rows: a's orbitals, columns: b's), over both
    /// frames' AO bases at their own geometries.
    static func crossOverlap(_ a: OrbitalLocalization.Result, _ b: OrbitalLocalization.Result) -> [[Double]] {
        let ba = AnalysisBasis(a.wavefunction.basis), bb = AnalysisBasis(b.wavefunction.basis)
        let na = ba.functionCount, nb = bb.functionCount
        let both = AnalysisBasis(shells: ba.shells + bb.shells)
        let nt = na + nb
        let S = AOIntegrals.overlap(both)
        let ma = a.orbitals.count, mb = b.orbitals.count
        // Sab (na × nb) · Cb (nb × mb), then Caᵀ (ma × na) · that.
        var Sab = [Double](repeating: 0, count: na * nb)
        for r in 0..<na { for c in 0..<nb { Sab[r * nb + c] = S[r * nt + na + c] } }
        var Cb = [Double](repeating: 0, count: nb * mb)
        for (j, o) in b.orbitals.enumerated() { for mu in 0..<nb { Cb[mu * mb + j] = o.coefficients[mu] } }
        var Ca = [Double](repeating: 0, count: ma * na)
        for (i, o) in a.orbitals.enumerated() { for mu in 0..<na { Ca[i * na + mu] = o.coefficients[mu] } }
        var T = [Double](repeating: 0, count: na * mb)
        cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(na), Int32(mb), Int32(nb), 1, Sab, Int32(nb), Cb, Int32(mb), 0, &T, Int32(mb))
        var O = [Double](repeating: 0, count: ma * mb)
        cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(ma), Int32(mb), Int32(na), 1, Ca, Int32(na), T, Int32(mb), 0, &O, Int32(mb))
        return (0..<ma).map { i in Array(O[(i * mb)..<((i + 1) * mb)]) }
    }

    /// One-to-one matching of rows to columns by largest |overlap| first (greedy; ties between near-degenerate
    /// orbitals are broken by the larger overlap). Returns column per row.
    static func match(_ O: [[Double]]) -> [Int] {
        let m = O.count
        var pairs: [(Double, Int, Int)] = []
        for i in 0..<m { for j in O[i].indices { pairs.append((abs(O[i][j]), i, j)) } }
        pairs.sort { $0.0 > $1.0 }
        var row = [Int](repeating: -1, count: m), colUsed = Set<Int>()
        for (_, i, j) in pairs where row[i] < 0 && !colUsed.contains(j) { row[i] = j; colUsed.insert(j) }
        return row
    }

    /// Follows the localised orbitals of consecutive frames (same molecule, same occupied count).
    public static func track(_ input: [OrbitalLocalization.Result], isCancelled: (@Sendable () -> Bool)? = nil) -> Result? {
        guard var frames = Optional(input), let first = frames.first,
              frames.allSatisfy({ $0.orbitals.count == first.orbitals.count }), !first.orbitals.isEmpty else { return nil }
        let m = first.orbitals.count
        // path[t][f]: orbital of track t at frame f.
        var path = (0..<m).map { [$0] }
        for f in 1..<max(frames.count, 1) where frames.count > 1 {
            if let isCancelled, isCancelled() { return nil }
            let O = crossOverlap(frames[f - 1], frames[f])
            let col = match(O)
            for t in 0..<m {
                let prev = path[t][f - 1], next = col[prev]
                path[t].append(next)
                // Keep the phase continuous: flip the next frame's orbital when it overlaps negatively.
                if O[prev][next] < 0 { flip(&frames[f], orbital: next) }
            }
        }
        func pops(_ o: OrbitalLocalization.Orbital) -> [Int: Double] {
            var d: [Int: Double] = [:]; for p in o.atoms { d[p.atom] = p.population }; return d
        }
        var tracks: [Track] = []
        for t in 0..<m {
            let p0 = pops(frames[0].orbitals[path[t][0]])
            var change = 0.0
            for f in frames.indices {
                let pf = pops(frames[f].orbitals[path[t][f]])
                let d = Set(p0.keys).union(pf.keys).reduce(0.0) { $0 + abs((pf[$1] ?? 0) - (p0[$1] ?? 0)) }
                change = max(change, d / 2)
            }
            tracks.append(Track(orbitalInFrame: path[t], change: change,
                                startLabel: frames[0].orbitals[path[t][0]].label,
                                endLabel: frames[frames.count - 1].orbitals[path[t].last!].label))
        }
        tracks.sort { $0.change > $1.change }
        return Result(frames: frames, tracks: tracks)
    }

    /// Negates orbital `k` of a frame (its coefficients and the wavefunction's occupied column).
    static func flip(_ r: inout OrbitalLocalization.Result, orbital k: Int) {
        r.orbitals[k].coefficients = r.orbitals[k].coefficients.map { -$0 }
        let n = r.wavefunction.alpha.basisCount
        for mu in 0..<n { r.wavefunction.alpha.coefficients[k * n + mu] = r.orbitals[k].coefficients[mu] }
    }
}
