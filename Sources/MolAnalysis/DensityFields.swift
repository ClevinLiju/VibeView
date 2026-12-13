import Foundation
import simd
import MolCore
import MolIO
#if canImport(Metal)
import Metal
#endif

// Density, its gradient and the kinetic energy density on a grid, for real-space bonding analysis:
//   ρ = Σ_i w_i ψ_i²,   ∇ρ = 2 Σ_i w_i ψ_i ∇ψ_i,   τ = ½ Σ_i w_i |∇ψ_i|²
// with analytic basis-function gradients (∂/∂x [x^a y^b z^c Σ_p d_p e^{-α_p r²}] = a x^{a-1}… R + x^a… · x · Σ_p d_p(−2α_p) e^{-α_p r²}).
// The GPU kernel computes them per spin set; `cpuFields(atBohr:)` is the double-precision reference used by the checks.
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

    /// ρ, ∇ρ and τ per spin set on `grid` (Å). GPU when available, else the CPU. Nil when cancelled.
    public static func fields(_ wf: Wavefunction, grid: GridSpec, isCancelled: (@Sendable () -> Bool)? = nil,
                              progress: GridProgress? = nil) -> DensityFields? {
        let ev = OrbitalEvaluator(wavefunction: wf)
        let nA = wf.alphaElectrons, nB = wf.betaElectrons
        let a = (0..<min(nA, wf.alpha.orbitalCount)).map { Array(wf.alpha.orbital($0)) }
        let bset = wf.beta ?? wf.alpha
        let b = (0..<min(nB, bset.orbitalCount)).map { Array(bset.orbital($0)) }
        var out: [(r: [Float], x: [Float], y: [Float], z: [Float], t: [Float])] = []
        let sets: [[[Double]]] = wf.beta == nil && nA == nB ? [a] : [a, b]
        progress?.begin(sets.count)
        for orbs in sets {
            if let isCancelled, isCancelled() { return nil }
            guard let f = ev.densityDerivativeGrid(orbitals: orbs, grid: grid, isCancelled: isCancelled) else { return nil }
            out.append(f)
            progress?.step()
        }
        if out.count == 1 { out.append(out[0]) }
        return DensityFields(spec: grid, rho: out.map(\.r), gx: out.map(\.x), gy: out.map(\.y), gz: out.map(\.z), tau: out.map(\.t))
    }

    // MARK: ELF

    /// ELF on the grid. In the outer tails (ρ < `fade`), where one orbital dominates and ELF tends to 1 without
    /// meaning anything, it is faded smoothly to 0 (fully kept from 4×`fade`/… see `tailFactor`), so isosurfaces show
    /// shells, bonds and lone pairs instead of the edge of the molecule. `fade: 0` gives the raw function.
    public static func elf(_ f: DensityFields, fade: Double = 5e-4) -> VolumeGrid {
        let c = 0.3 * pow(6 * Double.pi * Double.pi, 2.0 / 3.0)
        var v = [Float](repeating: 0, count: f.pointCount)
        for k in v.indices {
            var D = 0.0, D0 = 0.0
            for s in 0..<2 {
                let r = Double(f.rho[s][k])
                guard r > 1e-10 else { continue }
                let g2 = Double(f.gx[s][k] * f.gx[s][k] + f.gy[s][k] * f.gy[s][k] + f.gz[s][k] * f.gz[s][k])
                D += Double(f.tau[s][k]) - g2 / (8 * r)
                D0 += c * pow(r, 5.0 / 3.0)
            }
            guard D0 > 1e-12 else { v[k] = 0; continue }
            let chi = max(D, 0) / D0
            v[k] = Float(tailFactor(Double(f.rho[0][k] + f.rho[1][k]), fade: fade) / (1 + chi * chi))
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
        func idx(_ i: Int, _ j: Int, _ k: Int) -> Int { (i * ny + j) * nz + k }
        // Each slab writes its own points through raw pointers (array element writes from several threads race).
        s.withUnsafeMutableBufferPointer { sbuf in sl.withUnsafeMutableBufferPointer { slbuf in
        let sOut = sbuf.baseAddress!, slOut = slbuf.baseAddress!
        DispatchQueue.concurrentPerform(iterations: nx) { i in
            for j in 0..<ny { for k in 0..<nz {
                let p = idx(i, j, k)
                let r = Double(rho[p])
                guard r > 1e-8 else { continue }
                // ∂(∇ρ)/∂(axis) by central (one-sided at the faces) differences of the analytic gradient.
                func d(_ g: [Float], _ axis: Int) -> Double {
                    var a = (i, j, k), b = (i, j, k)
                    switch axis {
                    case 0: a.0 = max(i - 1, 0); b.0 = min(i + 1, nx - 1)
                    case 1: a.1 = max(j - 1, 0); b.1 = min(j + 1, ny - 1)
                    default: a.2 = max(k - 1, 0); b.2 = min(k + 1, nz - 1)
                    }
                    let steps = axis == 0 ? b.0 - a.0 : axis == 1 ? b.1 - a.1 : b.2 - a.2
                    guard steps > 0 else { return 0 }
                    return Double(g[idx(b.0, b.1, b.2)] - g[idx(a.0, a.1, a.2)]) / Double(steps)
                }
                // Rows: derivatives of gx, gy, gz along the three axes, then to Cartesian.
                var H = simd_double3x3()
                for (c, g) in [gx, gy, gz].enumerated() {
                    let da = SIMD3(d(g, 0), d(g, 1), d(g, 2))
                    let cart = Minv * da
                    H[0][c] = cart.x; H[1][c] = cart.y; H[2][c] = cart.z
                }
                let Hs = 0.5 * (H + H.transpose)
                let lam2 = middleEigenvalue(Hs)
                slOut[p] = Float((lam2 < 0 ? -1 : 1) * r)
                if r <= densityCutoff {
                    let g = (Double(gx[p]) * Double(gx[p]) + Double(gy[p]) * Double(gy[p]) + Double(gz[p]) * Double(gz[p])).squareRoot()
                    sOut[p] = Float(min(Double(cap), g / (cs * pow(r, 4.0 / 3.0))))
                }
            } }
        }
        } }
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
        return SIMD4(c, 1)
    }
}

extension OrbitalEvaluator {
    /// ρ, ∇ρ (Bohr⁻¹) and τ (a.u.) on `grid` for orbitals with weight 1 each. GPU (Metal) when available.
    func densityDerivativeGrid(orbitals: [[Double]], grid: GridSpec, isCancelled: (@Sendable () -> Bool)?)
        -> (r: [Float], x: [Float], y: [Float], z: [Float], t: [Float])? {
        let n = grid.pointCount
        guard !orbitals.isEmpty else {
            let z = [Float](repeating: 0, count: n); return (z, z, z, z, z)
        }
        #if canImport(Metal)
        if GPUOrbitalGrid.isEnabled, GPUOrbitalGrid.isAvailable, shells.allSatisfy({ $0.l <= GPUOrbitalGrid.maxL }),
           let g = GPUOrbitalGrid.Engine.shared?.runDerivatives(shells: shells, offsets: offsets, nbf: functionCount,
                                                                 columns: orbitals, grid: grid, isCancelled: isCancelled) {
            return g
        }
        if let isCancelled, isCancelled() { return nil }
        #endif
        // CPU: point by point in double precision (slow; for machines without Metal and for the checks).
        let b2a = PhysConst.angstromToBohr
        var pts: [Vec3] = []; pts.reserveCapacity(n)
        for i in 0..<grid.counts[0] { for j in 0..<grid.counts[1] { for k in 0..<grid.counts[2] { pts.append(grid.point(i, j, k) * b2a) } } }
        let f = cpuFields(orbitals: orbitals, atBohr: pts)
        return (f.map { Float($0.rho) }, f.map { Float($0.grad.x) }, f.map { Float($0.grad.y) }, f.map { Float($0.grad.z) }, f.map { Float($0.tau) })
    }

    /// Double-precision ρ, ∇ρ and τ at points (Bohr) for orbitals with weight 1 each.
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

#if canImport(Metal)
extension GPUOrbitalGrid.Engine {
    static let derivativeBlock = 16

    /// ρ, ∇ρ, τ for orbitals of weight 1 on `grid`, on the GPU. Nil on failure or cancellation.
    func runDerivatives(shells: [PreparedShell], offsets: [Int], nbf: Int, columns: [[Double]], grid: GridSpec,
                        isCancelled: (@Sendable () -> Bool)?) -> (r: [Float], x: [Float], y: [Float], z: [Float], t: [Float])? {
        guard let pipe = derivativePipeline else { return nil }
        let nx = grid.counts[0], ny = grid.counts[1], nz = grid.counts[2], total = nx * ny * nz
        guard total > 0 else { return nil }
        let b2a = PhysConst.angstromToBohr
        let o = grid.origin * b2a
        let t = ShellTables(shells: shells, offsets: offsets, origin: o)
        guard let bufs = t.buffers(device), let out = device.makeBuffer(length: total * 5 * MemoryLayout<Float>.stride, options: .storageModeShared) else { return nil }
        func v4(_ v: Vec3) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 0) }
        let a0 = grid.axes[0] * b2a, a1 = grid.axes[1] * b2a, a2 = grid.axes[2] * b2a
        let planes = max(1, min(nx, 400_000 / max(1, ny * nz)))
        let tg = min(pipe.maxTotalThreadsPerThreadgroup, 128)
        let blocks = stride(from: 0, to: columns.count, by: Self.derivativeBlock).map { $0..<min(columns.count, $0 + Self.derivativeBlock) }
        for (bi, block) in blocks.enumerated() {
            var coef = [Float](repeating: 0, count: block.count * nbf)
            for (c, col) in block.enumerated() { for mu in 0..<nbf { coef[c * nbf + mu] = Float(columns[col][mu]) } }
            guard let bC = coef.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else { return nil }
            var i0 = 0
            while i0 < nx {
                if let isCancelled, isCancelled() { return nil }
                let np = min(planes, nx - i0)
                var prm = Params(origin: SIMD4(0, 0, 0, 0), a0: v4(a0), a1: v4(a1), a2: v4(a2),
                                 nx: Int32(nx), ny: Int32(ny), nz: Int32(nz), slabStart: Int32(i0),
                                 slabPoints: Int32(np * ny * nz), nbf: Int32(nbf), ncol: Int32(block.count), nShells: Int32(shells.count),
                                 squared: 1, accumulate: bi > 0 ? 1 : 0)
                guard let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { return nil }
                enc.setComputePipelineState(pipe)
                for (k, b) in bufs.enumerated() { enc.setBuffer(b, offset: 0, index: k) }
                enc.setBuffer(bC, offset: 0, index: 5)
                enc.setBytes(&prm, length: MemoryLayout<Params>.stride, index: 7)
                enc.setBuffer(out, offset: 0, index: 8)
                enc.dispatchThreads(MTLSize(width: np * ny * nz, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: tg, height: 1, depth: 1))
                enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
                if cb.status != .completed { return nil }
                i0 += np
            }
        }
        let p = out.contents().bindMemory(to: Float.self, capacity: total * 5)
        var r = [Float](repeating: 0, count: total), x = r, y = r, z = r, tt = r
        for k in 0..<total { r[k] = p[5 * k]; x[k] = p[5 * k + 1]; y[k] = p[5 * k + 2]; z[k] = p[5 * k + 3]; tt[k] = p[5 * k + 4] }
        return (r, x, y, z, tt)
    }
}
#endif

extension RealSpaceAnalysis {
    /// For the checks.
    public static func middleEigenvalueForChecks(_ A: simd_double3x3) -> Double { middleEigenvalue(A) }
}
