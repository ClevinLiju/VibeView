import Foundation
import MolCore
import MolIO
import MolSIMD

/// A density or an orbital on a grid of which only the points around the surfaces asked for are computed: marching cubes reads the
/// grid nowhere else, and a surface passes through roughly a tenth of the blocks of points in its box.
///
/// Samples a few steps apart give a first idea of the field. Blocks that the surface passes through are computed point by
/// point, with the arithmetic of the full grid; every surface found is followed into the blocks next to it
/// until all cells it crosses, and the points their normals use, are computed. A piece of surface that lies entirely
/// between samples belongs to a nucleus or to a shallow extremum of the field, and both are looked at separately. The
/// mesh is therefore the one of the full grid (`analysis.band.*` compares them vertex for vertex).
///
/// The other points hold the value of the nearest sample: good for telling inside from outside, not for numbers.
/// Integrals, charges and cube files use the full grid.
public final class SurfaceBand: @unchecked Sendable {
    public let grid: GridSpec
    private let evaluator: OrbitalEvaluator
    private let kernel: FieldKernel
    private let blocks: GridBlocks
    /// The orbital in tables along the axes, when the field is one: many times faster than `kernel`.
    private let lines: AlignedOrbital?
    private let signed: Bool
    /// Points between samples along each axis (1: the whole grid is computed at once).
    private let step: Int
    /// By how much the density can change between a point and the nearest sample, away from the nuclei.
    private let margin: Float
    /// Guards everything below; held during a computation, so a second request waits for the first or its cancellation.
    private let lock = NSLock()
    private var values: [Float] = []
    private var done: [Bool]
    private var samples: [Float] = []
    /// Isovalues that need nothing more, as long as no other blocks are computed.
    private var settled: Set<Double> = []
    /// The field at each nucleus inside the box, and the grid point next to it.
    private var nuclei: [(value: Float, point: [Int])] = []

    /// `signed`: a spin density or an orbital, drawn at ±isovalue.
    public init(_ evaluator: OrbitalEvaluator, _ field: OrbitalEvaluator.Field, on grid: GridSpec, signed: Bool) {
        if case .orbital(let c) = field { lines = AlignedOrbital(evaluator.orbitalShells(c), on: grid) } else { lines = nil }
        self.evaluator = evaluator
        self.grid = grid
        self.signed = signed
        kernel = FieldKernel(field, functions: evaluator.functionCount)
        blocks = GridBlocks(grid, edges: OrbitalEvaluator.blockEdges)
        done = [Bool](repeating: false, count: blocks.count)
        // Samples at most 0.7 Å apart (0.35 Å for a spin density, which varies faster); steps that divide the blocks.
        let h = grid.axes.map { simd_length($0) }.max() ?? 1, reach = signed && lines == nil ? 0.35 : 0.7
        step = 4 * h <= reach ? 4 : 2 * h <= reach ? 2 : 1
        // Half the diagonal between samples, at a decay of e^{−3r} (Bohr): valence densities fall off more slowly.
        margin = Float(exp(3 * 0.5 * Double(step) * h * 3.0.squareRoot() * PhysConst.angstromToBohr))
    }

    /// Density (or spin density, α − β) of a wavefunction: from the file's density matrix if it has one, else from the
    /// occupied orbitals, as `WavefunctionSurfaces.fileDensityGrid`.
    public convenience init(_ wf: Wavefunction, spin: Bool, grid: GridSpec) {
        self.init(OrbitalEvaluator(wavefunction: wf), WavefunctionSurfaces.fileDensityField(wf, spin: spin), on: grid, signed: spin)
    }

    /// An orbital from its coefficients.
    public convenience init(orbital: [Double], _ evaluator: OrbitalEvaluator, on grid: GridSpec) {
        self.init(evaluator, .orbital(orbital), on: grid, signed: true)
    }

    /// Memory held, for caches.
    public var bytes: Int { grid.pointCount * MemoryLayout<Float>.stride + done.count + samples.count * 4 }

    /// Share of the grid computed so far.
    public var computedShare: Double {
        lock.lock(); defer { lock.unlock() }
        return Double(done.reduce(0) { $0 + ($1 ? 1 : 0) }) / Double(max(1, done.count))
    }

    /// The grid with everything the surface at `isovalue` needs (at ±`isovalue` for a spin density). Nil when cancelled.
    public func values(around isovalue: Double, isCancelled: (@Sendable () -> Bool)? = nil, progress: GridProgress? = nil) -> VolumeGrid? {
        lock.lock(); defer { lock.unlock() }
        guard kernel.count > 0, grid.pointCount > 0 else { return grid.volumeGrid(values: [Float](repeating: 0, count: grid.pointCount)) }
        let stop: @Sendable () -> Bool = { isCancelled?() == true || progress?.isCancelled == true }
        if stop() { return nil }
        let fresh = values.isEmpty
        if fresh {
            values = [Float](repeating: 0, count: grid.pointCount)
            if step == 1 {
                guard compute(Array(0..<blocks.count), stop, progress) else { values = []; return nil }
            } else {
                progress?.stage(from: 0, to: 0.12, units: 1)
                guard takeSamples(stop, progress) else { values = []; samples = []; return nil }
            }
        }
        if step > 1, !settled.contains(isovalue) {
            let isos = signed ? [abs(Float(isovalue)), -abs(Float(isovalue))] : [Float(isovalue)]
            var need = isos.flatMap { hidden($0) }
            var from = fresh ? 0.12 : 0
            while true {
                need = Set(need + crossed(isos)).filter { !done[$0] }.sorted()
                if need.isEmpty { break }
                // The first round is nearly all of the work.
                let to = from + 0.9 * (1 - from)
                progress?.stage(from: from, to: to, units: 1)
                guard compute(need, stop, progress) else { return nil }
                from = to
                need = []
            }
            settled.insert(isovalue)
            if from > 0 { progress?.stage(from: 1, to: 1, units: 1) }
        }
        return grid.volumeGrid(values: values)
    }

    private func compute(_ list: [Int], _ stop: @escaping @Sendable () -> Bool, _ progress: GridProgress?) -> Bool {
        let ok = if let lines { lines.fill(columns(list), into: &values, isCancelled: stop, progress: progress) }
            else { evaluator.evaluate(kernel, on: grid, blocks, only: list, into: &values, isCancelled: stop, progress: progress) }
        guard ok else { return false }
        for b in list { done[b] = true }
        settled = []
        return true
    }

    /// The blocks of `list` (ascending) by column, with neighbours along z in one run.
    private func columns(_ list: [Int]) -> [AlignedOrbital.Column] {
        var out: [AlignedOrbital.Column] = [], last = -1
        for t in list {
            let (x, y, z) = blocks.ranges(t), column = t / blocks.blocks[2]
            if column != last { out.append(.init(x: x, y: y, z: [z])); last = column; continue }
            let c = out.count - 1, r = out[c].z.count - 1
            if out[c].z[r].upperBound == z.lowerBound { out[c].z[r] = out[c].z[r].lowerBound..<z.upperBound } else { out[c].z.append(z) }
        }
        return out
    }

    // MARK: Samples

    private var sampleCounts: [Int] { grid.counts.map { ($0 + step - 1) / step } }
    /// Grid index of sample `c` along an axis: the middle of its `step` points.
    private func sampleIndex(_ c: Int, _ axis: Int) -> Int { min(c * step + step / 2, grid.counts[axis] - 1) }

    private func takeSamples(_ stop: @escaping @Sendable () -> Bool, _ progress: GridProgress?) -> Bool {
        let c = sampleCounts, counts = grid.counts, step = step
        var points: [Vec3] = []
        points.reserveCapacity(c[0] * c[1] * c[2])
        // In bricks of 4 × 4 × 4 samples, so that each batch of points is compact.
        var place: [Int] = []
        place.reserveCapacity(points.capacity)
        for bi in stride(from: 0, to: c[0], by: 4) { for bj in stride(from: 0, to: c[1], by: 4) { for bk in stride(from: 0, to: c[2], by: 4) {
            for i in bi..<min(c[0], bi + 4) { for j in bj..<min(c[1], bj + 4) { for k in bk..<min(c[2], bk + 4) {
                points.append(grid.point(sampleIndex(i, 0), sampleIndex(j, 1), sampleIndex(k, 2)) * PhysConst.angstromToBohr)
                place.append((i * c[1] + j) * c[2] + k)
            } } }
        } } }
        let atoms = Array(Set(evaluator.shells.map(\.center)))
        guard let v = evaluator.evaluate(kernel, atBohr: points + atoms, chunk: 64, isCancelled: stop, progress: progress) else { return false }
        samples = [Float](repeating: 0, count: place.count)
        for (n, p) in place.enumerated() { samples[p] = v[n] }
        let inverse = simd_double3x3(columns: (grid.axes[0], grid.axes[1], grid.axes[2])).inverse
        nuclei = atoms.indices.compactMap { a in
            let f = inverse * (atoms[a] * PhysConst.bohrToAngstrom - grid.origin)
            guard (0..<3).allSatisfy({ f[$0] > -0.5 && f[$0] < Double(counts[$0]) - 0.5 }) else { return nil }
            return (v[points.count + a], (0..<3).map { Int(f[$0].rounded()) })
        }
        // Every point starts with the value of its sample.
        let nz = counts[2], ny = counts[1]
        samples.withUnsafeBufferPointer { s in values.withUnsafeMutableBufferPointer { out in
            for i in 0..<counts[0] { for j in 0..<ny {
                let from = s.baseAddress! + (i / step * c[1] + j / step) * c[2], row = out.baseAddress! + (i * ny + j) * nz
                for k in 0..<nz { row[k] = from[k / step] }
            } }
        } }
        return true
    }

    /// Blocks where a piece of the surface may lie between samples: around a nucleus whose density is on the other side of
    /// the isovalue than its sample (around every nucleus when the field has a sign: the inner lobes of its p and d
    /// functions are small, and zero at the nucleus itself), and around samples that are an extremum close to the isovalue.
    private func hidden(_ iso: Float) -> [Int] {
        let c = sampleCounts, sign: Float = iso < 0 ? -1 : 1, level = abs(iso)
        var out: [Int] = []
        func around(_ p: [Int]) {
            let r = (0..<3).map { a in
                (max(0, p[a] - step) / blocks.edges[a])...(min(grid.counts[a] - 1, p[a] + step) / blocks.edges[a])
            }
            for i in r[0] { for j in r[1] { for k in r[2] { out.append((i * blocks.blocks[1] + j) * blocks.blocks[2] + k) } } }
        }
        for n in nuclei {
            let s = samples[((n.point[0] / step) * c[1] + n.point[1] / step) * c[2] + n.point[2] / step]
            if signed || (sign * n.value > level) != (sign * s > level) { around(n.point) }
        }
        for i in 0..<c[0] { for j in 0..<c[1] { for k in 0..<c[2] {
            let v = sign * samples[(i * c[1] + j) * c[2] + k]
            guard v > level / margin, v < level * margin else { continue }
            let outside = v <= level
            var extremum = true
            search: for a in max(0, i - 1)...min(c[0] - 1, i + 1) { for b in max(0, j - 1)...min(c[1] - 1, j + 1) {
                for d in max(0, k - 1)...min(c[2] - 1, k + 1) {
                    let w = sign * samples[(a * c[1] + b) * c[2] + d]
                    if outside ? w > v : w < v { extremum = false; break search }
                }
            } }
            if extremum { around([sampleIndex(i, 0), sampleIndex(j, 1), sampleIndex(k, 2)]) }
        } } }
        return out
    }

    // MARK: Following the surface

    /// Blocks needed by the cells that the surfaces cross in the values known so far: their corners, and the points
    /// around those that the normals use.
    private func crossed(_ isos: [Float]) -> [Int] {
        let nb = blocks.blocks, counts = grid.counts, edges = blocks.edges
        let ny = counts[1], nz = counts[2]
        var masks = [UInt32](repeating: 0, count: blocks.count)
        values.withUnsafeBufferPointer { vb in masks.withUnsafeMutableBufferPointer { mb in
            nonisolated(unsafe) let v = vb.baseAddress!      // only read
            nonisolated(unsafe) let out = mb.baseAddress!    // each block writes its own element
            let blocks = blocks
            parallelLoop(nb[0] * nb[1], cost: 2 * vb.count) { column in
                for t in (column * nb[2])..<((column + 1) * nb[2]) {
                    let (ri, rj, rk) = blocks.ranges(t)
                    // Cells whose low corner lies in the block.
                    let ie = min(ri.upperBound, counts[0] - 1), je = min(rj.upperBound, ny - 1), ke = min(rk.upperBound, nz - 1)
                    if ri.lowerBound >= ie || rj.lowerBound >= je || rk.lowerBound >= ke { continue }
                    var lo = Float.infinity, hi = -Float.infinity
                    for i in ri.lowerBound...ie { for j in rj.lowerBound...je {
                        let row = v + (i * ny + j) * nz
                        for k in rk.lowerBound...ke { let x = row[k]; lo = x < lo ? x : lo; hi = x > hi ? x : hi }
                    } }
                    var mask: UInt32 = 0
                    for iso in isos where hi >= iso && lo <= iso {
                        for i in ri.lowerBound..<ie { for j in rj.lowerBound..<je {
                            let a = v + (i * ny + j) * nz, b = a + nz, c = a + ny * nz, d = c + nz
                            for k in rk.lowerBound..<ke {
                                // Inside: beyond the isovalue, seen from zero (as in MarchingCubes).
                                @inline(__always) func inside(_ x: Float) -> Int { (iso < 0 ? x < iso : x > iso) ? 1 : 0 }
                                let n = inside(a[k]) + inside(a[k + 1]) + inside(b[k]) + inside(b[k + 1])
                                    + inside(c[k]) + inside(c[k + 1]) + inside(d[k]) + inside(d[k + 1])
                                if n == 0 || n == 8 { continue }
                                // Bits 0, 1, 2 per axis: the block before, this one, the block after.
                                let x = Self.side(i - ri.lowerBound, edges[0]), y = Self.side(j - rj.lowerBound, edges[1]), z = Self.side(k - rk.lowerBound, edges[2])
                                for p in 0..<3 where x & (1 << p) != 0 { for q in 0..<3 where y & (1 << q) != 0 {
                                    mask |= z << UInt32(3 * (3 * p + q))
                                } }
                            }
                        } }
                    }
                    out[t] = mask
                }
            }
        } }
        var need = [Bool](repeating: false, count: blocks.count)
        for t in masks.indices where masks[t] != 0 {
            let bk = t % nb[2], ij = t / nb[2], bi = ij / nb[1], bj = ij % nb[1]
            for p in 0..<27 where masks[t] & (1 << UInt32(p)) != 0 {
                let i = bi + p / 9 - 1, j = bj + p / 3 % 3 - 1, k = bk + p % 3 - 1
                if i >= 0, i < nb[0], j >= 0, j < nb[1], k >= 0, k < nb[2] { need[(i * nb[1] + j) * nb[2] + k] = true }
            }
        }
        return need.indices.filter { need[$0] }
    }

    /// Which blocks along an axis hold the points −1…2 of a cell at `offset` in a block of `edge` points.
    @inline(__always) private static func side(_ offset: Int, _ edge: Int) -> UInt32 {
        (offset == 0 ? 1 : 0) | 2 | (offset + 2 >= edge ? 4 : 0)
    }
}
