import Foundation
import MolCore
import MolSIMD

/// One orbital on a grid along x, y and z: a Gaussian is e^{−αx²} e^{−αy²} e^{−αz²}, tabulated per primitive and axis, and
/// along z a shell is its contracted radial part times a polynomial in z. No exponentials are needed per point.
///
/// A point has the same value, bit for bit, whichever part of its line is asked for.
struct AlignedOrbital: Sendable {
    typealias Shell = OrbitalEvaluator.OrbitalShell
    let grid: GridSpec
    /// Origin and steps in Bohr.
    let o: Vec3, h: Vec3
    let shells: [Shell]
    /// First row of each shell in the tables. Shells on the same centre with the same exponents (basis sets repeat them)
    /// share their rows.
    private let first: [Int]
    private let ex: [Double], ey: [Double], ez: [Double]

    /// Nil when the axes of the grid don't run along x, y and z.
    init?(_ shells: [Shell], on grid: GridSpec) {
        let b2a = PhysConst.angstromToBohr
        let a0 = grid.axes[0] * b2a, a1 = grid.axes[1] * b2a, a2 = grid.axes[2] * b2a
        guard a0.y == 0, a0.z == 0, a1.x == 0, a1.z == 0, a2.x == 0, a2.y == 0, a2.z > 0 else { return nil }
        self.grid = grid
        self.shells = shells
        let o = grid.origin * b2a, h = Vec3(a0.x, a1.y, a2.z)
        self.o = o; self.h = h
        struct Radial: Hashable { var center: Vec3; var exps: [Double] }
        var rows: [Radial: Int] = [:], first: [Int] = [], alpha: [(a: Double, center: Vec3)] = []
        for s in shells {
            let key = Radial(center: s.center, exps: s.exps)
            if let f = rows[key] { first.append(f) } else {
                rows[key] = alpha.count; first.append(alpha.count)
                for a in s.exps { alpha.append((a, s.center)) }
            }
        }
        self.first = first
        func table(_ axis: Int) -> [Double] {
            let n = grid.counts[axis], o = o[axis], h = h[axis]
            var t = [Double](repeating: 0, count: alpha.count * n)
            t.withUnsafeMutableBufferPointer { b in
                guard let p = b.baseAddress else { return }
                for (r, row) in alpha.enumerated() {
                    let c = row.center[axis]
                    for i in 0..<n { let d = o + Double(i) * h - c; p[r * n + i] = exp(-row.a * d * d) }
                }
            }
            return t
        }
        ex = table(0); ey = table(1); ez = table(2)
    }

    /// Runs of points along z on the lines (i, j) with i in `x` and j in `y`.
    struct Column: Sendable { var x: Range<Int>, y: Range<Int>, z: [Range<Int>] }

    /// Fills the points of `columns` in `values` (the whole grid, x slowest). The columns must not overlap. False when
    /// cancelled: some of them are missing then.
    func fill(_ columns: [Column], into values: inout [Float], isCancelled: (@Sendable () -> Bool)?, progress: GridProgress?) -> Bool {
        let cancelled = ManagedAtomicFlag()
        progress?.begin(columns.count)
        values.withUnsafeMutableBufferPointer { vbuf in
            guard let base = vbuf.baseAddress else { return }
            nonisolated(unsafe) let vptr = base   // each column is written by one thread, which is waited for
            let points = columns.reduce(0) { $0 + $1.x.count * $1.y.count * $1.z.reduce(0) { $0 + $1.count } }
            parallelLoop(columns.count, cost: 3 * points * shells.count) { c in
                if cancelled.value { return }
                if let isCancelled, isCancelled() { cancelled.set(); return }
                defer { progress?.step() }
                fill(columns[c], vptr)
            }
        }
        return !cancelled.value
    }

    private func fill(_ c: Column, _ values: UnsafeMutablePointer<Float>) {
        let nx = grid.counts[0], ny = grid.counts[1], nz = grid.counts[2]
        guard let zLow = c.z.first?.lowerBound, let zHigh = c.z.last?.upperBound, !c.x.isEmpty, !c.y.isEmpty else { return }
        // Shells that reach the column.
        let x0 = o.x + Double(c.x.lowerBound) * h.x, x1 = o.x + Double(c.x.upperBound - 1) * h.x
        let y0 = o.y + Double(c.y.lowerBound) * h.y, y1 = o.y + Double(c.y.upperBound - 1) * h.y
        let z0 = o.z + Double(zLow) * h.z, z1 = o.z + Double(zHigh - 1) * h.z
        func gap(_ p: Double, _ a: Double, _ b: Double) -> Double { max(0, max(min(a, b) - p, p - max(a, b))) }
        let near = shells.indices.filter {
            let p = shells[$0].center, dx = gap(p.x, x0, x1), dy = gap(p.y, y0, y1), dz = gap(p.z, z0, z1)
            return dx * dx + dy * dy + dz * dz < shells[$0].cutoff2 * (1 + 1e-12)
        }
        let width = (nz + 7) / 4 * 4
        withUnsafeTemporaryAllocation(of: Double.self, capacity: 3 * width) { buf in
        withUnsafeTemporaryAllocation(of: Double.self, capacity: 24) { small in
        ex.withUnsafeBufferPointer { exb in ey.withUnsafeBufferPointer { eyb in ez.withUnsafeBufferPointer { ezb in
            let line = buf.baseAddress!, rad = line + width, srad = line + 2 * width
            let px = small.baseAddress!, py = px + 8, pz = px + 16
            for i in c.x {
                let gx = o.x + Double(i) * h.x
                for j in c.y {
                    let gy = o.y + Double(j) * h.y
                    for run in c.z { (line + run.lowerBound).update(repeating: 0, count: run.count) }
                    for si in near {
                        let sh = shells[si]
                        let x = gx - sh.center.x, y = gy - sh.center.y
                        let rest = sh.cutoff2 - x * x - y * y
                        if rest <= 0 { continue }
                        let half = rest.squareRoot(), mid = sh.center.z - o.z
                        // Limited to the grid as Double: a damaged exponent reaches further than an Int counts.
                        let low = Int(max(Double(zLow), min(Double(zHigh), ((mid - half) / h.z).rounded(.up))))
                        let high = Int(min(Double(zHigh - 1), max(Double(zLow - 1), ((mid + half) / h.z).rounded(.down))))
                        if low > high { continue }
                        let L = sh.l
                        // Polynomial in z on this line.
                        px[0] = 1; py[0] = 1
                        for e in 0..<(L + 1) { pz[e] = 0; px[e + 1] = px[e] * x; py[e + 1] = py[e] * y }
                        for k in 0..<sh.ceff.count { pz[sh.mk[k]] += sh.ceff[k] * px[sh.mi[k]] * py[sh.mj[k]] }
                        let hasS = sh.sRadial != nil && sh.sCoef != 0
                        for run in c.z {
                            let k0 = max(run.lowerBound, low), m = min(run.upperBound - 1, high) - k0 + 1
                            if m <= 0 { continue }
                            rad.update(repeating: 0, count: m)
                            if hasS { srad.update(repeating: 0, count: m) }
                            for p in 0..<sh.exps.count {
                                let r = first[si] + p
                                let xy = exb[r * nx + i] * eyb[r * ny + j]
                                if xy < 1e-40 { continue }
                                let ezr = ezb.baseAddress! + r * nz + k0
                                DenseKernels.axpy(xy * sh.radial[p], ezr, rad, m)
                                if hasS { DenseKernels.axpy(xy * sh.sRadial![p], ezr, srad, m) }
                            }
                            let dst = line + k0
                            if hasS { DenseKernels.axpy(sh.sCoef, srad, dst, m) }
                            if L == 0 { DenseKernels.axpy(pz[0], rad, dst, m); continue }
                            // From the grid's first point, so that a value doesn't depend on where the run starts.
                            let from = o.z - sh.center.z
                            var t = 0
                            while t + 4 <= m {
                                let z = from + (Double(k0 + t) + SIMD4<Double>(0, 1, 2, 3)) * h.z
                                var v = SIMD4<Double>(repeating: pz[L])
                                var e = L - 1
                                while e >= 0 { v = v * z + pz[e]; e -= 1 }
                                DenseKernels.store(DenseKernels.load(dst + t) + v * DenseKernels.load(rad + t), dst + t)
                                t += 4
                            }
                            while t < m {
                                let z = from + Double(k0 + t) * h.z
                                var v = pz[L]
                                var e = L - 1
                                while e >= 0 { v = v * z + pz[e]; e -= 1 }
                                dst[t] += v * rad[t]
                                t += 1
                            }
                        }
                    }
                    let row = values + (i * ny + j) * nz
                    for run in c.z { for k in run { row[k] = Float(line[k]) } }
                }
            }
        } } } } }
    }
}
