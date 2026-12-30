import Foundation
import MolCore
import MolIO

/// What each orbital is made of: Mulliken shares by atom and angular momentum, Σ_{μ∈A} c_μ (S c)_μ. Negative
/// shares (diffuse functions can give them) are dropped and the rest scaled to 100 %, which is fine for naming the
/// main contributors, as here.
public enum OrbitalComposition {
    public struct Share: Sendable, Equatable {
        public var atom: Int          // 0-based
        public var fraction: Double   // 0…1
        /// Dominant angular momentum of this atom's part (0 s, 1 p, 2 d, …).
        public var l: Int
    }

    /// Shares of every orbital of `spin` (beta falls back to alpha), largest first, those under `minimum` left out.
    /// A negative `minimum` keeps the negative Mulliken shares too, so that the shares are those of the population analysis.
    public static func shares(_ wf: Wavefunction, spin: WavefunctionSurfaces.Spin = .alpha, minimum: Double = 0.05,
                              isCancelled: (@Sendable () -> Bool)? = nil) -> [[Share]] {
        let set = spin == .beta ? (wf.beta ?? wf.alpha) : wf.alpha
        let n = set.basisCount, m = set.orbitalCount
        guard n > 0, m > 0 else { return [] }
        let basis = AnalysisBasis(wf.basis)
        let S = AOIntegrals.overlap(basis)
        guard S.count == n * n, basis.functionCount == n else { return [] }
        if let isCancelled, isCancelled() { return [] }
        var atoms: [Int] = [], ls: [Int] = []
        for s in basis.shells {
            if s.isSP { atoms += Array(repeating: s.atomIndex, count: 4); ls += [0, 1, 1, 1] }
            else { atoms += Array(repeating: s.atomIndex, count: s.functionCount); ls += Array(repeating: s.l, count: s.functionCount) }
        }
        let nAtoms = (atoms.max() ?? -1) + 1, nL = (ls.max() ?? 0) + 1
        // SC: columns are orbitals (coefficients are stored orbital-major, i.e. C is m × n row-major).
        var SC = [Double](repeating: 0, count: m * n)
        PortableLA.gemmParallel(m: m, n: n, k: n, set.coefficients, S, &SC)   // S is symmetric
        var out = [[Share]](repeating: [], count: m)
        for i in 0..<m {
            var byAtomL = [Double](repeating: 0, count: nAtoms * nL)
            let base = i * n
            for mu in 0..<n { byAtomL[atoms[mu] * nL + ls[mu]] += set.coefficients[base + mu] * SC[base + mu] }
            var shares: [Share] = []
            var total = 0.0
            for a in 0..<nAtoms {
                var t = 0.0, bestL = 0, bestV = -Double.infinity
                for l in 0..<nL { let v = byAtomL[a * nL + l]; t += v; if v > bestV { bestV = v; bestL = l } }
                if t > 0 || minimum < 0 { shares.append(Share(atom: a, fraction: t, l: bestL)); total += t }
            }
            guard total > 0 else { continue }
            shares = shares.map { Share(atom: $0.atom, fraction: $0.fraction / total, l: $0.l) }
                .filter { $0.fraction >= minimum }.sorted { $0.fraction > $1.fraction }
            out[i] = shares
        }
        return out
    }

    /// "O1 62 % p, H3 21 % s".
    public static func describe(_ shares: [Share], atomicNumbers z: [Int], limit: Int = 4) -> String {
        let letters = ["s", "p", "d", "f", "g", "h"]
        return shares.prefix(limit).map { s in
            let el = s.atom < z.count ? Elements.symbol(z[s.atom]) : "X"
            return String(format: "%@%d %.0f %% %@", el, s.atom + 1, s.fraction * 100, s.l < letters.count ? letters[s.l] : "?")
        }.joined(separator: ", ")
    }
}
