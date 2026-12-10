import Foundation
import MolSIMD
import MolCore
import MolIO

// Density, its gradient and the kinetic energy density on a grid, for real-space bonding analysis (macOS 6dae04d):
//   ρ = Σ_i w_i ψ_i²,   ∇ρ = 2 Σ_i w_i ψ_i ∇ψ_i,   τ = ½ Σ_i w_i |∇ψ_i|²
// with analytic basis-function gradients (∂/∂x [x^a y^b z^c Σ_p d_p e^{-α_p r²}] = a x^{a-1}… R + x^a… · x · Σ_p d_p(−2α_p) e^{-α_p r²}).
// macOS evaluates them on the GPU (Metal). Windows has no Metal: `densityDerivativeGrid` runs on the CPU, grid line by
// grid line on every core — basis values and gradients of a line in one pass (shells beyond their cutoff skipped), the
// orbitals of both spin sets from one zero-skipping product (PortableLA.gemm), then ρ, ∇ρ, τ per spin.
// `cpuFields(orbitals:atBohr:)` is the point-by-point double-precision reference the checks compare with.
//
// ELF (Becke & Edgecombe, J. Chem. Phys. 92, 5397 (1990)), spin-polarised form:
//   D = Σ_σ [τ_σ − |∇ρ_σ|²/(8ρ_σ)],  D0 = (3/10)(6π²)^{2/3} Σ_σ ρ_σ^{5/3},  ELF = 1/(1 + (D/D0)²)
// NCI (Johnson et al., J. Am. Chem. Soc. 132, 6498 (2010)):
//   s = |∇ρ| / (2(3π²)^{1/3} ρ^{4/3}), coloured by sign(λ₂)ρ, λ₂ the middle eigenvalue of the density Hessian
//   (here from central differences of the analytic ∇ρ grid).

public struct DensityFields: Sendable {
    public var spec: GridSpec
    /// Per spin set (alpha, beta); restricted wavefunctions repeat the alpha set. Values per point, cube order.
    public var rho: [[Float]], gx: [[Float]], gy: [[Float]], gz: [[Float]], tau: [[Float]]

    public var pointCount: Int { spec.pointCount }

    func total(_ a: [[Float]], _ k: Int) -> Float { a[0][k] + a[1][k] }
}

public enum RealSpaceAnalysis {
    // MARK: Fields

    /// ρ, ∇ρ and τ per spin set on `grid` (Å), on the CPU (all cores). Nil when cancelled.
    public static func fields(_ wf: Wavefunction, grid: GridSpec, isCancelled: (@Sendable () -> Bool)? = nil,
                              progress: GridProgress? = nil) -> DensityFields? {
        let ev = OrbitalEvaluator(wavefunction: wf)
        let nA = wf.alphaElectrons, nB = wf.betaElectrons
        let a = (0..<min(nA, wf.alpha.orbitalCount)).map { Array(wf.alpha.orbital($0)) }
        let bset = wf.beta ?? wf.alpha
        let b = (0..<min(nB, bset.orbitalCount)).map { Array(bset.orbital($0)) }
        let sets: [[[Double]]] = wf.beta == nil && nA == nB ? [a] : [a, b]
        guard var out = ev.densityDerivativeGrid(sets: sets, grid: grid, isCancelled: isCancelled, progress: progress) else { return nil }
        if out.count == 1 { out.append(out[0]) }
        return DensityFields(spec: grid, rho: out.map(\.r), gx: out.map(\.x), gy: out.map(\.y), gz: out.map(\.z), tau: out.map(\.t))
    }

    // MARK: ELF

    /// ELF on the grid. In the outer tails (ρ < `fade`), where one orbital dominates and ELF tends to 1 without
    /// meaning anything, it is faded smoothly to 0 (fully kept from 4×`fade`, see `tailFactor`), so isosurfaces show
    /// shells, bonds and lone pairs instead of the edge of the molecule. `fade: 0` gives the raw function.
    public static func elf(_ f: DensityFields, fade: Double = 5e-4) -> VolumeGrid {
        let c = 0.3 * pow(6 * Double.pi * Double.pi, 2.0 / 3.0)
        let n = f.pointCount
        var v = [Float](repeating: 0, count: n)
        let chunk = 16_384
        let r0 = f.rho[0], r1 = f.rho[1], x0 = f.gx[0], x1 = f.gx[1], y0 = f.gy[0], y1 = f.gy[1], z0 = f.gz[0], z1 = f.gz[1]
        let t0 = f.tau[0], t1 = f.tau[1]
        v.withUnsafeMutableBufferPointer { vb in
            let vp = vb.baseAddress!
            DispatchQueue.concurrentPerform(iterations: (n + chunk - 1) / chunk) { part in
                for k in (part * chunk)..<min(n, (part + 1) * chunk) {
                    var D = 0.0, D0 = 0.0
                    for s in 0..<2 {
                        let r = Double(s == 0 ? r0[k] : r1[k])
                        guard r > 1e-10 else { continue }
                        let gx = Double(s == 0 ? x0[k] : x1[k]), gy = Double(s == 0 ? y0[k] : y1[k]), gz = Double(s == 0 ? z0[k] : z1[k])
                        D += Double(s == 0 ? t0[k] : t1[k]) - (gx * gx + gy * gy + gz * gz) / (8 * r)
                        D0 += c * pow(r, 5.0 / 3.0)
                    }
                    guard D0 > 1e-12 else { vp[k] = 0; continue }
                    let chi = max(D, 0) / D0
                    vp[k] = Float(tailFactor(Double(r0[k] + r1[k]), fade: fade) / (1 + chi * chi))
                }
            }
        }
        return f.spec.volumeGrid(values: v)
    }

    /// 0 below `fade`, 1 above 4×`fade`, smoothstep between.
    static func tailFactor(_ rho: Double, fade: Double) -> Double {
        guard fade > 0 else { return 1 }
        let t = min(max((rho - fade) / (3 * fade), 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: NCI

    /// Reduced density gradient s (set to `cap` where ρ > `densityCutoff`, so covalent regions draw nothing) and
    /// sign(λ₂)ρ, both on the field grid.
    public static func nci(_ f: DensityFields, densityCutoff: Double = 0.05, cap: Float = 2) -> (s: VolumeGrid, signedRho: VolumeGrid) {
        let nx = f.spec.counts[0], ny = f.spec.counts[1], nz = f.spec.counts[2]
        let n = f.pointCount
        var rho = [Float](repeating: 0, count: n), gx = rho, gy = rho, gz = rho
        for k in 0..<n {
            rho[k] = f.total(f.rho, k); gx[k] = f.total(f.gx, k); gy[k] = f.total(f.gy, k); gz[k] = f.total(f.gz, k)
        }
        let cs = 2 * pow(3 * Double.pi * Double.pi, 1.0 / 3.0)
        // Grid axes in Bohr; derivatives along the axes → Cartesian through the inverse transpose.
        let b2a = PhysConst.angstromToBohr
        let M = simd_double3x3(columns: (f.spec.axes[0] * b2a, f.spec.axes[1] * b2a, f.spec.axes[2] * b2a))
        let Minv = M.inverse.transpose
        var s = [Float](repeating: cap, count: n), sl = [Float](repeating: 0, count: n)
        rho.withUnsafeBufferPointer { rb in gx.withUnsafeBufferPointer { xb in gy.withUnsafeBufferPointer { yb in gz.withUnsafeBufferPointer { zb in
        s.withUnsafeMutableBufferPointer { sb in sl.withUnsafeMutableBufferPointer { lb in
            let rp = rb.baseAddress!, sp = sb.baseAddress!, lp = lb.baseAddress!
            let grads = [xb.baseAddress!, yb.baseAddress!, zb.baseAddress!]
            DispatchQueue.concurrentPerform(iterations: nx) { i in
                let i0 = max(i - 1, 0), i1 = min(i + 1, nx - 1)
                for j in 0..<ny {
                    let j0 = max(j - 1, 0), j1 = min(j + 1, ny - 1)
                    for k in 0..<nz {
                        let p = (i * ny + j) * nz + k
                        let r = Double(rp[p])
                        guard r > 1e-8 else { continue }
                        let k0 = max(k - 1, 0), k1 = min(k + 1, nz - 1)
                        // ∂(∇ρ)/∂(axis) by central (one-sided at the faces) differences of the analytic gradient.
                        var H = simd_double3x3()
                        for c in 0..<3 {
                            let g = grads[c]
                            let da = Vec3(
                                i1 > i0 ? Double(g[(i1 * ny + j) * nz + k] - g[(i0 * ny + j) * nz + k]) / Double(i1 - i0) : 0,
                                j1 > j0 ? Double(g[(i * ny + j1) * nz + k] - g[(i * ny + j0) * nz + k]) / Double(j1 - j0) : 0,
                                k1 > k0 ? Double(g[p - k + k1] - g[p - k + k0]) / Double(k1 - k0) : 0)
                            let cart = Minv * da
                            H[0][c] = cart.x; H[1][c] = cart.y; H[2][c] = cart.z
                        }
                        let Hs = 0.5 * (H + H.transpose)
                        let lam2 = middleEigenvalue(Hs)
                        lp[p] = Float((lam2 < 0 ? -1 : 1) * r)
                        if r <= densityCutoff {
                            let x = Double(grads[0][p]), y = Double(grads[1][p]), z = Double(grads[2][p])
                            let g = (x * x + y * y + z * z).squareRoot()
                            sp[p] = Float(min(Double(cap), g / (cs * pow(r, 4.0 / 3.0))))
                        }
                    }
                }
            }
        } }
        } } } }
        return (f.spec.volumeGrid(values: s), f.spec.volumeGrid(values: sl))
    }

    /// Middle eigenvalue of a symmetric 3×3 matrix (closed form, Smith 1961).
    static func middleEigenvalue(_ A: simd_double3x3) -> Double {
        let a = A[0][0], b = A[1][1], c = A[2][2], d = A[1][0], e = A[2][1], f = A[2][0]
        let p1 = d * d + e * e + f * f
        if p1 < 1e-30 { return [a, b, c].sorted()[1] }
        let q = (a + b + c) / 3
        let p2 = (a - q) * (a - q) + (b - q) * (b - q) + (c - q) * (c - q) + 2 * p1
        let p = (p2 / 6).squareRoot()
        let B = (1 / p) * (A - q * matrix_identity_double3x3)
        let r = max(-1, min(1, B.determinant / 2))
        let phi = acos(r) / 3
        let e1 = q + 2 * p * cos(phi), e3 = q + 2 * p * cos(phi + 2 * Double.pi / 3)
        return 3 * q - e1 - e3
    }

    /// NCI isosurface coloured by sign(λ₂)ρ: blue attractive (H-bonds, < 0), green weak (≈ 0), red repulsive (> 0).
    public static func nciSurface(s: VolumeGrid, signedRho: VolumeGrid, isovalue: Double = 0.5,
                                  colorRange: ClosedRange<Double> = -0.035...0.02) -> IsoSurfaceMesh {
        // The interacting regions are where s is *below* the isovalue: extract s = iso around the low-s pockets.
        var neg = s; neg.values = s.values.map { -$0 }
        var m = MarchingCubes.extract(grid: neg, isovalue: -isovalue)
        m.sign = .positive
        m.vertexScalars = m.vertices.map { Float(signedRho.sample(atAngstrom: SIMD3<Double>($0))) }
        m.vertexColors = m.vertexScalars!.map { nciColor(Double($0), range: colorRange) }
        return m
    }

    /// Blue → green → red over `range`, green at 0.
    public static func nciColor(_ v: Double, range: ClosedRange<Double>) -> SIMD4<Float> {
        let blue = SIMD3<Float>(0.10, 0.25, 0.95), green = SIMD3<Float>(0.15, 0.80, 0.25), red = SIMD3<Float>(0.95, 0.15, 0.10)
        let c: SIMD3<Float>
        if v < 0 { let t = Float(min(1, v / range.lowerBound)); c = green + (blue - green) * t }
        else { let t = Float(min(1, v / range.upperBound)); c = green + (red - green) * t }
        return SIMD4(c.x, c.y, c.z, 1)
    }
}

extension OrbitalEvaluator {
    /// Basis values and Cartesian gradients at `n` points (Bohr): four row blocks of `out` (each n × functionCount,
    /// point-major): values, ∂/∂x, ∂/∂y, ∂/∂z. `scratch` holds at least 7·n doubles.
    func basisValuesAndGradients(_ px: UnsafePointer<Double>, _ py: UnsafePointer<Double>, _ pz: UnsafePointer<Double>, n: Int,
                                 out: UnsafeMutablePointer<Double>, scratch: UnsafeMutablePointer<Double>) {
        let nbf = functionCount
        out.update(repeating: 0, count: 4 * n * nbf)
        let r2 = scratch, rad = scratch + n, rad1 = scratch + 2 * n, srad = scratch + 3 * n, srad1 = scratch + 4 * n
        let ox = out + n * nbf, oy = out + 2 * n * nbf, oz = out + 3 * n * nbf
        let pw = UnsafeMutablePointer<Double>.allocate(capacity: 24)
        defer { pw.deallocate() }
        for (si, sh) in shells.enumerated() {
            let cx = sh.center.x, cy = sh.center.y, cz = sh.center.z
            var anyNear = false
            for p in 0..<n {
                let x = px[p] - cx, y = py[p] - cy, z = pz[p] - cz
                let d = x * x + y * y + z * z
                r2[p] = d
                if d < sh.cutoff2 { anyNear = true }
            }
            guard anyNear else { continue }
            let hasS = sh.sRadial != nil
            for p in 0..<n where r2[p] < sh.cutoff2 {
                var R = 0.0, R1 = 0.0, S = 0.0, S1 = 0.0
                for (q, a) in sh.exponents.enumerated() {
                    let e = exp(-a * r2[p])
                    R += sh.radial[q] * e; R1 += sh.radial[q] * (-2 * a) * e
                    if hasS { let c = sh.sRadial![q]; S += c * e; S1 += c * (-2 * a) * e }
                }
                rad[p] = R; rad1[p] = R1; srad[p] = S; srad1[p] = S1
            }
            let base = offsets[si], lOff = hasS ? 1 : 0
            let nm = sh.monomials.count, nf = sh.lFunctionCount, L = sh.l
            sh.transform.withUnsafeBufferPointer { w in
                for p in 0..<n where r2[p] < sh.cutoff2 {
                    let x = px[p] - cx, y = py[p] - cy, z = pz[p] - cz
                    let row = p * nbf + base
                    let R = rad[p], R1 = rad1[p]
                    if hasS {
                        out[row] = srad[p]
                        ox[row] = x * srad1[p]; oy[row] = y * srad1[p]; oz[row] = z * srad1[p]
                    }
                    let o = row + lOff
                    switch L {
                    case 0:
                        let P = w[0]
                        out[o] = P * R; ox[o] = P * x * R1; oy[o] = P * y * R1; oz[o] = P * z * R1
                    case 1:
                        // x R, y R, z R: ∂(xR)/∂x = R + x² R', ∂(xR)/∂y = x y R'…
                        out[o] = x * R; out[o + 1] = y * R; out[o + 2] = z * R
                        ox[o] = R + x * x * R1; oy[o] = x * y * R1; oz[o] = x * z * R1
                        ox[o + 1] = y * x * R1; oy[o + 1] = R + y * y * R1; oz[o + 1] = y * z * R1
                        ox[o + 2] = z * x * R1; oy[o + 2] = z * y * R1; oz[o + 2] = R + z * z * R1
                    default:
                        // Powers 0…L of x, y, z (pw[0…7], pw[8…15], pw[16…23]).
                        pw[0] = 1; pw[8] = 1; pw[16] = 1
                        for e in 1...L { pw[e] = pw[e - 1] * x; pw[8 + e] = pw[7 + e] * y; pw[16 + e] = pw[15 + e] * z }
                        for (k, m) in sh.monomials.enumerated() {
                            let mx = pw[m.0], my = pw[8 + m.1], mz = pw[16 + m.2]
                            let P = mx * my * mz
                            let Px = m.0 > 0 ? Double(m.0) * pw[m.0 - 1] * my * mz : 0
                            let Py = m.1 > 0 ? Double(m.1) * mx * pw[8 + m.1 - 1] * mz : 0
                            let Pz = m.2 > 0 ? Double(m.2) * mx * my * pw[16 + m.2 - 1] : 0
                            let v = P * R, vx = Px * R + P * x * R1, vy = Py * R + P * y * R1, vz = Pz * R + P * z * R1
                            for f in 0..<nf {
                                let c = w[f * nm + k]
                                if c == 0 { continue }
                                out[o + f] += c * v; ox[o + f] += c * vx; oy[o + f] += c * vy; oz[o + f] += c * vz
                            }
                        }
                    }
                }
            }
        }
    }

    /// ρ, ∇ρ (Bohr⁻¹) and τ (a.u.) on `grid` for each set of orbitals (weight 1 each), on the CPU: parallel over x-slabs,
    /// one product per grid line for all sets together. Nil when cancelled.
    func densityDerivativeGrid(sets: [[[Double]]], grid: GridSpec, isCancelled: (@Sendable () -> Bool)?,
                               progress: GridProgress? = nil) -> [(r: [Float], x: [Float], y: [Float], z: [Float], t: [Float])]? {
        let nx = grid.counts[0], ny = grid.counts[1], nz = grid.counts[2], total = nx * ny * nz
        let nbf = functionCount
        let ncol = sets.reduce(0) { $0 + $1.count }
        guard ncol > 0, total > 0 else {
            let zero = [Float](repeating: 0, count: total)
            return sets.map { _ in (r: zero, x: zero, y: zero, z: zero, t: zero) }
        }
        // C (nbf × ncol), the columns of every set side by side.
        var cmat = [Double](repeating: 0, count: nbf * ncol)
        var col = 0
        var setStart: [Int] = []
        for s in sets {
            setStart.append(col)
            for o in s { for mu in 0..<min(nbf, o.count) { cmat[mu * ncol + col] = o[mu] }; col += 1 }
        }
        setStart.append(ncol)
        let b2a = PhysConst.angstromToBohr
        let o0 = grid.origin * b2a, a0 = grid.axes[0] * b2a, a1 = grid.axes[1] * b2a, a2 = grid.axes[2] * b2a
        progress?.begin(nx)
        let cancelled = ManagedAtomicFlag()
        // Output pointers per set (r, x, y, z, t): filled from the worker threads, each point once.
        let bufs = sets.indices.map { _ in (0..<5).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: total) } }
        defer { for b in bufs { for p in b { p.deallocate() } } }
        let setCount = sets.count
        let sendable = UnsafeSendablePointers(bufs)
        DispatchQueue.concurrentPerform(iterations: nx) { i in
            if cancelled.value { return }
            if let isCancelled, isCancelled() { cancelled.set(); return }
            defer { progress?.step() }
            let n = nz
            var xs = [Double](repeating: 0, count: n), ys = xs, zs = xs
            var bvals = [Double](repeating: 0, count: 4 * n * nbf)
            var scratch = [Double](repeating: 0, count: 7 * n)
            var prod = [Double](repeating: 0, count: 4 * n * ncol)
            let P = sendable.value
            for j in 0..<ny {
                if j % 8 == 0, let isCancelled, isCancelled() { cancelled.set(); return }
                let start = o0 + Double(i) * a0 + Double(j) * a1
                for k in 0..<n { let p = start + Double(k) * a2; xs[k] = p.x; ys[k] = p.y; zs[k] = p.z }
                bvals.withUnsafeMutableBufferPointer { bb in scratch.withUnsafeMutableBufferPointer { sb in
                    basisValuesAndGradients(xs, ys, zs, n: n, out: bb.baseAddress!, scratch: sb.baseAddress!)
                } }
                // prod (4n × ncol) = [Φ; ∂xΦ; ∂yΦ; ∂zΦ] (4n × nbf) · C (nbf × ncol)
                PortableLA.gemm(m: 4 * n, n: ncol, k: nbf, bvals, cmat, &prod)
                let rowBase = (i * ny + j) * nz
                prod.withUnsafeBufferPointer { pb in
                    let v = pb.baseAddress!, vx = v + n * ncol, vy = v + 2 * n * ncol, vz = v + 3 * n * ncol
                    for s in 0..<setCount {
                        let c0 = setStart[s], c1 = setStart[s + 1]
                        let dst = P[s]
                        for k in 0..<n {
                            var r = 0.0, gx = 0.0, gy = 0.0, gz = 0.0, t = 0.0
                            let off = k * ncol
                            for c in c0..<c1 {
                                let psi = v[off + c], px = vx[off + c], py = vy[off + c], pz = vz[off + c]
                                r += psi * psi
                                gx += psi * px; gy += psi * py; gz += psi * pz
                                t += px * px + py * py + pz * pz
                            }
                            let q = rowBase + k
                            dst[0][q] = Float(r); dst[1][q] = Float(2 * gx); dst[2][q] = Float(2 * gy); dst[3][q] = Float(2 * gz)
                            dst[4][q] = Float(0.5 * t)
                        }
                    }
                }
            }
        }
        if cancelled.value { return nil }
        func array(_ p: UnsafeMutablePointer<Float>) -> [Float] { Array(UnsafeBufferPointer(start: p, count: total)) }
        return bufs.map { b in (r: array(b[0]), x: array(b[1]), y: array(b[2]), z: array(b[3]), t: array(b[4])) }
    }

    /// Double-precision ρ, ∇ρ and τ at points (Bohr) for orbitals with weight 1 each (point by point; the reference).
    public func cpuFields(orbitals: [[Double]], atBohr points: [Vec3]) -> [(rho: Double, grad: Vec3, tau: Double)] {
        points.map { p in
            var psi = [Double](repeating: 0, count: orbitals.count), gp = [Vec3](repeating: .zero, count: orbitals.count)
            for (si, sh) in shells.enumerated() {
                let d = p - sh.center
                let r2 = simd_dot(d, d)
                guard r2 < sh.cutoff2 else { continue }
                var rad = 0.0, rad1 = 0.0, srad = 0.0, srad1 = 0.0
                for (q, a) in sh.exponents.enumerated() {
                    let e = exp(-a * r2)
                    rad += sh.radial[q] * e; rad1 += sh.radial[q] * (-2 * a) * e
                    if let s = sh.sRadial { srad += s[q] * e; srad1 += s[q] * (-2 * a) * e }
                }
                let base = offsets[si], lOff = sh.sRadial == nil ? 0 : 1
                func add(_ mu: Int, _ v: Double, _ g: Vec3) {
                    for c in orbitals.indices { let cf = orbitals[c][mu]; psi[c] += cf * v; gp[c] += cf * g }
                }
                if sh.sRadial != nil { add(base, srad, d * srad1) }
                let nm = sh.monomials.count
                for f in 0..<sh.lFunctionCount {
                    var P = 0.0, Px = 0.0, Py = 0.0, Pz = 0.0
                    if sh.l == 0 { P = sh.transform[0] }
                    else if sh.l == 1 { P = f == 0 ? d.x : f == 1 ? d.y : d.z; Px = f == 0 ? 1 : 0; Py = f == 1 ? 1 : 0; Pz = f == 2 ? 1 : 0 }
                    else {
                        for (k, m) in sh.monomials.enumerated() {
                            let w = sh.transform[f * nm + k]
                            if w == 0 { continue }
                            func pw(_ x: Double, _ e: Int) -> Double { e <= 0 ? 1 : pow(x, Double(e)) }
                            let mx = pw(d.x, m.0), my = pw(d.y, m.1), mz = pw(d.z, m.2)
                            P += w * mx * my * mz
                            if m.0 > 0 { Px += w * Double(m.0) * pw(d.x, m.0 - 1) * my * mz }
                            if m.1 > 0 { Py += w * Double(m.1) * mx * pw(d.y, m.1 - 1) * mz }
                            if m.2 > 0 { Pz += w * Double(m.2) * mx * my * pw(d.z, m.2 - 1) }
                        }
                    }
                    add(base + lOff + f, P * rad, Vec3(Px, Py, Pz) * rad + d * (P * rad1))
                }
            }
            var rho = 0.0, g = Vec3.zero, tau = 0.0
            for c in orbitals.indices { rho += psi[c] * psi[c]; g += 2 * psi[c] * gp[c]; tau += 0.5 * simd_dot(gp[c], gp[c]) }
            return (rho, g, tau)
        }
    }
}

/// Output pointers shared with the worker threads (each grid point is written by exactly one thread).
private struct UnsafeSendablePointers: @unchecked Sendable {
    let value: [[UnsafeMutablePointer<Float>]]
    init(_ v: [[UnsafeMutablePointer<Float>]]) { value = v }
}

extension RealSpaceAnalysis {
    /// For the checks.
    public static func middleEigenvalueForChecks(_ A: simd_double3x3) -> Double { middleEigenvalue(A) }
}
