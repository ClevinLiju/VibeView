import Foundation
import MolCore
import MolIO
import MolSIMD

/// Evaluates basis functions, molecular orbitals and densities on points or grids.
/// Grids are cut into small blocks and scattered points into compact batches, on all cores: each computes only the
/// shells that reach it and forms the orbitals with one packed product (BasisBatch.swift, DenseKernels.swift).
public struct OrbitalEvaluator: Sendable {
    public let basis: AnalysisBasis
    let shells: [PreparedShell]
    let offsets: [Int]
    public let functionCount: Int

    public init(basis: AnalysisBasis) {
        self.basis = basis
        self.shells = basis.shells.map(BasisPreparation.prepare)
        var off: [Int] = [], n = 0
        for s in shells { off.append(n); n += s.functionCount }
        self.offsets = off
        self.functionCount = n
    }

    public init(basis: BasisSet) { self.init(basis: AnalysisBasis(basis)) }
    public init(wavefunction: Wavefunction) { self.init(basis: wavefunction.basis) }

    // MARK: Point evaluation

    /// Basis-function values at `n` points (Bohr), written point-major into `out[n * functionCount]`: the plain version,
    /// for a few points and as the reference of the checks.
    func basisValues(_ px: UnsafePointer<Double>, _ py: UnsafePointer<Double>, _ pz: UnsafePointer<Double>, n: Int,
                     out: UnsafeMutablePointer<Double>, scratch: UnsafeMutablePointer<Double>) {
        let nbf = functionCount
        out.update(repeating: 0, count: n * nbf)
        let r2 = scratch, tmp = scratch + n, rad = scratch + 2 * n, srad = scratch + 3 * n
        let dx = scratch + 4 * n, dy = scratch + 5 * n, dz = scratch + 6 * n
        let pw = UnsafeMutablePointer<Double>.allocate(capacity: 24)
        // Points inside a shell's cutoff, packed: when only some are, the exponentials are taken for those alone
        // (scattered spread-out points, such as a Becke grid's outer shells, are near few shells at a time).
        let near = UnsafeMutablePointer<Int>.allocate(capacity: max(1, n))
        let packed = UnsafeMutablePointer<Double>.allocate(capacity: max(1, 3 * n))
        defer { pw.deallocate(); near.deallocate(); packed.deallocate() }
        for (si, sh) in shells.enumerated() {
            var m = 0
            for p in 0..<n {
                let x = px[p] - sh.center.x, y = py[p] - sh.center.y, z = pz[p] - sh.center.z
                dx[p] = x; dy[p] = y; dz[p] = z
                let d = x * x + y * y + z * z
                r2[p] = d
                if d < sh.cutoff2 { near[m] = p; m += 1 }
            }
            guard m > 0 else { continue }
            let all = m == n
            // Same arithmetic per point either way; packed points are scattered back into rad / srad.
            let r2p = all ? r2 : packed, radp = all ? rad : packed + n, sradp = all ? srad : packed + 2 * n
            if !all { for k in 0..<m { r2p[k] = r2[near[k]] } }
            radp.update(repeating: 0, count: m)
            if sh.sRadial != nil { sradp.update(repeating: 0, count: m) }
            for (pi, a) in sh.exponents.enumerated() {
                if let s = sh.sRadial {
                    PortableLA.accumulateGaussian(r2: r2p, alpha: a, count: m, tmp: tmp, c: sh.radial[pi], rad: radp,
                                                  cs: s[pi], srad: sradp)
                } else {
                    PortableLA.accumulateGaussian(r2: r2p, alpha: a, count: m, tmp: tmp, c: sh.radial[pi], rad: radp)
                }
            }
            if !all {
                for k in 0..<m { rad[near[k]] = radp[k] }
                if sh.sRadial != nil { for k in 0..<m { srad[near[k]] = sradp[k] } }
            }
            let base = offsets[si]
            let lOff = sh.sRadial == nil ? 0 : 1
            let nm = sh.monomials.count
            let nf = sh.lFunctionCount
            for p in 0..<n where r2[p] < sh.cutoff2 {
                let row = out + p * nbf + base
                if sh.sRadial != nil { row[0] = srad[p] }
                let r = rad[p]
                switch sh.l {
                case 0: row[lOff] = sh.transform[0] * r
                case 1:
                    row[lOff] = dx[p] * r; row[lOff + 1] = dy[p] * r; row[lOff + 2] = dz[p] * r
                default:
                    let L = sh.l
                    pw[0] = 1; pw[8] = 1; pw[16] = 1
                    for e in 1...L { pw[e] = pw[e - 1] * dx[p]; pw[8 + e] = pw[7 + e] * dy[p]; pw[16 + e] = pw[15 + e] * dz[p] }
                    for f in 0..<nf { row[lOff + f] = 0 }
                    sh.transform.withUnsafeBufferPointer { w in
                        for (k, m) in sh.monomials.enumerated() {
                            let v = pw[m.0] * pw[8 + m.1] * pw[16 + m.2] * r
                            if v == 0 { continue }
                            for f in 0..<nf {
                                let c = w[f * nm + k]
                                if c != 0 { row[lOff + f] += c * v }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Basis-function values at points (Bohr): `[point][function]`.
    public func basisValues(atBohr points: [Vec3]) -> [[Double]] {
        let n = points.count, nbf = functionCount
        guard n > 0 else { return [] }
        var out = [Double](repeating: 0, count: n * nbf)
        var scratch = [Double](repeating: 0, count: 7 * n)
        let xs = points.map(\.x), ys = points.map(\.y), zs = points.map(\.z)
        out.withUnsafeMutableBufferPointer { o in scratch.withUnsafeMutableBufferPointer { s in
            basisValues(xs, ys, zs, n: n, out: o.baseAddress!, scratch: s.baseAddress!)
        } }
        return (0..<n).map { Array(out[($0 * nbf)..<(($0 + 1) * nbf)]) }
    }

    /// Value of the orbital with AO `coefficients` at points (Bohr).
    public func values(coefficients: [Double], atBohr points: [Vec3]) -> [Double] {
        basisValues(atBohr: points).map { row in zip(row, coefficients).reduce(0) { $0 + $1.0 * $1.1 } }
    }

    // MARK: Grid evaluation

    /// Kind of field to evaluate on a grid.
    public enum Field: Sendable {
        /// Σ_μ c_μ χ_μ.
        case orbital([Double])
        /// Σ_i w_i |ψ_i|² over orbitals given as rows (each `functionCount` long) with weights (occupations;
        /// negative weights give spin densities).
        case orbitalDensity(orbitals: [[Double]], weights: [Double])
        /// Σ_μν P_μν χ_μ χ_ν with a full symmetric n×n matrix (row-major).
        case densityMatrix([Double])
    }

    /// Evaluates `field` on `grid` (Å). Returns `nil` if `isCancelled` became true.
    public func evaluate(_ field: Field, on grid: GridSpec, isCancelled: (@Sendable () -> Bool)? = nil, progress: GridProgress? = nil) -> VolumeGrid? {
        var values = [Float](repeating: 0, count: grid.pointCount)
        let kernel = FieldKernel(field, functions: functionCount)
        guard kernel.count > 0, !values.isEmpty else { return grid.volumeGrid(values: values) }
        let blocks = GridBlocks(grid, edges: Self.blockEdges)
        guard evaluate(kernel, on: grid, blocks, only: Array(0..<blocks.count), into: &values, isCancelled: isCancelled, progress: progress) else { return nil }
        return grid.volumeGrid(values: values)
    }

    /// Points per block along each axis.
    static let blockEdges = [8, 8, 4]

    /// Fills the blocks `list` of `values` (the whole grid, x slowest). False when cancelled: some blocks are missing then.
    func evaluate(_ kernel: FieldKernel, on grid: GridSpec, _ blocks: GridBlocks, only list: [Int], into values: inout [Float],
                  isCancelled: (@Sendable () -> Bool)?, progress: GridProgress?) -> Bool {
        let ny = grid.counts[1], nz = grid.counts[2]
        let b2a = PhysConst.angstromToBohr
        let o = grid.origin * b2a, a0 = grid.axes[0] * b2a, a1 = grid.axes[1] * b2a, a2 = grid.axes[2] * b2a
        progress?.begin(list.count)

        let cancelled = ManagedAtomicFlag()
        let pool = WorkerPool { (batch: BasisBatch(self, capacity: blocks.capacity), work: FieldKernel.Work(kernel, capacity: blocks.capacity)) }
        values.withUnsafeMutableBufferPointer { vbuf in
            nonisolated(unsafe) let vptr = vbuf.baseAddress!   // each block of the grid is written by one thread, which is waited for
            parallelLoop(list.count, cost: list.count * blocks.capacity * functionCount) { t in
                if cancelled.value { return }
                if let isCancelled, isCancelled() { cancelled.set(); return }
                defer { progress?.step() }
                let (ri, rj, rk) = blocks.ranges(list[t])
                pool.use { w in
                    let b = w.batch
                    var n = 0
                    for i in ri { for j in rj {
                        let start = o + Double(i) * a0 + Double(j) * a1
                        for k in rk { let p = start + Double(k) * a2; b.x[n] = p.x; b.y[n] = p.y; b.z[n] = p.z; n += 1 }
                    } }
                    b.evaluate(count: n)
                    withUnsafeTemporaryAllocation(of: Double.self, capacity: n) { out in
                        let f = out.baseAddress!
                        kernel.evaluate(b, count: n, w.work, into: f)
                        n = 0
                        for i in ri { for j in rj {
                            let row = vptr + (i * ny + j) * nz
                            for k in rk { row[k] = Float(f[n]); n += 1 }
                        } }
                    }
                }
            }
        }
        return !cancelled.value
    }

    /// The field at scattered points (Bohr), given so that every `chunk` consecutive ones lie close together.
    func evaluate(_ kernel: FieldKernel, atBohr points: [Vec3], chunk: Int, isCancelled: (@Sendable () -> Bool)?, progress: GridProgress?) -> [Float]? {
        var values = [Float](repeating: 0, count: points.count)
        guard kernel.count > 0, !points.isEmpty else { return values }
        let chunks = (points.count + chunk - 1) / chunk
        progress?.begin(chunks)
        let cancelled = ManagedAtomicFlag()
        let pool = WorkerPool { (batch: BasisBatch(self, capacity: chunk), work: FieldKernel.Work(kernel, capacity: chunk)) }
        values.withUnsafeMutableBufferPointer { vbuf in
            nonisolated(unsafe) let vptr = vbuf.baseAddress!   // each chunk of points is written by one thread, which is waited for
            parallelLoop(chunks, cost: points.count * functionCount) { t in
                if cancelled.value { return }
                if let isCancelled, isCancelled() { cancelled.set(); return }
                defer { progress?.step() }
                let first = t * chunk, n = min(points.count, first + chunk) - first
                pool.use { w in
                    let b = w.batch
                    for p in 0..<n { let q = points[first + p]; b.x[p] = q.x; b.y[p] = q.y; b.z[p] = q.z }
                    b.evaluate(count: n)
                    withUnsafeTemporaryAllocation(of: Double.self, capacity: n) { out in
                        kernel.evaluate(b, count: n, w.work, into: out.baseAddress!)
                        for p in 0..<n { vptr[first + p] = Float(out[p]) }
                    }
                }
            }
        }
        return cancelled.value ? nil : values
    }

    /// Async wrapper that honours Swift task cancellation.
    ///
    /// `grid` is an autoclosure so that no SIMD vector is an argument of this async function: on Windows x64,
    /// Swift 6.4.3 lowers an async function's inline `SIMD3<Double>` parameter (here `GridSpec.origin`)
    /// differently in caller and callee, and the callee dereferences garbage at entry. Callers still write
    /// `evaluateAsync(field, on: grid)`.
    public func evaluateAsync(_ field: Field, on grid: @autoclosure () -> GridSpec) async throws -> VolumeGrid {
        let grid = grid()
        let me = self
        // `Task.isCancelled` is always false on the concurrentPerform worker threads (no current task), so
        // cancellation is carried by a shared flag (see runCancellableWork).
        // `grid` (GridSpec) holds a SIMD3<Double>, so it goes in through `AsyncCapture` (Windows codegen bug).
        let input = AsyncCapture((me, field, grid))
        guard let result = await runCancellableWork({ isCancelled -> VolumeGrid? in
            let (me, field, grid) = input.value
            return me.evaluate(field, on: grid, isCancelled: isCancelled)
        }) else { throw CancellationError() }
        return result
    }

    public func moGrid(coefficients: [Double], grid: GridSpec) -> VolumeGrid {
        evaluate(.orbital(coefficients), on: grid)!
    }

    public func densityGrid(densityMatrix: [Double], grid: GridSpec) -> VolumeGrid {
        evaluate(.densityMatrix(densityMatrix), on: grid)!
    }
}

/// Tiny lock-protected flag (Sendable) for cooperative cancellation across worker threads.
final class ManagedAtomicFlag: @unchecked Sendable {
    private var flag = false
    private let lock = NSLock()
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func set() { lock.lock(); flag = true; lock.unlock() }
}

final class EvaluatorCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
