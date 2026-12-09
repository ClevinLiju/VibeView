import Foundation
import Accelerate
import MolCore
#if canImport(Metal)
import Metal
#endif

// Orbital and density grids on the GPU (Metal).
//
// Same mathematics as OrbitalEvaluator.basisValues / evaluate, one GPU thread per grid point:
//   ψ_c(r) = Σ_μ C_μc χ_μ(r)   and   ρ(r) = Σ_c w_c ψ_c(r)²
// A density given as a matrix P is first written as weighted orbitals (P = U Λ Uᵀ, LAPACK dsyevd), so one kernel
// covers orbitals, occupied-orbital densities, spin densities and difference densities.
//
// Precision: Apple GPUs compute in single precision. The grid already stores Float, and the checks
// (analysis.gpu.*) hold the GPU grid to the double-precision CPU grid: max |Δ| ≤ 1e-5 × max |value|, and the
// isosurfaces drawn from both have the same triangles. Anything the kernel can't do (l > 6, no Metal device,
// VIBEVIEW_GPU_GRIDS=0) returns nil and the CPU path runs as before.

public enum GPUOrbitalGrid {
    /// Off with VIBEVIEW_GPU_GRIDS=0 (and in checks that compare against the CPU).
    nonisolated(unsafe) public static var isEnabled: Bool = ProcessInfo.processInfo.environment["VIBEVIEW_GPU_GRIDS"] != "0"

    /// Grids smaller than this (points × basis functions) stay on the CPU, which is faster for them (no GPU setup).
    /// Measured in release on caffeine/def2-SVP (246 functions): GPU 3.6 ms vs CPU 13.7 ms for a 2.4M-point HOMO,
    /// 109 ms vs 314 ms for the ultra-quality density; water/STO-3G (7 functions) is faster on the CPU.
    nonisolated(unsafe) public static var minimumWork = 20_000_000

        /// True when the density-derivative kernel (ELF / NCI) compiled.
    public static var derivativesAvailable: Bool {
        #if canImport(Metal)
        return Engine.shared?.derivativePipeline != nil
        #else
        return false
        #endif
    }

        /// True when a Metal device and the kernel are available.
    public static var isAvailable: Bool {
        #if canImport(Metal)
        return Engine.shared != nil
        #else
        return false
        #endif
    }

    /// Largest angular momentum the kernel handles (i functions).
    static let maxL = 6
    /// Orbitals per pass (accumulators held per thread).
    static let columnBlock = 32

    /// `Σ_c w_c ψ_c²` (squared) or ψ_0 (single orbital) on `grid` (Å). `columns` are AO coefficient vectors.
    /// Nil when the GPU can't do it or `isCancelled` became true (check `isCancelled` to tell them apart).
    static func evaluate(shells: [PreparedShell], offsets: [Int], functionCount: Int, columns: [[Double]], weights: [Double],
                         squared: Bool, grid: GridSpec, isCancelled: (@Sendable () -> Bool)?, progress: GridProgress?) -> [Float]? {
        #if canImport(Metal)
        guard isEnabled, let e = Engine.shared, !columns.isEmpty, shells.allSatisfy({ $0.l <= maxL }) else { return nil }
        return e.run(shells: shells, offsets: offsets, nbf: functionCount, columns: columns, weights: weights, squared: squared,
                     grid: grid, isCancelled: isCancelled, progress: progress)
        #else
        return nil
        #endif
    }

    /// Weighted orbitals equivalent to a symmetric density matrix P (row-major n×n): P = Σ λ_k u_k u_kᵀ.
    static func orbitals(fromDensityMatrix p: [Double], n: Int) -> (orbs: [[Double]], w: [Double])? {
        guard n > 0, p.count == n * n else { return nil }
        var a = p                                   // symmetric: row- and column-major agree
        var jobz = Int8(UInt8(ascii: "V")), uplo = Int8(UInt8(ascii: "U"))
        var nn = __LAPACK_int(n), lda = __LAPACK_int(n), info = __LAPACK_int(0)
        var w = [Double](repeating: 0, count: n)
        var lwork = __LAPACK_int(-1), liwork = __LAPACK_int(-1)
        var wq = 0.0, iwq = __LAPACK_int(0)
        dsyevd_(&jobz, &uplo, &nn, &a, &lda, &w, &wq, &lwork, &iwq, &liwork, &info)
        guard info == 0 else { return nil }
        lwork = __LAPACK_int(wq); liwork = iwq
        var work = [Double](repeating: 0, count: Int(lwork)), iwork = [__LAPACK_int](repeating: 0, count: Int(liwork))
        dsyevd_(&jobz, &uplo, &nn, &a, &lda, &w, &work, &lwork, &iwork, &liwork, &info)
        guard info == 0 else { return nil }
        let big = w.map(abs).max() ?? 0
        guard big > 0 else { return ([], []) }
        var orbs: [[Double]] = [], ws: [Double] = []
        for k in 0..<n where abs(w[k]) > 1e-12 * big {
            orbs.append(Array(a[(k * n)..<((k + 1) * n)]))   // column k of the column-major eigenvector matrix
            ws.append(w[k])
        }
        return (orbs, ws)
    }

    #if canImport(Metal)
    final class Engine: @unchecked Sendable {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLComputePipelineState
        /// ρ, ∇ρ, τ (DensityFields.swift); nil if it failed to compile (the orbital kernel still works).
        let derivativePipeline: MTLComputePipelineState?

        static let shared: Engine? = Engine()

        private init?() {
            guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { return nil }
            do {
                let lib = try d.makeLibrary(source: kernelSource, options: nil)
                guard let f = lib.makeFunction(name: "orbitalGrid") else { return nil }
                pipeline = try d.makeComputePipelineState(function: f)
                derivativePipeline = try? lib.makeFunction(name: "densityDerivatives").map { try d.makeComputePipelineState(function: $0) }
            } catch {
                return nil
            }
            device = d; queue = q
        }

        /// Shell data packed for the kernels: shF (centre − origin, cutoff²), shI (9 ints per shell), primitives
        /// (exponent, l-radial, s-radial), monomials, transforms. Buffers 0…4 in that order.
        struct ShellTables {
            var shF: [Float] = [], shI: [Int32] = [], prim: [Float] = [], mono: [Int32] = [], tr: [Float] = []
            init(shells: [PreparedShell], offsets: [Int], origin o: Vec3) {
                for (si, s) in shells.enumerated() {
                    let c = s.center - o
                    shF += [Float(c.x), Float(c.y), Float(c.z), Float(s.cutoff2)]
                    shI += [Int32(s.l), Int32(s.exponents.count), Int32(prim.count / 3), s.sRadial == nil ? 0 : 1,
                            Int32(offsets[si]), Int32(s.lFunctionCount), Int32(s.monomials.count), Int32(mono.count / 3), Int32(tr.count)]
                    for p in s.exponents.indices { prim += [Float(s.exponents[p]), Float(s.radial[p]), Float(s.sRadial?[p] ?? 0)] }
                    for m in s.monomials { mono += [Int32(m.0), Int32(m.1), Int32(m.2)] }
                    tr += s.transform.map(Float.init)
                }
            }
            static func buffer<T>(_ a: [T], _ device: MTLDevice) -> MTLBuffer? {
                let bytes = max(16, a.count * MemoryLayout<T>.stride)
                if a.isEmpty { return device.makeBuffer(length: bytes, options: .storageModeShared) }
                return a.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
            }
            func buffers(_ device: MTLDevice) -> [MTLBuffer]? {
                guard let a = Self.buffer(shF, device), let b = Self.buffer(shI, device), let c = Self.buffer(prim, device),
                      let d = Self.buffer(mono, device), let e = Self.buffer(tr, device) else { return nil }
                return [a, b, c, d, e]
            }
        }

        struct Params {
            var origin: SIMD4<Float>, a0: SIMD4<Float>, a1: SIMD4<Float>, a2: SIMD4<Float>
            var nx: Int32, ny: Int32, nz: Int32, slabStart: Int32
            var slabPoints: Int32, nbf: Int32, ncol: Int32, nShells: Int32
            var squared: Int32, accumulate: Int32, pad0: Int32 = 0, pad1: Int32 = 0
        }

        func run(shells: [PreparedShell], offsets: [Int], nbf: Int, columns: [[Double]], weights: [Double], squared: Bool,
                 grid: GridSpec, isCancelled: (@Sendable () -> Bool)?, progress: GridProgress?) -> [Float]? {
            let nx = grid.counts[0], ny = grid.counts[1], nz = grid.counts[2]
            let total = nx * ny * nz
            guard total > 0 else { return [] }
            // Shell tables. Positions relative to the grid origin (Bohr) keep single precision accurate.
            let b2a = PhysConst.angstromToBohr
            let tables = ShellTables(shells: shells, offsets: offsets, origin: grid.origin * b2a)
            func buffer<T>(_ a: [T]) -> MTLBuffer? { ShellTables.buffer(a, device) }
            guard let tb = tables.buffers(device),
                  let out = device.makeBuffer(length: total * MemoryLayout<Float>.stride, options: .storageModeShared) else { return nil }
            let (bF, bI, bP, bM, bT) = (tb[0], tb[1], tb[2], tb[3], tb[4])

            func v4(_ v: Vec3) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), 0) }
            let a0 = grid.axes[0] * b2a, a1 = grid.axes[1] * b2a, a2 = grid.axes[2] * b2a
            // Slabs of x-planes, about a million points per command buffer: progress and cancellation between them.
            let planes = max(1, min(nx, 1_000_000 / max(1, ny * nz)))
            let blocks = stride(from: 0, to: columns.count, by: GPUOrbitalGrid.columnBlock).map { $0..<min(columns.count, $0 + GPUOrbitalGrid.columnBlock) }
            progress?.begin(nx * blocks.count)
            let tg = min(pipeline.maxTotalThreadsPerThreadgroup, 256)
            for (bi, block) in blocks.enumerated() {
                var coef = [Float](repeating: 0, count: block.count * nbf)
                for (c, col) in block.enumerated() { for mu in 0..<nbf { coef[c * nbf + mu] = Float(columns[col][mu]) } }
                let w = block.map { Float(squared ? weights[$0] : 1) }
                guard let bC = buffer(coef), let bW = buffer(w) else { return nil }
                var i0 = 0
                while i0 < nx {
                    if let isCancelled, isCancelled() { return nil }
                    let np = min(planes, nx - i0)
                    var prm = Params(origin: SIMD4(0, 0, 0, 0), a0: v4(a0), a1: v4(a1), a2: v4(a2),
                                     nx: Int32(nx), ny: Int32(ny), nz: Int32(nz), slabStart: Int32(i0),
                                     slabPoints: Int32(np * ny * nz), nbf: Int32(nbf), ncol: Int32(block.count), nShells: Int32(shells.count),
                                     squared: squared ? 1 : 0, accumulate: bi > 0 ? 1 : 0)
                    guard let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { return nil }
                    enc.setComputePipelineState(pipeline)
                    enc.setBuffer(bF, offset: 0, index: 0); enc.setBuffer(bI, offset: 0, index: 1)
                    enc.setBuffer(bP, offset: 0, index: 2); enc.setBuffer(bM, offset: 0, index: 3)
                    enc.setBuffer(bT, offset: 0, index: 4); enc.setBuffer(bC, offset: 0, index: 5)
                    enc.setBuffer(bW, offset: 0, index: 6)
                    enc.setBytes(&prm, length: MemoryLayout<Params>.stride, index: 7)
                    enc.setBuffer(out, offset: 0, index: 8)
                    enc.dispatchThreads(MTLSize(width: np * ny * nz, height: 1, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: tg, height: 1, depth: 1))
                    enc.endEncoding()
                    cb.commit()
                    cb.waitUntilCompleted()
                    if cb.status != .completed { return nil }
                    progress?.step(np)
                    i0 += np
                }
            }
            let p = out.contents().bindMemory(to: Float.self, capacity: total)
            return Array(UnsafeBufferPointer(start: p, count: total))
        }
    }

    static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Params {
        float4 origin, a0, a1, a2;
        int nx, ny, nz, slabStart;
        int slabPoints, nbf, ncol, nShells;
        int squared, accumulate, pad0, pad1;
    };

    // shI per shell: l, nPrim, primOffset, hasS, base, nf (l-part functions), nm (monomials), monoOffset, trOffset
    kernel void orbitalGrid(device const float4* shF [[buffer(0)]],
                            device const int* shI [[buffer(1)]],
                            device const float* prim [[buffer(2)]],
                            device const int* mono [[buffer(3)]],
                            device const float* tr [[buffer(4)]],
                            device const float* coef [[buffer(5)]],
                            device const float* w [[buffer(6)]],
                            constant Params& P [[buffer(7)]],
                            device float* out [[buffer(8)]],
                            uint gid [[thread_position_in_grid]]) {
        if ((int)gid >= P.slabPoints) return;
        int k = (int)gid % P.nz;
        int j = ((int)gid / P.nz) % P.ny;
        int i = P.slabStart + (int)gid / (P.nz * P.ny);
        float3 r = float(i) * P.a0.xyz + float(j) * P.a1.xyz + float(k) * P.a2.xyz;   // relative to the origin
        float acc[32];
        for (int c = 0; c < P.ncol; c++) acc[c] = 0.0f;
        float mv[28];
        float px[7], py[7], pz[7];
        for (int s = 0; s < P.nShells; s++) {
            float4 cf = shF[s];
            float3 d = r - cf.xyz;
            float r2 = dot(d, d);
            if (r2 >= cf.w) continue;
            device const int* si = shI + s * 9;
            int l = si[0], np = si[1], po = si[2], hasS = si[3], base = si[4], nf = si[5], nm = si[6], mo = si[7], to = si[8];
            float rad = 0.0f, srad = 0.0f;
            for (int p = 0; p < np; p++) {
                float e = exp(-prim[(po + p) * 3] * r2);
                rad += prim[(po + p) * 3 + 1] * e;
                srad += prim[(po + p) * 3 + 2] * e;
            }
            int lOff = hasS;
            if (hasS) { for (int c = 0; c < P.ncol; c++) acc[c] += coef[c * P.nbf + base] * srad; }
            if (l == 0) {
                float v = tr[to] * rad;
                for (int c = 0; c < P.ncol; c++) acc[c] += coef[c * P.nbf + base + lOff] * v;
            } else if (l == 1) {
                float vx = d.x * rad, vy = d.y * rad, vz = d.z * rad;
                for (int c = 0; c < P.ncol; c++) {
                    device const float* cc = coef + c * P.nbf + base + lOff;
                    acc[c] += cc[0] * vx + cc[1] * vy + cc[2] * vz;
                }
            } else {
                px[0] = 1.0f; py[0] = 1.0f; pz[0] = 1.0f;
                for (int e = 1; e <= l; e++) { px[e] = px[e - 1] * d.x; py[e] = py[e - 1] * d.y; pz[e] = pz[e - 1] * d.z; }
                for (int m = 0; m < nm; m++) mv[m] = px[mono[(mo + m) * 3]] * py[mono[(mo + m) * 3 + 1]] * pz[mono[(mo + m) * 3 + 2]] * rad;
                for (int f = 0; f < nf; f++) {
                    float v = 0.0f;
                    device const float* row = tr + to + f * nm;
                    for (int m = 0; m < nm; m++) v += row[m] * mv[m];
                    if (v == 0.0f) continue;
                    for (int c = 0; c < P.ncol; c++) acc[c] += coef[c * P.nbf + base + lOff + f] * v;
                }
            }
        }
        int idx = i * P.ny * P.nz + j * P.nz + k;
        if (P.squared != 0) {
            float s = 0.0f;
            for (int c = 0; c < P.ncol; c++) s += w[c] * acc[c] * acc[c];
            out[idx] = P.accumulate != 0 ? out[idx] + s : s;
        } else {
            out[idx] = acc[0];
        }
    }

    // ρ = Σ ψ², ∇ρ = 2 Σ ψ∇ψ, τ = ½ Σ |∇ψ|² for up to 16 orbitals of weight 1; out has 5 floats per point.
    kernel void densityDerivatives(device const float4* shF [[buffer(0)]],
                                   device const int* shI [[buffer(1)]],
                                   device const float* prim [[buffer(2)]],
                                   device const int* mono [[buffer(3)]],
                                   device const float* tr [[buffer(4)]],
                                   device const float* coef [[buffer(5)]],
                                   constant Params& P [[buffer(7)]],
                                   device float* out [[buffer(8)]],
                                   uint gid [[thread_position_in_grid]]) {
        if ((int)gid >= P.slabPoints) return;
        int k = (int)gid % P.nz;
        int j = ((int)gid / P.nz) % P.ny;
        int i = P.slabStart + (int)gid / (P.nz * P.ny);
        float3 r = float(i) * P.a0.xyz + float(j) * P.a1.xyz + float(k) * P.a2.xyz;
        float psi[16]; float3 gp[16];
        for (int c = 0; c < P.ncol; c++) { psi[c] = 0.0f; gp[c] = float3(0.0f); }
        float mv[28], mx[28], my[28], mz[28];
        float px[8], py[8], pz[8];
        for (int s = 0; s < P.nShells; s++) {
            float4 cf = shF[s];
            float3 d = r - cf.xyz;
            float r2 = dot(d, d);
            if (r2 >= cf.w) continue;
            device const int* si = shI + s * 9;
            int l = si[0], np = si[1], po = si[2], hasS = si[3], base = si[4], nf = si[5], nm = si[6], mo = si[7], to = si[8];
            float rad = 0.0f, rad1 = 0.0f, srad = 0.0f, srad1 = 0.0f;
            for (int p = 0; p < np; p++) {
                float a = prim[(po + p) * 3];
                float e = exp(-a * r2);
                float cl = prim[(po + p) * 3 + 1], cs = prim[(po + p) * 3 + 2];
                rad += cl * e; rad1 += cl * (-2.0f * a) * e;
                srad += cs * e; srad1 += cs * (-2.0f * a) * e;
            }
            int lOff = hasS;
            if (hasS) {
                float v = srad; float3 g = d * srad1;
                for (int c = 0; c < P.ncol; c++) { float w = coef[c * P.nbf + base]; psi[c] += w * v; gp[c] += w * g; }
            }
            if (l == 0) {
                float t0 = tr[to];
                float v = t0 * rad; float3 g = d * (t0 * rad1);
                for (int c = 0; c < P.ncol; c++) { float w = coef[c * P.nbf + base + lOff]; psi[c] += w * v; gp[c] += w * g; }
            } else if (l == 1) {
                for (int f = 0; f < 3; f++) {
                    float Pf = f == 0 ? d.x : (f == 1 ? d.y : d.z);
                    float3 dP = float3(f == 0 ? 1.0f : 0.0f, f == 1 ? 1.0f : 0.0f, f == 2 ? 1.0f : 0.0f);
                    float v = Pf * rad; float3 g = dP * rad + d * (Pf * rad1);
                    for (int c = 0; c < P.ncol; c++) { float w = coef[c * P.nbf + base + lOff + f]; psi[c] += w * v; gp[c] += w * g; }
                }
            } else {
                px[0] = 1.0f; py[0] = 1.0f; pz[0] = 1.0f;
                for (int e = 1; e <= l; e++) { px[e] = px[e - 1] * d.x; py[e] = py[e - 1] * d.y; pz[e] = pz[e - 1] * d.z; }
                for (int m = 0; m < nm; m++) {
                    int a = mono[(mo + m) * 3], b = mono[(mo + m) * 3 + 1], cc = mono[(mo + m) * 3 + 2];
                    mv[m] = px[a] * py[b] * pz[cc];
                    mx[m] = a > 0 ? float(a) * px[a - 1] * py[b] * pz[cc] : 0.0f;
                    my[m] = b > 0 ? float(b) * px[a] * py[b - 1] * pz[cc] : 0.0f;
                    mz[m] = cc > 0 ? float(cc) * px[a] * py[b] * pz[cc - 1] : 0.0f;
                }
                for (int f = 0; f < nf; f++) {
                    float Pf = 0.0f; float3 dP = float3(0.0f);
                    device const float* row = tr + to + f * nm;
                    for (int m = 0; m < nm; m++) { float w = row[m]; Pf += w * mv[m]; dP += w * float3(mx[m], my[m], mz[m]); }
                    float v = Pf * rad; float3 g = dP * rad + d * (Pf * rad1);
                    for (int c = 0; c < P.ncol; c++) { float w = coef[c * P.nbf + base + lOff + f]; psi[c] += w * v; gp[c] += w * g; }
                }
            }
        }
        float rho = 0.0f, tau = 0.0f; float3 g = float3(0.0f);
        for (int c = 0; c < P.ncol; c++) { rho += psi[c] * psi[c]; g += 2.0f * psi[c] * gp[c]; tau += 0.5f * dot(gp[c], gp[c]); }
        int idx = (i * P.ny * P.nz + j * P.nz + k) * 5;
        if (P.accumulate != 0) { out[idx] += rho; out[idx + 1] += g.x; out[idx + 2] += g.y; out[idx + 3] += g.z; out[idx + 4] += tau; }
        else { out[idx] = rho; out[idx + 1] = g.x; out[idx + 2] = g.y; out[idx + 3] = g.z; out[idx + 4] = tau; }
    }
    """
    #endif
}
