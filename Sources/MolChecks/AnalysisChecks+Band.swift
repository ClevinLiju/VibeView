import Foundation
import MolSIMD
import MolCore
import MolIO
@testable import MolAnalysis

// Surfaces without the full grid: the parallel marching cubes and the mesh clean-up against the plain versions, and
// density surfaces from a `SurfaceBand` against those of the whole grid. Everything must agree exactly, not nearly.

/// One pass over all cells, as marching cubes is usually written.
private func serialMarchingCubes(_ grid: VolumeGrid, isovalue: Double, flip: Bool) -> IsoSurfaceMesh {
    var mesh = IsoSurfaceMesh(sign: flip ? .negative : .positive, isovalue: isovalue)
    guard grid.counts.count == 3, grid.axes.count == 3 else { return mesh }
    let nx = grid.counts[0], ny = grid.counts[1], nz = grid.counts[2]
    guard nx >= 2, ny >= 2, nz >= 2, grid.values.count >= nx * ny * nz else { return mesh }

    // Work on s = sign * (value - iso) so "inside" is always s > 0.
    let sgn: Float = flip ? -1 : 1
    let iso = Float(isovalue)
    let values = grid.values
    @inline(__always) func s(_ i: Int, _ j: Int, _ k: Int) -> Float { sgn * (values[(i * ny + j) * nz + k] - iso) }

    let a0 = grid.axes[0], a1 = grid.axes[1], a2 = grid.axes[2], org = grid.origin
    let M = simd_double3x3(columns: (a0, a1, a2))
    let det = M.determinant
    let invT = det != 0 ? M.inverse.transpose : matrix_identity_double3x3
    let reverse = det < 0

    // Gradient of s in index space (central differences, one-sided at the boundary).
    @inline(__always) func gIndex(_ i: Int, _ j: Int, _ k: Int) -> SIMD3<Double> {
        func d(_ lo: Float, _ hi: Float, _ h: Int) -> Double { Double(hi - lo) / Double(h) }
        let gx = i == 0 ? d(s(0, j, k), s(1, j, k), 1) : i == nx - 1 ? d(s(i - 1, j, k), s(i, j, k), 1) : d(s(i - 1, j, k), s(i + 1, j, k), 2)
        let gy = j == 0 ? d(s(i, 0, k), s(i, 1, k), 1) : j == ny - 1 ? d(s(i, j - 1, k), s(i, j, k), 1) : d(s(i, j - 1, k), s(i, j + 1, k), 2)
        let gz = k == 0 ? d(s(i, j, 0), s(i, j, 1), 1) : k == nz - 1 ? d(s(i, j, k - 1), s(i, j, k), 1) : d(s(i, j, k - 1), s(i, j, k + 1), 2)
        return SIMD3(gx, gy, gz)
    }

    // Edge → vertex index (welding). Edge id = 3 * pointIndex + axis.
    var edgeVertex = [Int32](repeating: -1, count: 3 * nx * ny * nz)
    var verts: [SIMD3<Float>] = [], norms: [SIMD3<Float>] = []
    var indices: [UInt32] = []

    func vertex(_ i: Int, _ j: Int, _ k: Int, axis: Int) -> UInt32 {
        let id = 3 * ((i * ny + j) * nz + k) + axis
        if edgeVertex[id] >= 0 { return UInt32(edgeVertex[id]) }
        let (di, dj, dk) = axis == 0 ? (1, 0, 0) : axis == 1 ? (0, 1, 0) : (0, 0, 1)
        let v0 = s(i, j, k), v1 = s(i + di, j + dj, k + dk)
        let denom = v0 - v1
        var t = denom != 0 ? Double(v0 / denom) : 0.5
        t = min(max(t, 0), 1)
        let fi = Double(i) + t * Double(di), fj = Double(j) + t * Double(dj), fk = Double(k) + t * Double(dk)
        let p = org + fi * a0 + fj * a1 + fk * a2
        let g = (1 - t) * gIndex(i, j, k) + t * gIndex(i + di, j + dj, k + dk)
        var n = -(invT * g)            // toward decreasing s = out of the lobe
        let len = simd_length(n)
        if len > 0 { n /= len } else { n = SIMD3(0, 0, 1) }
        let idx = Int32(verts.count)
        verts.append(SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z)))
        norms.append(SIMD3<Float>(Float(n.x), Float(n.y), Float(n.z)))
        edgeVertex[id] = idx
        return UInt32(idx)
    }

    // Edge e of the local cube → (corner offset, axis) of the global edge.
    let edgeGlobal: [(Int, Int, Int, Int)] = MarchingCubes.edges.map { (a, b) in
        let o = MarchingCubes.cornerOffsets[a]
        let axis = (a ^ b) == 1 ? 0 : (a ^ b) == 2 ? 1 : 2
        return (o.0, o.1, o.2, axis)
    }

    var corner = [Float](repeating: 0, count: 8)
    var local = [UInt32](repeating: 0, count: 12)
    for i in 0..<(nx - 1) {
        for j in 0..<(ny - 1) {
            for k in 0..<(nz - 1) {
                var cfg = 0
                for c in 0..<8 {
                    let o = MarchingCubes.cornerOffsets[c]
                    corner[c] = s(i + o.0, j + o.1, k + o.2)
                    if corner[c] > 0 { cfg |= 1 << c }
                }
                if cfg == 0 || cfg == 255 { continue }
                let em = MarchingCubes.edgeTable[cfg]
                for e in 0..<12 where em & (1 << e) != 0 {
                    let g = edgeGlobal[e]
                    local[e] = vertex(i + g.0, j + g.1, k + g.2, axis: g.3)
                }
                let tri = MarchingCubes.triangleTable[cfg]
                var t = 0
                while t < tri.count {
                    let p0 = local[tri[t]], p1 = local[tri[t + 1]], p2 = local[tri[t + 2]]
                    t += 3
                    if p0 == p1 || p1 == p2 || p0 == p2 { continue }
                    if reverse { indices += [p0, p2, p1] } else { indices += [p0, p1, p2] }
                }
            }
        }
    }
    mesh.vertices = verts
    mesh.normals = norms
    mesh.indices = indices
    return mesh
}

/// Counts the questions "cancelled?" of the worker threads.
private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
}

private func bandWavefunction(_ path: String) throws -> Wavefunction {
    let url = testDataURL(path)
    let wf = path.hasSuffix(".fchk") ? try FormattedCheckpoint.read(url: url).wavefunction : try MoldenFile.read(url: url).wavefunction
    guard let wf else { throw CheckFailure(description: "no wavefunction in \(path)") }
    return wf
}

extension Checks {
    static let analysisBand: [Check] = [
        Check("analysis.band.parallelMarchingCubes") {
            var g = SystemRandomNumberGenerator()
            // Noise (every one of the 256 cases, ambiguous faces), a few levels only (vertices on grid points), a smooth field.
            for (label, counts) in [("noise", [37, 9, 14]), ("levels", [70, 8, 11]), ("smooth", [41, 33, 38]), ("thin", [2, 5, 7]), ("flat", [3, 2, 2])] {
                let (nx, ny, nz) = (counts[0], counts[1], counts[2])
                var v = [Float](repeating: 0, count: nx * ny * nz)
                for i in 0..<nx { for j in 0..<ny { for k in 0..<nz {
                    let q = (i * ny + j) * nz + k
                    switch label {
                    case "smooth": v[q] = Float(sin(Double(i) * 0.31) * cos(Double(j) * 0.27) * sin(Double(k) * 0.23 + 0.4))
                    case "levels": v[q] = Float(Int.random(in: -2...2, using: &g)) * 0.25
                    default: v[q] = Float.random(in: -1...1, using: &g)
                    }
                } } }
                // Right-handed skewed axes, and left-handed ones (triangles turn round).
                for axes in [[Vec3(0.2, 0.01, 0), Vec3(0.03, 0.22, 0), Vec3(0, 0.02, 0.18)], [Vec3(0.2, 0, 0), Vec3(0, 0, 0.2), Vec3(0, 0.2, 0)]] {
                    let grid = VolumeGrid(origin: Vec3(-1, 0.5, 2), axes: axes, counts: counts, values: v)
                    for iso in [0.25, 0.1, -0.4, 0] {
                        let a = MarchingCubes.extract(grid: grid, isovalue: iso), b = serialMarchingCubes(grid, isovalue: iso, flip: iso < 0)
                        try expect(a == b, "\(label) at \(iso): \(a.vertices.count) / \(b.vertices.count) vertices, \(a.triangleCount) / \(b.triangleCount) triangles")
                    }
                    let lobes = MarchingCubes.orbitalLobes(grid: grid, isovalue: 0.3)
                    try expect(lobes[1] == serialMarchingCubes(grid, isovalue: -0.3, flip: true), "\(label): negative lobe")
                }
            }
        },
        Check("analysis.band.weldAndNeighbours") {
            var g = SystemRandomNumberGenerator()
            let n = 17
            // Values on a few levels put many vertices on the same grid point; the open sides leave boundary edges.
            let v = (0..<(n * n * n)).map { _ in Float(Int.random(in: -2...2, using: &g)) * 0.25 }
            let grid = VolumeGrid(origin: .zero, axes: [Vec3(0.2, 0, 0), Vec3(0, 0.2, 0), Vec3(0, 0, 0.2)], counts: [n, n, n], values: v)
            let m = MarchingCubes.extract(grid: grid, isovalue: 0.25)
            let w = MeshProcessing.weld(m)
            var seen: [SIMD3<Float>] = []
            var place: [SIMD3<Int64>: Int] = [:]
            for p in m.vertices {
                let key = SIMD3<Int64>(Int64((Double(p.x) * 1e5).rounded()), Int64((Double(p.y) * 1e5).rounded()), Int64((Double(p.z) * 1e5).rounded()))
                if place[key] == nil { place[key] = seen.count; seen.append(p) }
            }
            try expect(w.vertices == seen && seen.count < m.vertices.count, "welded to \(w.vertices.count), expected \(seen.count) of \(m.vertices.count)")
            // Neighbours, and the ends of edges that only one triangle uses.
            var uses: [SIMD2<UInt32>: Int] = [:]
            for t in stride(from: 0, to: w.indices.count, by: 3) {
                for (a, b) in [(0, 1), (1, 2), (2, 0)] {
                    let p = w.indices[t + a], q = w.indices[t + b]
                    uses[SIMD2(min(p, q), max(p, q)), default: 0] += 1
                }
            }
            var near = [Set<UInt32>](repeating: [], count: w.vertices.count), open = [Bool](repeating: false, count: w.vertices.count)
            for (e, c) in uses {
                near[Int(e.x)].insert(e.y); near[Int(e.y)].insert(e.x)
                if c == 1 { open[Int(e.x)] = true; open[Int(e.y)] = true }
            }
            let (row, nbrs, fixed) = MeshProcessing.adjacency(w)
            try expect(row.count == w.vertices.count + 1 && row.last == nbrs.count && open.contains(true))
            for i in near.indices { try expect(Array(nbrs[row[i]..<row[i + 1]]) == near[i].sorted(), "neighbours of vertex \(i)") }
            try expect(fixed == open, "open edges")
        },
        Check("analysis.band.sameMeshAsFullGrid") {
            // s to f shells, closed and open shell, an effective core potential basis, density matrices from the file.
            let files = ["analysis/water_tzvp.molden", "analysis/water_dimer_b3lyp_svp.molden", "analysis/oh_uhf_svp.molden",
                         "analysis/h2co_xtb.molden", "io/orca/h2co_tddft.molden.input", "io/wfn/w1.fchk", "io/wfn/w4.fchk"]
            for file in files {
                let wf = try bandWavefunction(file)
                for (quality, spin) in [(OrbitalGridQuality.draft, false), (.normal, false), (.high, false), (.normal, true)] {
                    if spin, !WavefunctionSurfaces.hasSpin(wf) { continue }
                    let spec = GridSpec.adaptive(wf, quality: quality)
                    guard let full = WavefunctionSurfaces.fileDensityGrid(wf, spin: spin, grid: spec) else { throw CheckFailure(description: "no grid") }
                    let band = SurfaceBand(wf, spin: spin, grid: spec)
                    var first = 0.0
                    // One band, moved up and down as the slider would; the last ones leave specks at the nuclei.
                    for iso in spin ? [0.004, 0.02, 0.0005, 0.1, 0.5] : [0.02, 0.002, 0.0004, 0.1, 0.3, 1, 5, 40] {
                        guard let part = band.values(around: iso) else { throw CheckFailure(description: "cancelled") }
                        if first == 0 { first = band.computedShare }
                        let a = spin ? MarchingCubes.orbitalLobes(grid: part, isovalue: iso) : [MarchingCubes.extract(grid: part, isovalue: iso)]
                        let b = spin ? MarchingCubes.orbitalLobes(grid: full, isovalue: iso) : [MarchingCubes.extract(grid: full, isovalue: iso)]
                        try expect(a == b, "\(file) \(quality.rawValue)\(spin ? " spin" : "") at \(iso): \(a.map(\.triangleCount)) triangles, full grid \(b.map(\.triangleCount))")
                    }
                    print(String(format: "    %@ %@%@: %.0f%% of the grid for the first surface, %.0f%% for all", (file as NSString).lastPathComponent,
                                 quality.rawValue, spin ? " spin" : "", first * 100, band.computedShare * 100))
                }
            }
        },
        Check("analysis.band.orbitals") {
            // Every orbital, up to the highest virtual ones with their many nodes, at the isovalues of the slider.
            var share = 0.0, count = 0.0
            for file in ["analysis/water_tzvp.molden", "analysis/oh_uhf_svp.molden", "analysis/h2co_xtb.molden", "io/orca/h2co_tddft.molden.input", "io/wfn/w4.fchk"] {
                let wf = try bandWavefunction(file)
                let ev = OrbitalEvaluator(wavefunction: wf)
                for quality in [OrbitalGridQuality.draft, .normal, .high] {
                    let spec = GridSpec.adaptive(wf, quality: quality)
                    for (spin, set) in [("alpha", wf.alpha), ("beta", wf.beta)] {
                        guard let set else { continue }
                        for k in 0..<set.orbitalCount where quality != .high || k % 4 == 0 {
                            let c = Array(set.orbital(k))
                            guard let full = ev.evaluateOrbitalFast(c, on: spec) else { throw CheckFailure(description: "no grid") }
                            let band = SurfaceBand(orbital: c, ev, on: spec)
                            for (n, iso) in [0.03, 0.05, 0.01, 0.1, 0.002].enumerated() {
                                guard let part = band.values(around: iso) else { throw CheckFailure(description: "cancelled") }
                                if n == 0 { share += band.computedShare; count += 1 }
                                let a = MarchingCubes.orbitalLobes(grid: part, isovalue: iso), b = MarchingCubes.orbitalLobes(grid: full, isovalue: iso)
                                try expect(a == b, "\(file) \(quality.rawValue) \(spin) orbital \(k + 1) at \(iso): \(a.map(\.triangleCount)) triangles, full grid \(b.map(\.triangleCount))")
                            }
                        }
                    }
                }
            }
            print(String(format: "    %.0f orbital grids, %.0f%% of the points for the first surface on average", count, 100 * share / count))
        },
        Check("analysis.band.service") {
            // The surface service draws the same lobes from a band as from the full grid of the evaluator, and keeps both apart.
            let wf = try bandWavefunction("io/orca/h2co_tddft.molden.input")
            let svc = OrbitalSurfaceService(wavefunction: wf)
            let homo = wf.homoIndex!
            let full = OrbitalEvaluator(wavefunction: wf).evaluateOrbitalFast(Array(wf.alpha.orbital(homo)), on: GridSpec.adaptive(wf, quality: .normal))!
            for iso in [0.03, 0.06] {
                let r = try computeRunAsync { try? await svc.surfaces(OrbitalSurfaceRequest(orbital: homo, isovalue: iso, quality: .normal)) }
                try expect(r?.meshes == MarchingCubes.orbitalLobes(grid: full, isovalue: iso), "at \(iso)")
            }
            // Asked for a share of the density, it needs the whole grid, and that one is complete.
            let e = try computeRunAsync { try? await svc.surfaces(OrbitalSurfaceRequest(orbital: homo, quality: .normal, enclosedFraction: 0.8)) }
            try expect(e?.isovalue == full.isovalueEnclosing(fraction: 0.8), "80 % of the density: \(e?.isovalue ?? 0)")
            let g = try computeRunAsync { try? await svc.grid(orbital: homo, spin: .alpha, quality: .normal) }
            try expect(g == full, "the grid of the service is the full one")
        },
        Check("analysis.band.cancel") {
            let wf = try bandWavefunction("analysis/water_tzvp.molden")
            let spec = GridSpec.adaptive(wf, quality: .normal)
            let band = SurfaceBand(wf, spin: false, grid: spec)
            let p = GridProgress()
            p.cancel()
            try expect(band.values(around: 0.02, progress: p) == nil, "cancelled before it starts")
            // Cancelled in the middle, then asked again: the same surface as if nothing had happened.
            let asked = CallCounter()
            try expect(band.values(around: 0.02, isCancelled: { asked.next() > 60 }) == nil, "cancelled half way")
            guard let part = band.values(around: 0.02), let full = WavefunctionSurfaces.fileDensityGrid(wf, spin: false, grid: spec) else {
                throw CheckFailure(description: "no grid after a cancelled one") }
            try expect(MarchingCubes.extract(grid: part, isovalue: 0.02) == MarchingCubes.extract(grid: full, isovalue: 0.02))
        },
    ]
}
