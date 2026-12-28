import Foundation

/// Packed, cache-blocked matrix products in portable Swift (the layout of Goto & van de Geijn, ACM TOMS 34, 12 (2008)):
/// slices of A and B are copied into contiguous 4-wide panels, and a 4×4 tile of C is formed in registers over up to 256
/// terms at a time. `SIMD4<Double>` is two SSE2 or two NEON registers, so the same code serves x64 and ARM64.
///
/// Every element of C is formed by the same operations in the same order whatever thread computes its tile, so results
/// don't depend on the number of threads.
enum DenseKernels {
    typealias V4 = SIMD4<Double>
    /// Terms per slice (a panel of B stays in L1), rows per task (a block of A in L2) and columns per task.
    private static let kSlice = 256, rowBlock = 48, colBlock = 256

    @inline(__always) static func load(_ p: UnsafePointer<Double>) -> V4 { UnsafeRawPointer(p).loadUnaligned(as: V4.self) }
    @inline(__always) static func store(_ v: V4, _ p: UnsafeMutablePointer<Double>) { UnsafeMutableRawPointer(p).storeBytes(of: v, as: V4.self) }

    /// Σ x[i]·y[i] (8 partial sums).
    @inline(__always)
    static func dot(_ x: UnsafePointer<Double>, _ y: UnsafePointer<Double>, _ n: Int) -> Double {
        var a = V4.zero, b = V4.zero
        var i = 0
        while i + 8 <= n {
            a += load(x + i) * load(y + i)
            b += load(x + i + 4) * load(y + i + 4)
            i += 8
        }
        a += b
        var s = (a[0] + a[1]) + (a[2] + a[3])
        while i < n { s += x[i] * y[i]; i += 1 }
        return s
    }

    /// y += f·x.
    @inline(__always)
    static func axpy(_ f: Double, _ x: UnsafePointer<Double>, _ y: UnsafeMutablePointer<Double>, _ n: Int) {
        let v = V4(repeating: f)
        var i = 0
        while i + 4 <= n { store(load(y + i) + v * load(x + i), y + i); i += 4 }
        while i < n { y[i] += f * x[i]; i += 1 }
    }

    /// Rows x' = c·x + s·y, y' = −s·x + c·y.
    @inline(__always)
    static func rotate(_ x: UnsafeMutablePointer<Double>, _ y: UnsafeMutablePointer<Double>, _ c: Double, _ s: Double, _ n: Int) {
        let cv = V4(repeating: c), sv = V4(repeating: s)
        var i = 0
        while i + 4 <= n {
            let a = load(x + i), b = load(y + i)
            store(cv * a + sv * b, x + i); store(cv * b - sv * a, y + i)
            i += 4
        }
        while i < n { let a = x[i], b = y[i]; x[i] = c * a + s * b; y[i] = c * b - s * a; i += 1 }
    }

    /// Runs `body` for every index, on all cores when `parallel`: then each index must write to places of its own.
    @inline(__always)
    static func forEach(_ n: Int, parallel: Bool, _ body: (Int) -> Void) {
        guard parallel && n > 1 else { for i in 0..<n { body(i) }; return }
        withoutActuallyEscaping(body) { body in
            nonisolated(unsafe) let work = body   // the callers' tiles do not overlap; concurrentPerform waits for all of them
            DispatchQueue.concurrentPerform(iterations: n) { work($0) }
        }
    }

    /// C(m×n) = alpha · A(m×k) · B(k×n), or += with `accumulate`. Elements are A[i, p] = a[i·aRow + p·aCol] and
    /// B[p, j] = b[p·bRow + j·bCol], so transposes need no copy; C is row-major. With `lower` (a symmetric result) only
    /// the tiles that touch the lower triangle are formed: call `mirrorLower` after.
    static func product(m: Int, n: Int, k: Int, _ a: UnsafePointer<Double>, _ aRow: Int, _ aCol: Int,
                        _ b: UnsafePointer<Double>, _ bRow: Int, _ bCol: Int,
                        _ c: UnsafeMutablePointer<Double>, _ ldc: Int,
                        alpha: Double = 1, accumulate: Bool = false, lower: Bool = false, parallel: Bool = false) {
        guard m > 0, n > 0 else { return }
        if !accumulate { for i in 0..<m { (c + i * ldc).update(repeating: 0, count: n) } }
        guard k > 0 else { return }
        if m < 4 || n < 4 || m * n * k <= 4096 {
            small(m, n, k, a, aRow, aCol, b, bRow, bCol, c, ldc, alpha)
            return
        }
        let parallel = parallel && Double(m) * Double(n) * Double(k) * (lower ? 0.5 : 1) > 1e6
        let aPanels = (m + 3) / 4, bPanels = (n + 3) / 4
        let kMax = min(k, kSlice)
        let ap = UnsafeMutablePointer<Double>.allocate(capacity: aPanels * 4 * kMax)
        let bp = UnsafeMutablePointer<Double>.allocate(capacity: bPanels * 4 * kMax)
        defer { ap.deallocate(); bp.deallocate() }
        let rowPanels = rowBlock / 4, colPanels = colBlock / 4
        let rowTasks = (aPanels + rowPanels - 1) / rowPanels, colTasks = (bPanels + colPanels - 1) / colPanels
        var p0 = 0
        while p0 < k {
            let kn = min(kSlice, k - p0)
            let a0 = a + p0 * aCol, b0 = b + p0 * bRow
            forEach(rowTasks, parallel: parallel) { t in
                for q in (t * rowPanels)..<min(aPanels, (t + 1) * rowPanels) {
                    pack(a0 + q * 4 * aRow, across: aRow, along: aCol, width: min(4, m - q * 4), kn, ap + q * 4 * kn)
                }
            }
            forEach(colTasks, parallel: parallel) { t in
                for q in (t * colPanels)..<min(bPanels, (t + 1) * colPanels) {
                    pack(b0 + q * 4 * bCol, across: bCol, along: bRow, width: min(4, n - q * 4), kn, bp + q * 4 * kn)
                }
            }
            forEach(rowTasks * colTasks, parallel: parallel) { t in
                let i0 = (t / colTasks) * rowPanels, i1 = min(aPanels, i0 + rowPanels)
                let j0 = (t % colTasks) * colPanels, j1 = min(bPanels, j0 + colPanels)
                if lower && j0 >= i1 { return }
                withUnsafeTemporaryAllocation(of: Double.self, capacity: 16) { edge in
                    let e = edge.baseAddress!
                    for q in j0..<j1 {
                        for p in max(i0, lower ? q : 0)..<max(i1, max(i0, lower ? q : 0)) {
                            let rows = min(4, m - p * 4), cols = min(4, n - q * 4)
                            let dst = c + p * 4 * ldc + q * 4
                            if rows == 4 && cols == 4 {
                                tile(kn, ap + p * 4 * kn, bp + q * 4 * kn, alpha, dst, ldc)
                            } else {
                                e.update(repeating: 0, count: 16)
                                tile(kn, ap + p * 4 * kn, bp + q * 4 * kn, alpha, e, 4)
                                for r in 0..<rows { for s in 0..<cols { dst[r * ldc + s] += e[r * 4 + s] } }
                            }
                        }
                    }
                }
            }
            p0 += kn
        }
    }

    /// C[4×4] += alpha · Σ_p a[p]·b[p]ᵀ over packed panels.
    @inline(__always)
    private static func tile(_ k: Int, _ a: UnsafePointer<Double>, _ b: UnsafePointer<Double>, _ alpha: Double,
                             _ c: UnsafeMutablePointer<Double>, _ ldc: Int) {
        var r0 = V4.zero, r1 = V4.zero, r2 = V4.zero, r3 = V4.zero
        var a = a, b = b
        for _ in 0..<k {
            let v = load(b)
            r0 += V4(repeating: a[0]) * v
            r1 += V4(repeating: a[1]) * v
            r2 += V4(repeating: a[2]) * v
            r3 += V4(repeating: a[3]) * v
            a += 4; b += 4
        }
        let f = V4(repeating: alpha)
        store(load(c) + f * r0, c)
        store(load(c + ldc) + f * r1, c + ldc)
        store(load(c + 2 * ldc) + f * r2, c + 2 * ldc)
        store(load(c + 3 * ldc) + f * r3, c + 3 * ldc)
    }

    /// Copies `width` (≤ 4) lines into one panel, [p][line], padded with zeros.
    @inline(__always)
    private static func pack(_ s: UnsafePointer<Double>, across: Int, along: Int, width: Int, _ k: Int, _ d: UnsafeMutablePointer<Double>) {
        if width == 4 {
            if across == 1 {
                for p in 0..<k { store(load(s + p * along), d + 4 * p) }
            } else {
                let s1 = s + across, s2 = s + 2 * across, s3 = s + 3 * across
                for p in 0..<k {
                    let o = p * along
                    d[4 * p] = s[o]; d[4 * p + 1] = s1[o]; d[4 * p + 2] = s2[o]; d[4 * p + 3] = s3[o]
                }
            }
        } else {
            for p in 0..<k { for w in 0..<4 { d[4 * p + w] = w < width ? s[p * along + w * across] : 0 } }
        }
    }

    /// Products too small (or too thin) to pack.
    private static func small(_ m: Int, _ n: Int, _ k: Int, _ a: UnsafePointer<Double>, _ aRow: Int, _ aCol: Int,
                              _ b: UnsafePointer<Double>, _ bRow: Int, _ bCol: Int,
                              _ c: UnsafeMutablePointer<Double>, _ ldc: Int, _ alpha: Double) {
        if bCol == 1 && n >= 4 {
            for i in 0..<m {
                let row = c + i * ldc
                for p in 0..<k { let f = a[i * aRow + p * aCol]; if f != 0 { axpy(alpha * f, b + p * bRow, row, n) } }
            }
        } else if aCol == 1 && bRow == 1 {
            for i in 0..<m { for j in 0..<n { c[i * ldc + j] += alpha * dot(a + i * aRow, b + j * bCol, k) } }
        } else {
            for i in 0..<m { for j in 0..<n {
                var s = 0.0
                for p in 0..<k { s += a[i * aRow + p * aCol] * b[p * bRow + j * bCol] }
                c[i * ldc + j] += alpha * s
            } }
        }
    }

    /// Copies the lower triangle of an n×n matrix onto the upper one.
    static func mirrorLower(_ c: UnsafeMutablePointer<Double>, _ n: Int, parallel: Bool = false) {
        let block = 64, blocks = (n + block - 1) / block
        forEach(blocks, parallel: parallel && n > 512) { bi in
            let i0 = bi * block, i1 = min(n, i0 + block)
            for bj in 0...bi {
                let j0 = bj * block
                for i in i0..<i1 { for j in j0..<min(i, j0 + block) { c[j * n + i] = c[i * n + j] } }
            }
        }
    }

    // MARK: Array forms

    /// Aᵀ·B for two k×n row-major matrices whose product is symmetric (n×n, computed as one triangle).
    static func symmetricProduct(transposed a: [Double], _ b: [Double], rows k: Int, n: Int) -> [Double] {
        precondition(a.count >= k * n && b.count >= k * n)
        var c = [Double](repeating: 0, count: n * n)
        guard n > 0, k > 0 else { return c }
        c.withUnsafeMutableBufferPointer { pc in a.withUnsafeBufferPointer { pa in b.withUnsafeBufferPointer { pb in
            product(m: n, n: n, k: k, pa.baseAddress!, 1, n, pb.baseAddress!, n, 1, pc.baseAddress!, n, lower: true, parallel: true)
            mirrorLower(pc.baseAddress!, n, parallel: true)
        } } }
        return c
    }

    /// Aᵀ·B for two k×n row-major matrices.
    static func product(transposed a: [Double], _ b: [Double], rows k: Int, n: Int) -> [Double] {
        precondition(a.count >= k * n && b.count >= k * n)
        var c = [Double](repeating: 0, count: n * n)
        guard n > 0, k > 0 else { return c }
        c.withUnsafeMutableBufferPointer { pc in a.withUnsafeBufferPointer { pa in b.withUnsafeBufferPointer { pb in
            product(m: n, n: n, k: k, pa.baseAddress!, 1, n, pb.baseAddress!, n, 1, pc.baseAddress!, n, parallel: true)
        } } }
        return c
    }

    // MARK: Exponential

    /// e^x for x ≤ 0 (values below −708 are taken as −708), to about 1 ulp: Cody–Waite reduction and the rational
    /// approximation of the Cephes library, e^r = 1 + 2 r P(r²) / (Q(r²) − r P(r²)).
    @inline(__always)
    static func exp4(_ v: V4) -> V4 {
        let x = v.replacing(with: -708, where: v .< -708)
        // Adding 1.5·2⁵² rounds to the nearest integer and leaves it in the low bits.
        let shift = V4(repeating: 6755399441055744.0)
        let t = x * 1.4426950408889634073599 + shift
        let n = t - shift
        let r = (x - n * 6.93145751953125e-1) - n * 1.42860682030941723212e-6
        let z = r * r
        let p0 = z * 1.26177193074810590878e-4 + 3.02994407707441961300e-2
        let p = r * (p0 * z + 9.99999999999999999910e-1)
        let q0 = z * 3.00198505138664455042e-6 + 2.52448340349684104192e-3
        let q1 = q0 * z + 2.27265548208155028766e-1
        let q = q1 * z + 2.00000000000000000009
        let e = V4(repeating: 1) + 2 * (p / (q - p))
        // × 2ⁿ through the exponent bits.
        let bits = (unsafeBitCast(t, to: SIMD4<UInt64>.self) &+ SIMD4<UInt64>(repeating: 1023)) &<< SIMD4<UInt64>(repeating: 52)
        return e * unsafeBitCast(bits, to: V4.self)
    }
}
