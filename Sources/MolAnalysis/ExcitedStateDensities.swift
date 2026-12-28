import Foundation
import MolSIMD
import MolCore
import MolIO

/// One natural transition orbital pair: the hole (where the electron leaves) and the electron (where it goes).
public struct NTOPair: Sendable, Equatable {
    /// Share of the excitation carried by this pair (all pairs sum to 1).
    public var weight: Double
    /// AO coefficients of the hole and electron orbitals (normalised like the MOs they are built from).
    public var hole: [Double]
    public var electron: [Double]
    public var spin: WavefunctionSurfaces.Spin
}

/// Hole/electron analysis of one excited state from its printed orbital-pair amplitudes.
public struct ExcitationAnalysis: Sendable, Equatable {
    /// Largest weight first.
    public var pairs: [NTOPair]
    /// Fraction of a full excitation the printed amplitudes account for before renormalising (Gaussian prints
    /// |c| > 0.1, so a few per cent may be missing; 1 for closed-shell states printed in full).
    public var printedFraction: Double
}

/// Excited-state densities built from TD-DFT/CIS amplitudes and the MOs.
///
/// The amplitudes T(i→a) form an occupied × virtual matrix. Its singular value decomposition gives the natural
/// transition orbitals: T = Σₖ σₖ uₖ vₖᵀ, hole NTO k = Σᵢ uₖᵢ φᵢ, electron NTO k = Σₐ vₖₐ φₐ, weight σₖ² (normalised to
/// sum 1). The hole and electron densities are ρ_h = Σₖ σₖ² |hole k|² and ρ_e = Σₖ σₖ² |electron k|², and the
/// difference (excited minus ground) density is ρ_e − ρ_h. These are the diagonal (one-particle) parts, the usual
/// pictures for assigning a state (π→π*, n→π*, charge transfer).
public enum ExcitedStateDensities {
    public enum Kind: String, CaseIterable, Sendable { case difference, hole, electron }

    public static func analyse(_ wf: Wavefunction, amplitudes: [ExcitationAmplitude]) -> ExcitationAnalysis? {
        let nbf = wf.basis.functionCount
        var pairs: [NTOPair] = []
        let total = amplitudes.reduce(0) { $0 + $1.coefficient * $1.coefficient }
        guard total > 1e-12 else { return nil }
        // Restricted closed-shell programs normalise Σc² to ½ (Gaussian) or 1 (ORCA); either way the shares are relative.
        let spins: [ExcitationAmplitude.Spin?] = amplitudes.contains { $0.spin != nil } ? [.alpha, .beta] : [nil]
        for sp in spins {
            let amps = amplitudes.filter { $0.spin == sp }
            guard !amps.isEmpty else { continue }
            let set = (sp == .beta ? wf.beta : nil) ?? wf.alpha
            let occ = Array(Set(amps.map(\.from))).sorted(), vir = Array(Set(amps.map(\.to))).sorted()
            guard occ.allSatisfy({ $0 >= 1 && $0 <= set.orbitalCount }), vir.allSatisfy({ $0 >= 1 && $0 <= set.orbitalCount }) else { return nil }
            let io = Dictionary(uniqueKeysWithValues: occ.enumerated().map { ($0.element, $0.offset) })
            let iv = Dictionary(uniqueKeysWithValues: vir.enumerated().map { ($0.element, $0.offset) })
            let no = occ.count, nv = vir.count
            var T = [Double](repeating: 0, count: no * nv)
            for a in amps { T[io[a.from]! * nv + iv[a.to]!] += a.coefficient / total.squareRoot() }
            // A = T Tᵀ (no × no): eigenvectors u, eigenvalues σ².
            var A = [Double](repeating: 0, count: no * no)
            for i in 0..<no {
                for j in 0..<no {
                    var sum = 0.0
                    for k in 0..<nv { sum += T[i * nv + k] * T[j * nv + k] }
                    A[i * no + j] = sum
                }
            }
            let (vals, vecs) = jacobiEigen(A, n: no)
            for (k, lam) in vals.enumerated() where lam > 1e-6 {
                let u = (0..<no).map { vecs[$0 * no + k] }
                let s = lam.squareRoot()
                // v = Tᵀ u / σ (written out: one long closure is too much for older type checkers).
                var v = [Double](repeating: 0, count: nv)
                for col in 0..<nv {
                    var sum = 0.0
                    for row in 0..<no { sum += T[row * nv + col] * u[row] }
                    v[col] = sum / s
                }
                var hole = [Double](repeating: 0, count: nbf), elec = [Double](repeating: 0, count: nbf)
                for (i, mo) in occ.enumerated() where u[i] != 0 { let c = set.orbital(mo - 1); for mu in 0..<nbf { hole[mu] += u[i] * c[c.startIndex + mu] } }
                for (a, mo) in vir.enumerated() where v[a] != 0 { let c = set.orbital(mo - 1); for mu in 0..<nbf { elec[mu] += v[a] * c[c.startIndex + mu] } }
                // Phase: largest hole coefficient positive, so pictures don't flip between states.
                if let big = hole.indices.max(by: { abs(hole[$0]) < abs(hole[$1]) }), hole[big] < 0 {
                    hole = hole.map { -$0 }; elec = elec.map { -$0 }
                }
                pairs.append(NTOPair(weight: lam, hole: hole, electron: elec, spin: sp == .beta ? .beta : .alpha))
            }
        }
        guard !pairs.isEmpty else { return nil }
        let w = pairs.reduce(0) { $0 + $1.weight }
        for k in pairs.indices { pairs[k].weight /= w }
        pairs.sort { $0.weight > $1.weight }
        // Closed shell: Gaussian's Σc² is ½ for a singlet, so twice the sum is the printed fraction.
        let closedShellScale = spins == [nil] && total < 0.75 ? 2.0 : 1.0
        return ExcitationAnalysis(pairs: pairs, printedFraction: min(1, total * closedShellScale))
    }

    /// Hole, electron or difference density (e/Bohr³ per excitation) on a grid.
    public static func densityGrid(_ a: ExcitationAnalysis, _ wf: Wavefunction, kind: Kind, grid: GridSpec,
                                   isCancelled: (@Sendable () -> Bool)? = nil, progress: GridProgress? = nil) -> VolumeGrid? {
        var orbs: [[Double]] = [], w: [Double] = []
        for p in a.pairs {
            if kind != .electron { orbs.append(p.hole); w.append(kind == .difference ? -p.weight : p.weight) }
            if kind != .hole { orbs.append(p.electron); w.append(p.weight) }
        }
        let cancel = isCancelled ?? progress.map { p in { @Sendable in p.isCancelled } }
        return OrbitalEvaluator(wavefunction: wf).evaluate(.orbitalDensity(orbitals: orbs, weights: w), on: grid, isCancelled: cancel, progress: progress)
    }

    /// One NTO (hole or electron of pair `k`) on a grid.
    public static func ntoGrid(_ a: ExcitationAnalysis, _ wf: Wavefunction, pair k: Int, electron: Bool, grid: GridSpec, progress: GridProgress? = nil) -> VolumeGrid? {
        guard a.pairs.indices.contains(k) else { return nil }
        let ev = OrbitalEvaluator(wavefunction: wf)
        let c = electron ? a.pairs[k].electron : a.pairs[k].hole
        let cancel: (@Sendable () -> Bool)? = progress.map { p in { @Sendable in p.isCancelled } }
        if let g = ev.evaluateOrbitalFast(c, on: grid, isCancelled: cancel, progress: progress) { return g }
        return progress?.isCancelled == true ? nil : ev.evaluate(.orbital(c), on: grid)
    }

    /// Centroid (Å) of the positive part of a grid.
    public static func centroid(_ g: VolumeGrid) -> Vec3? {
        let nx = g.counts[0], ny = g.counts[1], nz = g.counts[2]
        var s = Vec3.zero, w = 0.0
        for i in 0..<nx { for j in 0..<ny { for k in 0..<nz {
            let v = Double(g.values[(i * ny + j) * nz + k])
            guard v > 0 else { continue }
            s += v * (g.origin + Double(i) * g.axes[0] + Double(j) * g.axes[1] + Double(k) * g.axes[2]); w += v
        } } }
        return w > 0 ? s / w : nil
    }

    /// Eigenvalues (descending) and column eigenvectors of a symmetric n×n matrix: cyclic Jacobi when small, tridiagonal
    /// reduction and QL beyond (Jacobi needs several sweeps of n³ operations).
    static func jacobiEigen(_ m: [Double], n: Int) -> ([Double], [Double]) {
        if n > 40, let r = SymmetricEigen.decompose(m, n: n) {
            var vecs = [Double](repeating: 0, count: n * n)
            for k in 0..<n { for i in 0..<n { vecs[i * n + (n - 1 - k)] = r.vectors[k * n + i] } }
            return (r.values.reversed(), vecs)
        }
        var a = m
        var v = [Double](repeating: 0, count: n * n)
        for i in 0..<n { v[i * n + i] = 1 }
        for _ in 0..<100 {
            var off = 0.0
            for p in 0..<n { for q in (p + 1)..<max(p + 1, n) { off += a[p * n + q] * a[p * n + q] } }
            if off < 1e-22 { break }
            for p in 0..<n { for q in (p + 1)..<max(p + 1, n) {
                let apq = a[p * n + q]
                guard abs(apq) > 1e-300 else { continue }
                let theta = (a[q * n + q] - a[p * n + p]) / (2 * apq)
                let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
                let c = 1 / (t * t + 1).squareRoot(), s = t * c
                for k in 0..<n {
                    let akp = a[k * n + p], akq = a[k * n + q]
                    a[k * n + p] = c * akp - s * akq; a[k * n + q] = s * akp + c * akq
                }
                for k in 0..<n {
                    let apk = a[p * n + k], aqk = a[q * n + k]
                    a[p * n + k] = c * apk - s * aqk; a[q * n + k] = s * apk + c * aqk
                }
                for k in 0..<n {
                    let vkp = v[k * n + p], vkq = v[k * n + q]
                    v[k * n + p] = c * vkp - s * vkq; v[k * n + q] = s * vkp + c * vkq
                }
            } }
        }
        let order = (0..<n).sorted { a[$0 * n + $0] > a[$1 * n + $1] }
        let vals = order.map { a[$0 * n + $0] }
        var vecs = [Double](repeating: 0, count: n * n)
        for (col, k) in order.enumerated() { for r in 0..<n { vecs[r * n + col] = v[r * n + k] } }
        return (vals, vecs)
    }
}

extension WavefunctionSurfaces {
    /// Total or spin density grid, from the file's density matrix when it has one (correct for ROHF and
    /// post-HF densities), else from the occupied MOs.
    public static func fileDensityGrid(_ wf: Wavefunction, spin: Bool, grid: GridSpec, isCancelled: (@Sendable () -> Bool)? = nil, progress: GridProgress? = nil) -> VolumeGrid? {
        let isCancelled = isCancelled ?? progress.map { p in { @Sendable in p.isCancelled } }
        return OrbitalEvaluator(wavefunction: wf).evaluate(fileDensityField(wf, spin: spin), on: grid, isCancelled: isCancelled, progress: progress)
    }

    /// The field `fileDensityGrid` evaluates.
    static func fileDensityField(_ wf: Wavefunction, spin: Bool) -> OrbitalEvaluator.Field {
        let n = wf.basis.functionCount
        if let packed = spin ? wf.spinDensity : wf.totalDensity, packed.count == n * (n + 1) / 2 {
            var full = [Double](repeating: 0, count: n * n)
            var k = 0
            for i in 0..<n { for j in 0...i { full[i * n + j] = packed[k]; full[j * n + i] = packed[k]; k += 1 } }
            return .densityMatrix(full)
        }
        let (o, w) = weightedOrbitals(wf, spin ? .spin : .total)
        return .orbitalDensity(orbitals: o, weights: w)
    }

    /// True when the wavefunction has unpaired electrons (a spin density is worth drawing).
    public static func hasSpin(_ wf: Wavefunction) -> Bool {
        wf.alphaElectrons != wf.betaElectrons || (wf.spinDensity?.contains { abs($0) > 1e-8 } ?? false)
    }
}
