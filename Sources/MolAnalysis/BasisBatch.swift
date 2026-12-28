import Foundation
import MolCore
import MolIO
import MolSIMD

// Basis functions and orbitals at compact batches of points, for the grid and quadrature evaluators. A batch keeps only
// the shells that reach it, computes their radial parts four points at a time and forms the orbitals with one packed
// product (DenseKernels): ψ (orbitals × points) = C (orbitals × functions) · χ (functions × points).

/// Coordinates (Bohr) and scratch space of one worker; `capacity` points at most.
final class BasisBatch {
    typealias V4 = SIMD4<Double>

    let evaluator: OrbitalEvaluator
    /// Points per row, a multiple of 4: a batch is padded with copies of its last point.
    let capacity: Int
    let x: UnsafeMutablePointer<Double>, y: UnsafeMutablePointer<Double>, z: UnsafeMutablePointer<Double>
    /// Values (functions × `stride`). With gradients each row has four equal parts: χ, ∂χ/∂x, ∂χ/∂y and ∂χ/∂z.
    let values: UnsafeMutablePointer<Double>
    private(set) var stride = 0
    /// The functions in the rows of `values`.
    private(set) var active: [Int] = []
    private let scratch: UnsafeMutablePointer<Double>
    private let gradients: Bool

    init(_ evaluator: OrbitalEvaluator, capacity n: Int, gradients: Bool = false) {
        self.evaluator = evaluator
        self.gradients = gradients
        capacity = (n + 3) / 4 * 4
        x = .allocate(capacity: capacity); y = .allocate(capacity: capacity); z = .allocate(capacity: capacity)
        values = .allocate(capacity: max(1, capacity * (gradients ? 4 : 1) * evaluator.functionCount))
        // dx, dy, dz, r², R, R', S, S', then the powers 1…7 of dx, dy, dz.
        scratch = .allocate(capacity: capacity * (8 + 21))
        active.reserveCapacity(evaluator.functionCount)
    }

    deinit { x.deallocate(); y.deallocate(); z.deallocate(); values.deallocate(); scratch.deallocate() }

    /// Fills `values` and `active` for the first `n` points.
    func evaluate(count n: Int) {
        active.removeAll(keepingCapacity: true)
        guard n > 0 else { return }
        let np = (n + 3) / 4 * 4
        stride = np * (gradients ? 4 : 1)
        for p in n..<max(np, n) { x[p] = x[n - 1]; y[p] = y[n - 1]; z[p] = z[n - 1] }
        // Bounding sphere of the batch.
        var lx = x[0], hx = lx, ly = y[0], hy = ly, lz = z[0], hz = lz
        for p in 1..<np {
            lx = min(lx, x[p]); hx = max(hx, x[p]); ly = min(ly, y[p]); hy = max(hy, y[p]); lz = min(lz, z[p]); hz = max(hz, z[p])
        }
        let mx = 0.5 * (lx + hx), my = 0.5 * (ly + hy), mz = 0.5 * (lz + hz)
        let radius = 0.5 * ((hx - lx) * (hx - lx) + (hy - ly) * (hy - ly) + (hz - lz) * (hz - lz)).squareRoot()
        let c = capacity
        let dx = scratch, dy = scratch + c, dz = scratch + 2 * c, r2 = scratch + 3 * c
        let rad = scratch + 4 * c, rad1 = scratch + 5 * c, srad = scratch + 6 * c, srad1 = scratch + 7 * c
        for (si, sh) in evaluator.shells.enumerated() {
            let ax = mx - sh.center.x, ay = my - sh.center.y, az = mz - sh.center.z
            let reach = sh.cutoff + radius
            if ax * ax + ay * ay + az * az > reach * reach { continue }
            let cx = V4(repeating: sh.center.x), cy = V4(repeating: sh.center.y), cz = V4(repeating: sh.center.z)
            var low = V4(repeating: .infinity)
            for p in Swift.stride(from: 0, to: np, by: 4) {
                let u = DenseKernels.load(x + p) - cx, v = DenseKernels.load(y + p) - cy, w = DenseKernels.load(z + p) - cz
                let d = u * u + v * v + w * w
                DenseKernels.store(u, dx + p); DenseKernels.store(v, dy + p); DenseKernels.store(w, dz + p); DenseKernels.store(d, r2 + p)
                low = low.replacing(with: d, where: d .< low)
            }
            let r2min = min(min(low[0], low[1]), min(low[2], low[3]))
            if r2min >= sh.cutoff2 { continue }

            // Radial parts R = Σ d e^{−α r²} and, for gradients, R' = Σ −2α d e^{−α r²} (∂R/∂x = x R').
            let hasS = sh.sRadial != nil
            rad.update(repeating: 0, count: np); rad1.update(repeating: 0, count: np)
            if hasS { srad.update(repeating: 0, count: np); srad1.update(repeating: 0, count: np) }
            for (q, a) in sh.exponents.enumerated() where r2min < sh.primitiveReach2[q] {
                let na = V4(repeating: -a), d = sh.radial[q], ds = sh.sRadial?[q] ?? 0
                for p in Swift.stride(from: 0, to: np, by: 4) {
                    let e = DenseKernels.exp4(na * DenseKernels.load(r2 + p))
                    DenseKernels.store(DenseKernels.load(rad + p) + d * e, rad + p)
                    if gradients { DenseKernels.store(DenseKernels.load(rad1 + p) + (-2 * a * d) * e, rad1 + p) }
                    if hasS {
                        DenseKernels.store(DenseKernels.load(srad + p) + ds * e, srad + p)
                        if gradients { DenseKernels.store(DenseKernels.load(srad1 + p) + (-2 * a * ds) * e, srad1 + p) }
                    }
                }
            }

            var function = evaluator.offsets[si]
            if hasS {
                let o = values + active.count * stride
                for p in 0..<np { o[p] = srad[p] }
                if gradients { for p in 0..<np { o[np + p] = dx[p] * srad1[p]; o[2 * np + p] = dy[p] * srad1[p]; o[3 * np + p] = dz[p] * srad1[p] } }
                active.append(function); function += 1
            }
            let nf = sh.lFunctionCount
            let out = values + active.count * stride
            for f in 0..<nf { active.append(function + f) }
            angular(sh, np, out, dx, dy, dz, rad, rad1)
        }
    }

    /// Rows of the l-part of a shell: Σ_k W_fk · x^i y^j z^k · R (and the derivatives).
    private func angular(_ sh: PreparedShell, _ np: Int, _ out: UnsafeMutablePointer<Double>,
                         _ dx: UnsafePointer<Double>, _ dy: UnsafePointer<Double>, _ dz: UnsafePointer<Double>,
                         _ rad: UnsafePointer<Double>, _ rad1: UnsafePointer<Double>) {
        let c = capacity, st = stride, nf = sh.lFunctionCount
        if sh.l == 0 {
            let w = sh.transform[0]
            for p in 0..<np { out[p] = w * rad[p] }
            if gradients { for p in 0..<np { let r = w * rad1[p]; out[np + p] = dx[p] * r; out[2 * np + p] = dy[p] * r; out[3 * np + p] = dz[p] * r } }
            return
        }
        if sh.l == 1 {
            let axes = [dx, dy, dz]
            for f in 0..<3 {
                let o = out + f * st, u = axes[f]
                for p in 0..<np { o[p] = u[p] * rad[p] }
                if gradients {
                    for d in 0..<3 {
                        let g = o + (d + 1) * np, t = axes[d]
                        for p in 0..<np { g[p] = u[p] * t[p] * rad1[p] }
                    }
                    let g = o + (f + 1) * np
                    for p in 0..<np { g[p] += rad[p] }
                }
            }
            return
        }
        // Powers 1…l of dx, dy and dz: power[axis][e − 1].
        let powers = scratch + 8 * c
        for (axis, u) in [dx, dy, dz].enumerated() {
            let first = powers + axis * 7 * c
            for p in 0..<np { first[p] = u[p] }
            for e in 1..<sh.l { let a = first + (e - 1) * c, b = first + e * c; for p in 0..<np { b[p] = a[p] * u[p] } }
        }
        let one = V4(repeating: 1)
        for f in 0..<nf { (out + f * st).update(repeating: 0, count: gradients ? st : np) }
        let nm = sh.monomials.count
        @inline(__always) func pw(_ axis: Int, _ e: Int, _ p: Int) -> V4 { e == 0 ? one : DenseKernels.load(powers + (axis * 7 + e - 1) * c + p) }
        for (k, m) in sh.monomials.enumerated() {
            for p in Swift.stride(from: 0, to: np, by: 4) {
                let a = pw(0, m.0, p), b = pw(1, m.1, p), d = pw(2, m.2, p), r = DenseKernels.load(rad + p)
                let mono = a * b * d
                let v = mono * r
                for f in 0..<nf {
                    let w = sh.transform[f * nm + k]
                    if w != 0 { let o = out + f * st + p; DenseKernels.store(DenseKernels.load(o) + w * v, o) }
                }
                guard gradients else { continue }
                let r1 = mono * DenseKernels.load(rad1 + p)
                var gx = r1 * DenseKernels.load(dx + p), gy = r1 * DenseKernels.load(dy + p), gz = r1 * DenseKernels.load(dz + p)
                if m.0 > 0 { gx += Double(m.0) * pw(0, m.0 - 1, p) * b * d * r }
                if m.1 > 0 { gy += Double(m.1) * a * pw(1, m.1 - 1, p) * d * r }
                if m.2 > 0 { gz += Double(m.2) * a * b * pw(2, m.2 - 1, p) * r }
                for f in 0..<nf {
                    let w = sh.transform[f * nm + k]
                    if w == 0 { continue }
                    let o = out + f * st + p
                    DenseKernels.store(DenseKernels.load(o + np) + w * gx, o + np)
                    DenseKernels.store(DenseKernels.load(o + 2 * np) + w * gy, o + 2 * np)
                    DenseKernels.store(DenseKernels.load(o + 3 * np) + w * gz, o + 3 * np)
                }
            }
        }
    }
}

/// What a field needs at each batch: orbitals with weights, or a density matrix.
struct FieldKernel: Sendable {
    /// Orbitals as rows (`count` × functions); for a density matrix, its rows.
    let rows: [Double]
    let count: Int
    let weights: [Double]
    let functions: Int
    enum Mode { case orbital, density, matrix }
    let mode: Mode
    /// Functions from which a density matrix is worth splitting into its natural orbitals.
    static let splitFrom = 160

    init(_ field: OrbitalEvaluator.Field, functions n: Int) {
        functions = n
        switch field {
        case .orbital(let c):
            precondition(c.count == n, "coefficient count \(c.count) != basis functions \(n)")
            rows = c; count = 1; weights = [1]; mode = .orbital
        case .orbitalDensity(let orbs, let w):
            let keep = orbs.indices.filter { $0 < w.count && w[$0] != 0 }
            var r: [Double] = []
            r.reserveCapacity(keep.count * n)
            for i in keep { precondition(orbs[i].count >= n); r += orbs[i].prefix(n) }
            rows = r; count = keep.count; weights = keep.map { w[$0] }; mode = .density
        case .densityMatrix(let p):
            precondition(p.count == n * n)
            // P = Σ_k λ_k v_k v_kᵀ: an SCF density has only as many non-zero λ as occupied orbitals. The rest is the
            // rounding of the file's printed digits: it is dropped below 3e-7 of the largest λ.
            if n >= Self.splitFrom, let e = SymmetricEigen.decompose(p, n: n) {
                let order = e.values.indices.sorted { abs(e.values[$0]) > abs(e.values[$1]) }
                let cut = 3e-7 * abs(e.values[order[0]])
                let used = order.firstIndex { abs(e.values[$0]) <= cut } ?? n
                if used < n / 2 {
                    var r: [Double] = []
                    r.reserveCapacity(used * n)
                    for k in order.prefix(used) { r += e.vectors[(k * n)..<((k + 1) * n)] }
                    rows = r; count = used; weights = order.prefix(used).map { e.values[$0] }; mode = .density
                    return
                }
            }
            rows = p; count = n; weights = []; mode = .matrix
        }
    }

    /// Scratch of one worker.
    final class Work {
        fileprivate var compact: [Double] = []
        fileprivate var psi: [Double]
        init(_ k: FieldKernel, capacity: Int) { psi = [Double](repeating: 0, count: max(1, k.count * ((capacity + 3) / 4 * 4))) }
    }

    /// The field at the first `n` points of an evaluated batch.
    func evaluate(_ b: BasisBatch, count n: Int, _ work: Work, into out: UnsafeMutablePointer<Double>) {
        for p in 0..<n { out[p] = 0 }
        let na = b.active.count, np = (n + 3) / 4 * 4
        guard na > 0, count > 0 else { return }
        // The rows' coefficients of the functions that reach this batch.
        let nr = mode == .matrix ? na : count
        if work.compact.count < nr * na { work.compact = [Double](repeating: 0, count: nr * na) }
        rows.withUnsafeBufferPointer { rb in work.compact.withUnsafeMutableBufferPointer { cb in
        b.active.withUnsafeBufferPointer { ab in work.psi.withUnsafeMutableBufferPointer { pb in
            let r = rb.baseAddress!, c = cb.baseAddress!, active = ab.baseAddress!, psi = pb.baseAddress!
            for i in 0..<nr {
                let src = r + (mode == .matrix ? active[i] : i) * functions, dst = c + i * na
                for t in 0..<na { dst[t] = src[active[t]] }
            }
            DenseKernels.product(m: nr, n: np, k: na, c, na, 1, b.values, b.stride, 1, psi, np)
            switch mode {
            case .orbital: for p in 0..<n { out[p] = psi[p] }
            case .density:
                for i in 0..<nr {
                    let w = weights[i], row = psi + i * np
                    for p in 0..<n { out[p] += w * row[p] * row[p] }
                }
            case .matrix:
                for i in 0..<nr {
                    let row = psi + i * np, chi = b.values + i * b.stride
                    for p in 0..<n { out[p] += row[p] * chi[p] }
                }
            }
        } } } }
    }
}

/// Blocks of a grid, evaluated one per task: compact, so that few functions reach each.
struct GridBlocks {
    let counts: [Int], edges: [Int], blocks: [Int]
    init(_ grid: GridSpec, edges: [Int]) {
        counts = grid.counts
        self.edges = edges
        blocks = zip(grid.counts, edges).map { ($0 + $1 - 1) / $1 }
    }
    var count: Int { blocks[0] * blocks[1] * blocks[2] }
    var capacity: Int { edges[0] * edges[1] * edges[2] }

    func ranges(_ t: Int) -> (Range<Int>, Range<Int>, Range<Int>) {
        let k = t % blocks[2], ij = t / blocks[2]
        func r(_ b: Int, _ axis: Int) -> Range<Int> { (b * edges[axis])..<min(counts[axis], (b + 1) * edges[axis]) }
        return (r(ij / blocks[1], 0), r(ij % blocks[1], 1), r(k, 2))
    }
}

/// Scratch objects shared by the tasks of a parallel loop: as many are made as run at the same time.
final class WorkerPool<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var free: [T] = []
    private let make: () -> T
    init(_ make: @escaping () -> T) { self.make = make }
    func use(_ body: (T) -> Void) {
        lock.lock()
        let item = free.popLast()
        lock.unlock()
        let w = item ?? make()
        body(w)
        lock.lock(); free.append(w); lock.unlock()
    }
}

/// Orders scattered points so that each run of `chunk` is compact: `index` (consecutive points, such as some radial shells
/// of one atom) is halved along its longest side until a chunk is left.
enum PointOrder {
    static func compact(_ points: UnsafePointer<Vec3>, _ index: UnsafeMutableBufferPointer<Int32>, chunk: Int) {
        let n = index.count
        guard n > chunk else { return }
        var a = points[Int(index[0])], b = a
        for i in 1..<n { let p = points[Int(index[i])]; a = simd_min(a, p); b = simd_max(b, p) }
        let e = b - a
        // Already compact (shells close to a nucleus).
        if max(e.x, max(e.y, e.z)) < 1.5 { return }
        let axis = e.x >= e.y && e.x >= e.z ? 0 : e.y >= e.z ? 1 : 2
        var part = index
        part.sort { p, q in
            let u = points[Int(p)][axis], v = points[Int(q)][axis]
            return u != v ? u < v : p < q
        }
        let half = (n / chunk + 1) / 2 * chunk
        compact(points, UnsafeMutableBufferPointer(rebasing: index[0..<half]), chunk: chunk)
        compact(points, UnsafeMutableBufferPointer(rebasing: index[half..<n]), chunk: chunk)
    }
}
