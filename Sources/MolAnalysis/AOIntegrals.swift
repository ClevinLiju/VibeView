import Foundation
import Accelerate
import simd
import MolCore
import MolIO

/// One-electron integrals over the contracted AO basis exactly as `OrbitalEvaluator` defines it (same primitive
/// and contraction normalization, Cartesian components each normalized, pure shells as normalized real solid
/// harmonics; see BasisFunctions.swift). Matrices are full n×n, row-major, in atomic units.
///
/// Overlap and dipole integrals use the McMurchie–Davidson Hermite expansion shared with the ESP code:
///   ⟨a|b⟩      = (π/p)^{3/2} E^{ij}_0 E^{kl}_0 E^{mn}_0
///   ⟨a|x|b⟩    = (π/p)^{3/2} (E^{ij}_1 + P_x E^{ij}_0) E^{kl}_0 E^{mn}_0      (origin at 0)
public enum AOIntegrals {
    /// A shell split into a single angular momentum (SP → s + p) with its AO offset.
    struct SubShell {
        var center: Vec3
        var atom: Int
        var l: Int
        var exps: [Double]
        var d: [Double]
        var mono: [(Int, Int, Int)]
        var w: [Double]   // [function][monomial]
        var nf: Int
        var off: Int
    }

    static func subShells(_ basis: AnalysisBasis) -> (subs: [SubShell], n: Int) {
        var subs: [SubShell] = []
        var off = 0
        for s in basis.shells {
            let ps = BasisPreparation.prepare(s)
            if let sr = ps.sRadial {
                subs.append(SubShell(center: s.center, atom: s.atomIndex, l: 0, exps: s.exponents, d: sr, mono: [(0, 0, 0)], w: [1], nf: 1, off: off))
                off += 1
            }
            subs.append(SubShell(center: s.center, atom: s.atomIndex, l: ps.l, exps: s.exponents, d: ps.radial,
                                 mono: ps.monomials, w: ps.transform, nf: ps.lFunctionCount, off: off))
            off += ps.lFunctionCount
        }
        return (subs, off)
    }

    /// Atom (0-based) of each basis function.
    public static func functionAtoms(_ basis: AnalysisBasis) -> [Int] {
        var out: [Int] = []
        for s in basis.shells { out += Array(repeating: s.atomIndex, count: s.functionCount) }
        return out
    }

    /// Overlap matrix S.
    public static func overlap(_ basis: AnalysisBasis) -> [Double] { compute(basis, dipole: false).s }

    /// Overlap S and the dipole matrices ⟨μ|x|ν⟩, ⟨μ|y|ν⟩, ⟨μ|z|ν⟩ about the coordinate origin (Bohr).
    public static func overlapAndDipole(_ basis: AnalysisBasis) -> (s: [Double], x: [Double], y: [Double], z: [Double]) {
        let r = compute(basis, dipole: true)
        return (r.s, r.x, r.y, r.z)
    }

    static func compute(_ basis: AnalysisBasis, dipole: Bool) -> (s: [Double], x: [Double], y: [Double], z: [Double]) {
        let (subs, n) = subShells(basis)
        var S = [Double](repeating: 0, count: n * n)
        var X = dipole ? S : [], Y = dipole ? S : [], Z = dipole ? S : []
        // Shell pairs are independent: compute them in parallel, each writing its own (disjoint) blocks.
        var pairs: [(Int, Int)] = []
        for a in subs.indices { for b in a..<subs.count { pairs.append((a, b)) } }
        let piPow = { (p: Double) in pow(Double.pi / p, 1.5) }
        S.withUnsafeMutableBufferPointer { sb in X.withUnsafeMutableBufferPointer { xb in
        Y.withUnsafeMutableBufferPointer { yb in Z.withUnsafeMutableBufferPointer { zb in
            let sp = sb.baseAddress!, xp = xb.baseAddress, yp = yb.baseAddress, zp = zb.baseAddress
            let chunk = 32
            let nChunks = (pairs.count + chunk - 1) / chunk
            DispatchQueue.concurrentPerform(iterations: nChunks) { c in
                for pi in (c * chunk)..<min(pairs.count, (c + 1) * chunk) {
                    let (ia, ib) = pairs[pi]
                    let A = subs[ia], B = subs[ib]
                    let nmA = A.mono.count, nmB = B.mono.count
                    var Ms = [Double](repeating: 0, count: nmA * nmB)
                    var Mx = dipole ? Ms : [], My = dipole ? Ms : [], Mz = dipole ? Ms : []
                    let AB = A.center - B.center
                    let ab2 = simd_length_squared(AB)
                    let L1 = A.l + B.l + 1, nb = B.l + 1
                    var any = false
                    for (i, ea) in A.exps.enumerated() {
                        for (j, eb) in B.exps.enumerated() {
                            let p = ea + eb, mu = ea * eb / p
                            if mu * ab2 > 46 { continue }   // e^{-46} ≈ 1e-20
                            let pref = A.d[i] * B.d[j] * piPow(p)
                            if pref == 0 { continue }
                            any = true
                            let P = (ea * A.center + eb * B.center) / p
                            let Ex = hermiteETable(A.l, B.l, p, P.x - A.center.x, P.x - B.center.x, mu, AB.x)
                            let Ey = hermiteETable(A.l, B.l, p, P.y - A.center.y, P.y - B.center.y, mu, AB.y)
                            let Ez = hermiteETable(A.l, B.l, p, P.z - A.center.z, P.z - B.center.z, mu, AB.z)
                            for (k, ma) in A.mono.enumerated() {
                                for (k2, mb) in B.mono.enumerated() {
                                    let bx = (ma.0 * nb + mb.0) * L1, by = (ma.1 * nb + mb.1) * L1, bz = (ma.2 * nb + mb.2) * L1
                                    let x0 = Ex[bx], y0 = Ey[by], z0 = Ez[bz]
                                    Ms[k * nmB + k2] += pref * x0 * y0 * z0
                                    if dipole {
                                        let x1 = ma.0 + mb.0 > 0 ? Ex[bx + 1] : 0
                                        let y1 = ma.1 + mb.1 > 0 ? Ey[by + 1] : 0
                                        let z1 = ma.2 + mb.2 > 0 ? Ez[bz + 1] : 0
                                        Mx[k * nmB + k2] += pref * (x1 + P.x * x0) * y0 * z0
                                        My[k * nmB + k2] += pref * x0 * (y1 + P.y * y0) * z0
                                        Mz[k * nmB + k2] += pref * x0 * y0 * (z1 + P.z * z0)
                                    }
                                }
                            }
                        }
                    }
                    guard any else { continue }
                    // AO block = W_A M W_Bᵀ, written to both triangles.
                    func store(_ M: [Double], _ out: UnsafeMutablePointer<Double>) {
                        for f in 0..<A.nf {
                            for g in 0..<B.nf {
                                var v = 0.0
                                for k in 0..<nmA {
                                    let wa = A.w[f * nmA + k]; if wa == 0 { continue }
                                    for k2 in 0..<nmB {
                                        let wb = B.w[g * nmB + k2]; if wb == 0 { continue }
                                        v += wa * M[k * nmB + k2] * wb
                                    }
                                }
                                let r = A.off + f, c = B.off + g
                                out[r * n + c] = v; out[c * n + r] = v
                            }
                        }
                    }
                    store(Ms, sp)
                    if dipole { store(Mx, xp!); store(My, yp!); store(Mz, zp!) }
                }
            }
        } } } }
        return (S, X, Y, Z)
    }
}

/// Small dense linear-algebra helpers (row-major n×n) on top of CBLAS.
public enum DenseMatrix {
    /// C = A · B.
    public static func multiply(_ a: [Double], _ b: [Double], n: Int) -> [Double] {
        var c = [Double](repeating: 0, count: n * n)
        guard n > 0 else { return c }
        cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(n), Int32(n), Int32(n), 1, a, Int32(n), b, Int32(n), 0, &c, Int32(n))
        return c
    }

    /// Principal square root of a symmetric positive-definite matrix and its inverse, by the coupled
    /// (inverse-free) Newton–Schulz iteration on S/c with c ≥ λ_max (Gershgorin bound), so every eigenvalue is
    /// in (0, 1] and the iteration converges. Returns nil if it does not converge (singular / indefinite S).
    public static func sqrtAndInverseSqrt(_ s: [Double], n: Int, maxIterations: Int = 200) -> (sqrt: [Double], invSqrt: [Double])? {
        guard n > 0 else { return ([], []) }
        var c = 0.0
        for i in 0..<n { var r = 0.0; for j in 0..<n { r += abs(s[i * n + j]) }; c = max(c, r) }
        guard c > 0 else { return nil }
        var Y = s.map { $0 / c }
        var Z = [Double](repeating: 0, count: n * n)
        for i in 0..<n { Z[i * n + i] = 1 }
        var T = [Double](repeating: 0, count: n * n), tmp = T
        var previous = Double.infinity
        for _ in 0..<maxIterations {
            // T = (3I − Z·Y) / 2
            cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(n), Int32(n), Int32(n), -0.5, Z, Int32(n), Y, Int32(n), 0, &T, Int32(n))
            var dev = 0.0
            for i in 0..<n {
                T[i * n + i] += 1.5
                for j in 0..<n { dev = max(dev, abs(T[i * n + j] - (i == j ? 1 : 0))) }
            }
            if !dev.isFinite { return nil }
            cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(n), Int32(n), Int32(n), 1, Y, Int32(n), T, Int32(n), 0, &tmp, Int32(n))
            swap(&Y, &tmp)
            cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(n), Int32(n), Int32(n), 1, T, Int32(n), Z, Int32(n), 0, &tmp, Int32(n))
            swap(&Z, &tmp)
            // Converged, or stagnated at round-off level.
            if dev < 1e-13 || (dev < 1e-9 && dev >= previous) {
                let sc = c.squareRoot()
                return (Y.map { $0 * sc }, Z.map { $0 / sc })
            }
            previous = dev
        }
        return nil
    }
}
