import Foundation
import MolSIMD
import MolCore

/// Which molecular surface to build.
/// - `vdw`: the outside of the union of van der Waals spheres.
/// - `sas`: solvent accessible: where the centre of a solvent probe can go (spheres grown by the probe radius).
/// - `ses`: solvent excluded (Connolly / "molecular" surface): the surface the probe's own sphere touches as it
///   rolls over the molecule, smoothing over the crevices the probe can't enter.
public enum MolecularSurfaceKind: String, CaseIterable, Sendable, Codable {
    case vdw, sas, ses
    public var title: String {
        switch self {
        case .vdw: "Van der Waals"
        case .sas: "Solvent accessible"
        case .ses: "Solvent excluded"
        }
    }
}

public struct MolecularSurfaceResult: Sendable {
    /// Closed triangle mesh (Å), outward normals.
    public var mesh: IsoSurfaceMesh
    /// Per vertex: the atom whose sphere the vertex lies on (for colouring by atom properties).
    public var nearestAtom: [Int32]
    /// Surface area (Å²) and enclosed volume (Å³).
    public var area: Double
    public var volume: Double
    /// Grid spacing used (Å).
    public var spacing: Double
}

/// Grid-based molecular surfaces.
///
/// A signed distance field to the (probe-grown) spheres, f(x) = minᵢ(|x − cᵢ| − Rᵢ), is sampled on a regular grid.
/// The vdW and SA surfaces are its zero level. For the SE surface, every grid point inside the SA surface gets its
/// distance to the nearest point outside it (an exact Euclidean distance transform with nearest-seed tracking,
/// Felzenszwalb–Huttenlocher, corrected to sub-voxel accuracy by the seed's own distance to the SA surface); the SE
/// surface is where that distance equals the probe radius. Surfaces come out of marching cubes, so they are closed.
public enum MolecularSurface {
    /// Default probe radius (water), Å.
    public static let waterProbe = 1.4

    /// A grid spacing that keeps the grid under `maxPoints`: fine for small molecules, coarser for proteins.
    public static func automaticSpacing(atomCount: Int, extent: Vec3, maxPoints: Int) -> Double {
        let base: Double = atomCount <= 200 ? 0.2 : atomCount <= 2000 ? 0.33 : atomCount <= 20000 ? 0.5 : 0.7
        let vol = max(1, extent.x * extent.y * extent.z)
        return max(base, cbrt(vol / Double(maxPoints)))
    }

    public static func compute(positions: [Vec3], radii: [Double], kind: MolecularSurfaceKind, probe: Double = waterProbe,
                               spacing: Double? = nil, maxPoints: Int = 8_000_000,
                               isCancelled: (@Sendable () -> Bool)? = nil, progress: GridProgress? = nil) -> MolecularSurfaceResult? {
        let isCancelled = isCancelled ?? progress.map { p in { @Sendable in p.isCancelled } }
        let n = positions.count
        guard n > 0, radii.count == n else { return nil }
        let p = kind == .vdw ? 0 : max(0, probe)
        let grow = kind == .vdw ? 0 : p             // SAS and SES both start from probe-grown spheres
        let R = radii.map { $0 + grow }
        let rMax = R.max() ?? 2
        var lo = positions[0], hi = positions[0]
        for q in positions { lo = simd_min(lo, q); hi = simd_max(hi, q) }
        let rough = (hi - lo) + Vec3(repeating: 2 * rMax + 2)
        let h = spacing ?? automaticSpacing(atomCount: n, extent: rough, maxPoints: maxPoints)
        let pad = rMax + 3 * h
        lo -= Vec3(repeating: pad); hi += Vec3(repeating: pad)
        // Counted in Double: atoms extremely far apart would need more points than an Int holds.
        let sides = (0..<3).map { ((hi[$0] - lo[$0]) / h).rounded(.up) + 1 }
        guard sides[0] * sides[1] * sides[2] <= Double(maxPoints * 2) else { return nil }
        let nx = Int(sides[0]), ny = Int(sides[1]), nz = Int(sides[2])
        let total = nx * ny * nz

        // 1. Signed distance to the grown spheres, clipped to `cap` outside (only the band near the surface matters).
        let cap = Float(3 * h + 0.5)
        var f = [Float](repeating: cap, count: total)
        // Atoms bucketed by x slab, so slabs can be filled in parallel without locks.
        let reach = Int(((rMax + Double(cap)) / h).rounded(.up))
        var bySlab = [[Int32]](repeating: [], count: nx)
        for (a, c) in positions.enumerated() {
            let i = Int(((c.x - lo.x) / h).rounded())
            bySlab[max(0, min(nx - 1, i))].append(Int32(a))
        }
        progress?.stage(from: 0, to: kind == .ses ? 0.45 : 0.8, units: nx)
        f.withUnsafeMutableBufferPointer { fb in
            let base = fb.baseAddress!
            nonisolated(unsafe) let fp = base
            DispatchQueue.concurrentPerform(iterations: nx) { [lo, bySlab] i in
                if isCancelled?() == true { return }
                defer { progress?.step() }
                let x = lo.x + Double(i) * h
                for s in max(0, i - reach)...min(nx - 1, i + reach) {
                    for a32 in bySlab[s] {
                        let a = Int(a32), c = positions[a], ra = R[a]
                        let lim = ra + Double(cap)
                        let dx = x - c.x
                        guard abs(dx) <= lim else { continue }
                        let ry = (lim * lim - dx * dx).squareRoot()
                        let j0 = max(0, Int(((c.y - ry - lo.y) / h).rounded(.down))), j1 = min(ny - 1, Int(((c.y + ry - lo.y) / h).rounded(.up)))
                        guard j0 <= j1 else { continue }
                        for j in j0...j1 {
                            let dy = lo.y + Double(j) * h - c.y
                            let rz2 = lim * lim - dx * dx - dy * dy
                            guard rz2 >= 0 else { continue }
                            let rz = rz2.squareRoot()
                            let k0 = max(0, Int(((c.z - rz - lo.z) / h).rounded(.down))), k1 = min(nz - 1, Int(((c.z + rz - lo.z) / h).rounded(.up)))
                            guard k0 <= k1 else { continue }
                            let row = (i * ny + j) * nz
                            let dxy = dx * dx + dy * dy
                            for k in k0...k1 {
                                let dz = lo.z + Double(k) * h - c.z
                                let d = Float((dxy + dz * dz).squareRoot() - ra)
                                if d < fp[row + k] { fp[row + k] = d }
                            }
                        }
                    }
                }
            }
        }
        if isCancelled?() == true { return nil }

        // 2. The field marching cubes contours (positive inside, zero on the surface).
        var field = [Float](repeating: 0, count: total)
        switch kind {
        case .vdw, .sas:
            for q in 0..<total { field[q] = -f[q] }
        case .ses:
            progress?.stage(from: 0.45, to: 0.8, units: 3)
            guard let (d2, seed) = distanceTransform(outside: f, nx: nx, ny: ny, nz: nz, isCancelled: isCancelled, progress: progress) else { return nil }
            let pf = Float(p), hf = Float(h)
            for q in 0..<total {
                if f[q] >= 0 { field[q] = -pf - f[q]; continue }
                let s = Int(seed[q])
                let dist = s >= 0 ? d2[q].squareRoot() * hf - f[s] : Float(1e6)
                field[q] = dist - pf
            }
        }
        if isCancelled?() == true { return nil }
        let grid = VolumeGrid(origin: lo, axes: [Vec3(h, 0, 0), Vec3(0, h, 0), Vec3(0, 0, h)], counts: [nx, ny, nz], values: field)
        progress?.stage(from: 0.8, to: 1, units: 2)
        var mesh = MarchingCubes.extract(grid: grid, isovalue: 0)
        progress?.step()
        mesh.sign = .positive
        let near = nearestAtoms(mesh.vertices, positions: positions, radii: radii, probe: kind == .vdw ? 0 : p, sas: kind == .sas)
        progress?.step()
        return MolecularSurfaceResult(mesh: mesh, nearestAtom: near, area: MarchingCubes.surfaceArea(mesh),
                                      volume: abs(MarchingCubes.enclosedVolume(mesh)), spacing: h)
    }

    /// Squared distance (grid units) from every point to the nearest point with `f >= 0`, and that point's index.
    /// Separable exact EDT (lower envelope of parabolas per axis) carrying the nearest seed along.
    static func distanceTransform(outside f: [Float], nx: Int, ny: Int, nz: Int,
                                  isCancelled: (@Sendable () -> Bool)?, progress: GridProgress? = nil) -> ([Float], [Int32])? {
        let total = nx * ny * nz
        let inf: Float = 1e20
        var g = [Float](repeating: inf, count: total)
        var seed = [Int32](repeating: -1, count: total)
        for q in 0..<total where f[q] >= 0 { g[q] = 0; seed[q] = Int32(q) }
        // One pass along an axis: `count` lines of length `len`, element t of line L at index start(L) + t * stride.
        func pass(lines: Int, len: Int, stride: Int, start: @escaping @Sendable (Int) -> Int) {
            g.withUnsafeMutableBufferPointer { gb in seed.withUnsafeMutableBufferPointer { sb in
                nonisolated(unsafe) let gp = gb.baseAddress!, sp = sb.baseAddress!
                let chunks = max(1, min(lines, ProcessInfo.processInfo.activeProcessorCount * 4))
                DispatchQueue.concurrentPerform(iterations: chunks) { ch in
                    var fv = [Float](repeating: 0, count: len), sv = [Int32](repeating: 0, count: len)
                    var v = [Int](repeating: 0, count: len), z = [Float](repeating: 0, count: len + 1)
                    var L = ch
                    while L < lines {
                        let s0 = start(L)
                        for t in 0..<len { fv[t] = gp[s0 + t * stride]; sv[t] = sp[s0 + t * stride] }
                        // Felzenszwalb–Huttenlocher 1D lower envelope over the finite samples.
                        var k = -1
                        for q in 0..<len where fv[q] < inf {
                            if k < 0 { k = 0; v[0] = q; z[0] = -inf; z[1] = inf; continue }
                            func cut(_ r: Int) -> Float { ((fv[q] + Float(q * q)) - (fv[r] + Float(r * r))) / Float(2 * (q - r)) }
                            var sgm = cut(v[k])
                            while sgm <= z[k] { k -= 1; sgm = cut(v[k]) }   // z[0] = -inf stops the loop
                            k += 1; v[k] = q; z[k] = sgm; z[k + 1] = inf
                        }
                        if k >= 0 {
                            var j = 0
                            for q in 0..<len {
                                while z[j + 1] < Float(q) { j += 1 }
                                let r = v[j], d = Float(q - r)
                                gp[s0 + q * stride] = d * d + fv[r]
                                sp[s0 + q * stride] = sv[r]
                            }
                        }
                        L += chunks
                    }
                }
            } }
        }
        pass(lines: nx * ny, len: nz, stride: 1) { L in L * nz }
        progress?.step()
        if isCancelled?() == true { return nil }
        pass(lines: nx * nz, len: ny, stride: nz) { L in (L / nz) * ny * nz + (L % nz) }
        progress?.step()
        if isCancelled?() == true { return nil }
        pass(lines: ny * nz, len: nx, stride: ny * nz) { L in L }
        progress?.step()
        return (g, seed)
    }

    /// For each vertex, the atom whose (vdW, or probe-grown for `sas`) sphere surface is closest. For the SE surface
    /// a re-entrant vertex sits a probe radius from the probe centre, so the atom nearest in vdW terms is used.
    public static func nearestAtoms(_ verts: [SIMD3<Float>], positions: [Vec3], radii: [Double], probe: Double, sas: Bool) -> [Int32] {
        guard !positions.isEmpty else { return [] }
        let rMax = (radii.max() ?? 2) + probe
        let cell = max(2.0, rMax + 0.5)
        let grid = NeighborGrid(positions: positions, cellSize: cell)
        var out = [Int32](repeating: 0, count: verts.count)
        out.withUnsafeMutableBufferPointer { ob in
            nonisolated(unsafe) let op = ob.baseAddress!
            let chunks = max(1, min(verts.count / 2048 + 1, 64))
            DispatchQueue.concurrentPerform(iterations: chunks) { ch in
                var v = ch
                while v < verts.count {
                    let x = Vec3(verts[v])
                    var best = -1, bestD = Double.infinity
                    var radius = cell
                    while best < 0 && radius < 64 {
                        for a in grid.neighbors(of: x, within: radius) {
                            let d = simd_length(x - positions[a]) - radii[a] - (sas ? probe : 0)
                            if d < bestD { bestD = d; best = a }
                        }
                        radius *= 2
                    }
                    op[v] = Int32(max(0, best))
                    v += chunks
                }
            }
        }
        return out
    }

    // MARK: colouring helpers

    /// Kyte–Doolittle hydropathy by residue name (nil for non-amino-acids).
    public static func hydropathy(_ resName: String) -> Double? {
        let kd: [String: Double] = [
            "ILE": 4.5, "VAL": 4.2, "LEU": 3.8, "PHE": 2.8, "CYS": 2.5, "MET": 1.9, "ALA": 1.8, "GLY": -0.4,
            "THR": -0.7, "SER": -0.8, "TRP": -0.9, "TYR": -1.3, "PRO": -1.6, "HIS": -3.2, "HID": -3.2, "HIE": -3.2,
            "HIP": -3.2, "GLU": -3.5, "GLN": -3.5, "ASP": -3.5, "ASN": -3.5, "LYS": -3.9, "ARG": -4.5, "CYX": 2.5,
        ]
        return kd[resName.uppercased()]
    }

    /// Coulomb potential of point charges at each vertex (e/Å, i.e. relative units; ε = 1, no cutoff below
    /// 20 000 atoms, else 15 Å). Positive near positive charges.
    public static func coulombPotential(at verts: [SIMD3<Float>], positions: [Vec3], charges: [Double]) -> [Float] {
        let idx = charges.indices.filter { charges[$0] != 0 }
        guard !idx.isEmpty else { return [Float](repeating: 0, count: verts.count) }
        let useCutoff = positions.count > 20000
        let grid = useCutoff ? NeighborGrid(positions: positions, cellSize: 15) : nil
        var out = [Float](repeating: 0, count: verts.count)
        out.withUnsafeMutableBufferPointer { ob in
            nonisolated(unsafe) let op = ob.baseAddress!
            let chunks = max(1, min(verts.count / 1024 + 1, 128))
            DispatchQueue.concurrentPerform(iterations: chunks) { ch in
                var v = ch
                while v < verts.count {
                    let x = Vec3(verts[v])
                    var phi = 0.0
                    if let grid {
                        for a in grid.neighbors(of: x, within: 15) where charges[a] != 0 { phi += charges[a] / max(0.5, simd_length(x - positions[a])) }
                    } else {
                        for a in idx { phi += charges[a] / max(0.5, simd_length(x - positions[a])) }
                    }
                    op[v] = Float(phi)
                    v += chunks
                }
            }
        }
        return out
    }
}
