import Foundation

/// Eigenvalues and eigenvectors of dense symmetric matrices (n in the thousands) in portable Swift: blocked Householder
/// reduction to tridiagonal form (Dongarra, Sorensen & Hammarling, J. Comput. Appl. Math. 27, 215 (1989)), then implicit
/// QL (Bowdler et al., Numer. Math. 11, 293 (1968)) whose rotations are collected and applied in batches, a few columns
/// per task. Split over the cores by rows or columns, so results don't depend on the number of threads.
enum SymmetricEigen {
    private static let block = 32

    /// Eigenvalues in ascending order; row k of `vectors` (n×n, row-major) is the eigenvector of `values[k]`.
    /// Nil if the iteration does not converge (NaN or infinite input).
    static func decompose(_ matrix: [Double], n: Int) -> (values: [Double], vectors: [Double])? {
        precondition(matrix.count >= n * n)
        guard n > 0 else { return ([], []) }
        var scale = 0.0
        for v in matrix { if !v.isFinite { return nil }; scale = max(scale, abs(v)) }
        var vectors = [Double](repeating: 0, count: n * n)
        for i in 0..<n { vectors[i * n + i] = 1 }
        if scale == 0 { return ([Double](repeating: 0, count: n), vectors) }
        var d = [Double](repeating: 0, count: n), e = d
        var ok = false
        do {
            // Scaled to ≤ 1, so squares neither overflow nor underflow.
            let inv = 1 / scale
            var a = matrix.map { $0 * inv }
            var tau = [Double](repeating: 0, count: n)
            a.withUnsafeMutableBufferPointer { pa in vectors.withUnsafeMutableBufferPointer { pv in
            d.withUnsafeMutableBufferPointer { pd in e.withUnsafeMutableBufferPointer { pe in tau.withUnsafeMutableBufferPointer { pt in
                tridiagonalise(pa.baseAddress!, n, pd.baseAddress!, pe.baseAddress!, pt.baseAddress!)
                accumulate(pa.baseAddress!, n, pt.baseAddress!, pv.baseAddress!)
            } } } } }
        }
        vectors.withUnsafeMutableBufferPointer { pv in
            d.withUnsafeMutableBufferPointer { pd in e.withUnsafeMutableBufferPointer { pe in
                ok = ql(pd.baseAddress!, pe.baseAddress!, n, pv.baseAddress!)
                guard ok else { return }
                // Ascending order (selection: at most n row swaps).
                let v = pv.baseAddress!
                for i in 0..<n {
                    var k = i
                    for j in (i + 1)..<max(n, i + 1) where pd[j] < pd[k] { k = j }
                    if k != i {
                        (pd[i], pd[k]) = (pd[k], pd[i])
                        for t in 0..<n { let x = v[i * n + t]; v[i * n + t] = v[k * n + t]; v[k * n + t] = x }
                    }
                }
            } }
        }
        guard ok else { return nil }
        return (d.map { $0 * scale }, vectors)
    }

    /// Reduces `a` to tridiagonal form: diagonal `d`, off-diagonal `e[i]` between i and i + 1. The Householder vectors
    /// (v[c + 1] = 1) are left in row c of `a`, right of the diagonal, with their factors in `tau`.
    private static func tridiagonalise(_ a: UnsafeMutablePointer<Double>, _ n: Int, _ d: UnsafeMutablePointer<Double>,
                                       _ e: UnsafeMutablePointer<Double>, _ tau: UnsafeMutablePointer<Double>) {
        // Rows 0..<nb hold V, nb..<2nb hold W, 2nb..<3nb hold V again: the trailing update A −= VᵀW + WᵀV is then
        // one product of rows 0..<2nb with rows nb..<3nb.
        let nb = block
        let vw = UnsafeMutablePointer<Double>.allocate(capacity: 3 * nb * n)
        defer { vw.deallocate() }
        var p = 0
        while p < n - 1 {
            vw.update(repeating: 0, count: 3 * nb * n)
            let end = min(p + nb, n - 1)
            for c in p..<end {
                let j = c - p
                let x = vw + j * n, w = vw + (nb + j) * n
                let c1 = c + 1, m = n - c1
                // Row c of the matrix as updated by the panel so far.
                (x + c).update(from: a + c * n + c, count: n - c)
                for i in 0..<j {
                    let vi = vw + i * n, wi = vw + (nb + i) * n
                    let f = -vi[c], g = -wi[c]
                    DenseKernels.axpy(f, wi + c, x + c, n - c)
                    DenseKernels.axpy(g, vi + c, x + c, n - c)
                }
                d[c] = x[c]
                x[c] = 0
                let alpha = x[c1]
                let rest = m > 1 ? DenseKernels.dot(x + c1 + 1, x + c1 + 1, m - 1) : 0
                if rest == 0 {
                    // Nothing to eliminate.
                    e[c] = alpha; tau[c] = 0
                    (x + c1).update(repeating: 0, count: m)
                } else {
                    let r = (alpha * alpha + rest).squareRoot()
                    let beta = alpha >= 0 ? -r : r
                    e[c] = beta
                    let t = (beta - alpha) / beta
                    tau[c] = t
                    let s = 1 / (alpha - beta)
                    for i in (c1 + 1)..<n { x[i] *= s }
                    x[c1] = 1
                    // w = τ (A − VᵀW − WᵀV) v − ½ τ (w·v) v
                    let v = x + c1
                    let rows = 32, tasks = (m + rows - 1) / rows
                    DenseKernels.forEach(tasks, parallel: m > 300) { task in
                        for r in (c1 + task * rows)..<min(n, c1 + (task + 1) * rows) { w[r] = DenseKernels.dot(a + r * n + c1, v, m) }
                    }
                    for i in 0..<j {
                        let vi = vw + i * n + c1, wi = vw + (nb + i) * n + c1
                        let f = -DenseKernels.dot(wi, v, m), g = -DenseKernels.dot(vi, v, m)
                        DenseKernels.axpy(f, vi, w + c1, m)
                        DenseKernels.axpy(g, wi, w + c1, m)
                    }
                    for i in c1..<n { w[i] *= t }
                    DenseKernels.axpy(-0.5 * t * DenseKernels.dot(w + c1, v, m), v, w + c1, m)
                }
                (a + c * n + c1).update(from: x + c1, count: m)
                (vw + (2 * nb + j) * n + c1).update(from: x + c1, count: m)
            }
            let s = n - end
            DenseKernels.product(m: s, n: s, k: 2 * nb, vw + end, 1, n, vw + nb * n + end, n, 1, a + end * n + end, n,
                                 alpha: -1, accumulate: true, parallel: true)
            p = end
        }
        d[n - 1] = a[(n - 1) * n + n - 1]
        e[n - 1] = 0
    }

    /// Turns the identity in `r` into Qᵀ (row k is column k of Q = H₀H₁…), from the vectors `tridiagonalise` left in `a`,
    /// a panel of reflectors at a time in compact form: H_p…H_{p+nb−1} = 1 − Vᵀ T V with T upper triangular.
    private static func accumulate(_ a: UnsafePointer<Double>, _ n: Int, _ tau: UnsafePointer<Double>, _ r: UnsafeMutablePointer<Double>) {
        guard n > 1 else { return }
        let nb = block
        let v = UnsafeMutablePointer<Double>.allocate(capacity: nb * n)
        let y = UnsafeMutablePointer<Double>.allocate(capacity: nb * n), y2 = UnsafeMutablePointer<Double>.allocate(capacity: nb * n)
        defer { v.deallocate(); y.deallocate(); y2.deallocate() }
        var t = [Double](repeating: 0, count: nb * nb), z = [Double](repeating: 0, count: nb)
        var p = ((n - 2) / nb) * nb
        while p >= 0 {
            let k = min(nb, n - 1 - p), o = p + 1, s = n - o
            v.update(repeating: 0, count: k * s)
            for i in 0..<k { (v + i * s + i).update(from: a + (p + i) * n + o + i, count: s - i) }
            for i in 0..<(nb * nb) { t[i] = 0 }
            for i in 0..<k {
                let ti = tau[p + i]
                t[i * nb + i] = ti
                for j in 0..<i { z[j] = DenseKernels.dot(v + j * s, v + i * s, s) }
                for j in 0..<i {
                    var sum = 0.0
                    for q in j..<i { sum += t[j * nb + q] * z[q] }
                    t[j * nb + i] = -ti * sum
                }
            }
            // R ← R (1 − Vᵀ Tᵀ V) on the trailing block (R is still the identity elsewhere).
            let sub = r + o * n + o
            DenseKernels.product(m: s, n: k, k: s, sub, n, 1, v, 1, s, y, k, parallel: true)
            for row in 0..<s {
                for j in 0..<k {
                    var sum = 0.0
                    for i in j..<k { sum += y[row * k + i] * t[j * nb + i] }
                    y2[row * k + j] = sum
                }
            }
            DenseKernels.product(m: s, n: s, k: k, y2, k, 1, v, s, 1, sub, n, alpha: -1, accumulate: true, parallel: true)
            p -= nb
        }
    }

    /// One QL sweep: rotations of the row pairs (top, top + 1), (top − 1, top), … , `count` of them from `first`.
    private struct Sweep { var top: Int, count: Int, first: Int }

    /// Eigenvalues of the tridiagonal matrix (in `d`); the rows of `r` are rotated along.
    private static func ql(_ d: UnsafeMutablePointer<Double>, _ e: UnsafeMutablePointer<Double>, _ n: Int, _ r: UnsafeMutablePointer<Double>) -> Bool {
        let eps = Double.ulpOfOne
        var norm = 0.0
        for i in 0..<n { norm = max(norm, abs(d[i]) + abs(e[i])) }
        let negligible = norm * eps * 0.01
        var sweeps: [Sweep] = [], cs: [Double] = []
        let limit = 2 * max(4096, 48 * n)
        cs.reserveCapacity(limit + 2 * n)
        func flush() {
            apply(sweeps, cs, n, r)
            sweeps.removeAll(keepingCapacity: true); cs.removeAll(keepingCapacity: true)
        }
        for l in 0..<n {
            var iterations = 0
            while true {
                var m = l
                while m < n - 1 {
                    let size = abs(e[m])
                    if size <= eps * (abs(d[m]) + abs(d[m + 1])) || size <= negligible { break }
                    m += 1
                }
                if m == l { break }
                iterations += 1
                if iterations > 80 { return false }
                var g = (d[l + 1] - d[l]) / (2 * e[l])
                var h = (g * g + 1).squareRoot()
                g = d[m] - d[l] + e[l] / (g >= 0 ? g + h : g - h)
                var s = 1.0, c = 1.0, p = 0.0
                var sweep = Sweep(top: m - 1, count: 0, first: cs.count)
                var i = m - 1
                var split = false
                while i >= l {
                    let f = s * e[i], b = c * e[i]
                    h = (f * f + g * g).squareRoot()
                    e[i + 1] = h
                    if h == 0 { d[i + 1] -= p; e[m] = 0; split = true; break }
                    s = f / h; c = g / h
                    g = d[i + 1] - p
                    h = (d[i] - g) * s + 2 * c * b
                    p = s * h
                    d[i + 1] = g + p
                    g = c * h - b
                    cs.append(c); cs.append(s)
                    sweep.count += 1
                    i -= 1
                }
                if sweep.count > 0 { sweeps.append(sweep) }
                if cs.count >= limit { flush() }
                if split { continue }
                d[l] -= p; e[l] = g; e[m] = 0
            }
        }
        flush()
        return true
    }

    /// Applies collected sweeps to the rows of `r`: four columns at a time, copied out so that they stay in L1.
    private static func apply(_ sweeps: [Sweep], _ cs: [Double], _ n: Int, _ r: UnsafeMutablePointer<Double>) {
        guard !sweeps.isEmpty else { return }
        var lo = n, hi = 0
        for s in sweeps { lo = min(lo, s.top - s.count + 1); hi = max(hi, s.top + 1) }
        let strips = (n + 3) / 4, perTask = 4, tasks = (strips + perTask - 1) / perTask
        let rows = hi - lo + 1
        sweeps.withUnsafeBufferPointer { sw in cs.withUnsafeBufferPointer { rot in
            let q = rot.baseAddress!
            DenseKernels.forEach(tasks, parallel: cs.count * n > 200_000) { task in
                let buf = UnsafeMutablePointer<Double>.allocate(capacity: 4 * rows)
                defer { buf.deallocate() }
                for strip in (task * perTask)..<min(strips, (task + 1) * perTask) {
                    let j = strip * 4, width = min(4, n - j)
                    if width == 4 {
                        for i in 0..<rows { DenseKernels.store(DenseKernels.load(r + (lo + i) * n + j), buf + 4 * i) }
                    } else {
                        for i in 0..<rows { for w in 0..<4 { buf[4 * i + w] = w < width ? r[(lo + i) * n + j + w] : 0 } }
                    }
                    for s in sw {
                        var row = buf + 4 * (s.top - lo)
                        var upper = DenseKernels.load(row + 4)
                        var t = q + s.first
                        for _ in 0..<s.count {
                            let cv = SIMD4<Double>(repeating: t[0]), sv = SIMD4<Double>(repeating: t[1])
                            let lower = DenseKernels.load(row)
                            DenseKernels.store(sv * lower + cv * upper, row + 4)
                            upper = cv * lower - sv * upper
                            row -= 4; t += 2
                        }
                        DenseKernels.store(upper, row + 4)
                    }
                    if width == 4 {
                        for i in 0..<rows { DenseKernels.store(DenseKernels.load(buf + 4 * i), r + (lo + i) * n + j) }
                    } else {
                        for i in 0..<rows { for w in 0..<width { r[(lo + i) * n + j + w] = buf[4 * i + w] } }
                    }
                }
            }
        } }
    }
}
