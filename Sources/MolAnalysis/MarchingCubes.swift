import Foundation
import MolSIMD
import MolCore

// Marching cubes (Lorensen & Cline 1987) over a `VolumeGrid` with arbitrary (non-orthogonal) step vectors.
//
// The 256-case triangulation table is generated once at load time from a face-consistent rule instead of
// being typed in by hand: for every cube face the contour segments are determined from the face's four
// corner signs only (ambiguous faces separate the "inside" corners), so two cells sharing a face always
// agree and the resulting mesh is watertight. Segments are oriented so that, seen from outside the cube,
// the inside region lies to the right; chaining them gives closed loops that are fan-triangulated with a
// counter-clockwise winding as seen from the low-value (outside) side.
//
// The layers of cells are shared out over the cores; the result is that of one pass over the grid, vertex for vertex.
// Vertices are welded through a per-grid-edge index, positions are linearly interpolated along cell edges
// and normals come from the interpolated central-difference gradient (mapped through the inverse-transpose
// of the axis matrix, so they are correct for skewed grids).

public enum MarchingCubes {

    // MARK: Table

    /// Corner c has offset (c & 1, (c >> 1) & 1, (c >> 2) & 1) along (axis0, axis1, axis2).
    static let cornerOffsets: [(Int, Int, Int)] = (0..<8).map { ($0 & 1, ($0 >> 1) & 1, ($0 >> 2) & 1) }

    /// 12 cube edges as corner pairs (low corner first); `edgeAxis` is the axis the edge runs along.
    static let edges: [(Int, Int)] = {
        var out: [(Int, Int)] = []
        for axis in 0..<3 {
            let bit = 1 << axis
            for c in 0..<8 where c & bit == 0 { out.append((c, c | bit)) }
        }
        return out
    }()

    static func edgeIndex(_ a: Int, _ b: Int) -> Int {
        let lo = min(a, b), hi = max(a, b)
        return edges.firstIndex { $0.0 == lo && $0.1 == hi }!
    }

    /// Six faces, each listed with its four corners counter-clockwise as seen from outside the cube.
    static let faces: [[Int]] = {
        func pos(_ c: Int) -> SIMD3<Double> {
            let o = cornerOffsets[c]; return SIMD3(Double(o.0), Double(o.1), Double(o.2))
        }
        var out: [[Int]] = []
        for axis in 0..<3 {
            for side in 0..<2 {
                let corners = (0..<8).filter { ($0 >> axis) & 1 == side }
                var n = SIMD3<Double>(0, 0, 0); n[axis] = side == 0 ? -1 : 1
                let center = corners.map(pos).reduce(SIMD3<Double>(0, 0, 0), +) / 4
                // Sort corners by angle around the outward normal (CCW seen from outside = CCW about +n).
                let u: SIMD3<Double> = axis == 0 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)
                let v = simd_cross(n, u)
                let sorted = corners.sorted { a, b in
                    let da = pos(a) - center, db = pos(b) - center
                    return atan2(simd_dot(da, v), simd_dot(da, u)) < atan2(simd_dot(db, v), simd_dot(db, u))
                }
                out.append(sorted)
            }
        }
        return out
    }()

    /// `triangleTable[case]` lists cube-edge indices, 3 per triangle. Case bit c set = corner c inside.
    public static let triangleTable: [[Int]] = (0..<256).map(triangulate)
    /// `edgeTable[case]` bit e set = edge e is crossed (classic 12-bit edge mask).
    public static let edgeTable: [Int] = (0..<256).map { cfg in
        var m = 0
        for (e, p) in edges.enumerated() where ((cfg >> p.0) & 1) != ((cfg >> p.1) & 1) { m |= 1 << e }
        return m
    }

    private static func triangulate(_ cfg: Int) -> [Int] {
        func inside(_ c: Int) -> Bool { (cfg >> c) & 1 == 1 }
        var next = [Int](repeating: -1, count: 12)
        for f in faces {
            // Walk the face boundary CCW; record crossings: A = outside→inside, B = inside→outside.
            var crossings: [(edge: Int, entering: Bool)] = []
            for i in 0..<4 {
                let a = f[i], b = f[(i + 1) % 4]
                if inside(a) != inside(b) { crossings.append((edgeIndex(a, b), inside(b))) }
            }
            guard !crossings.isEmpty else { continue }
            // Rotate so the list starts with an entering crossing, then pair A_k → B_k (inside separated).
            let start = crossings.firstIndex { $0.entering }!
            let rot = Array(crossings[start...] + crossings[..<start])
            var k = 0
            while k + 1 < rot.count { next[rot[k].edge] = rot[k + 1].edge; k += 2 }
        }
        var visited = [Bool](repeating: false, count: 12)
        var tris: [Int] = []
        for e0 in 0..<12 where next[e0] >= 0 && !visited[e0] {
            var loop: [Int] = []
            var e = e0
            while !visited[e] { visited[e] = true; loop.append(e); e = next[e] }
            guard loop.count >= 3 else { continue }
            tris += triangulateLoop(loop) ?? fan(loop)
        }
        return tris
    }

    /// Cube edges lying on each face (for diagonal validity).
    static let faceEdgeSets: [Set<Int>] = faces.map { f in Set((0..<4).map { edgeIndex(f[$0], f[($0 + 1) % 4]) }) }

    private static func fan(_ loop: [Int]) -> [Int] {
        var t: [Int] = []
        for i in 1..<(loop.count - 1) { t += [loop[0], loop[i], loop[i + 1]] }
        return t
    }

    /// Triangulates a loop without diagonals that lie on a cube face: such a diagonal could be generated
    /// by the neighbouring cell too and would make the shared edge non-manifold.
    private static func triangulateLoop(_ loop: [Int]) -> [Int]? {
        let n = loop.count
        func adjacent(_ a: Int, _ b: Int) -> Bool { (a + 1) % n == b || (b + 1) % n == a }
        func ok(_ a: Int, _ b: Int) -> Bool {
            if adjacent(a, b) { return true }
            let ea = loop[a], eb = loop[b]
            return !faceEdgeSets.contains { $0.contains(ea) && $0.contains(eb) }
        }
        // Polygon given by loop positions i...j (i < j), with edge (i, j) closing it.
        func solve(_ i: Int, _ j: Int) -> [Int]? {
            if j - i < 2 { return [] }
            for k in (i + 1)..<j where ok(i, k) && ok(k, j) {
                if let l = solve(i, k), let r = solve(k, j) { return l + [loop[i], loop[k], loop[j]] + r }
            }
            return nil
        }
        return solve(0, n - 1)
    }

    // MARK: Extraction

    /// Extract the isosurface `value == isovalue`. For `isovalue >= 0` the enclosed region is `value > isovalue`
    /// (sign `.positive`); for `isovalue < 0` it is `value < isovalue` (sign `.negative`, e.g. a negative orbital lobe).
    /// Normals point toward decreasing |value| (out of the lobe); triangles are CCW seen from that side.
    public static func extract(grid: VolumeGrid, isovalue: Double) -> IsoSurfaceMesh {
        let negative = isovalue < 0
        return extract(grid: grid, isovalue: isovalue, flip: negative)
    }

    /// Positive and negative lobes `[+|iso|, -|iso|]`. Both entries are always present (possibly empty).
    public static func orbitalLobes(grid: VolumeGrid, isovalue: Double) -> [IsoSurfaceMesh] {
        let iso = abs(isovalue)
        return [extract(grid: grid, isovalue: iso, flip: false), extract(grid: grid, isovalue: -iso, flip: true)]
    }

    private static func extract(grid: VolumeGrid, isovalue: Double, flip: Bool) -> IsoSurfaceMesh {
        var mesh = IsoSurfaceMesh(sign: flip ? .negative : .positive, isovalue: isovalue)
        guard grid.counts.count == 3, grid.axes.count == 3 else { return mesh }
        let nx = grid.counts[0], ny = grid.counts[1], nz = grid.counts[2]
        guard nx >= 2, ny >= 2, nz >= 2, grid.values.count >= nx * ny * nz else { return mesh }
        // Runs of cell layers along x, one per task: small enough to share out evenly over the cores.
        let layers = nx - 1, run = max(1, min(6, layers / 32)), runs = (layers + run - 1) / run
        let parts = MeshParts(count: runs)
        let shape = CellLayers(grid, isovalue: Float(isovalue), sign: flip ? -1 : 1)
        grid.values.withUnsafeBufferPointer { v in
            nonisolated(unsafe) let values = v.baseAddress!   // only read
            parallelLoop(runs, cost: 3 * v.count) { r in
                parts.set(r, shape.extract(values, from: r * run, to: min(layers, (r + 1) * run), openEnd: r + 1 < runs))
            }
        }
        // The runs follow one another, so vertices and triangles come out in the order of one pass over the grid.
        let all = parts.all
        mesh.vertices.reserveCapacity(all.reduce(0) { $0 + $1.vertices.count })
        mesh.normals.reserveCapacity(mesh.vertices.capacity)
        mesh.indices.reserveCapacity(all.reduce(0) { $0 + $1.indices.count })
        var base: UInt32 = 0, before: UInt32 = 0
        for (r, p) in all.enumerated() {
            // Triangles of a run's first layer use vertices on the plane it shares with the run before.
            let shared = r > 0 ? all[r - 1].endPlane : []
            for i in p.indices {
                mesh.indices.append(i & CellLayers.sharedBit != 0 ? before + UInt32(shared[Int(i & ~CellLayers.sharedBit)]) : base + i)
            }
            mesh.vertices += p.vertices
            mesh.normals += p.normals
            before = base
            base += UInt32(p.vertices.count)
        }
        return mesh
    }

    /// Mesh of some layers of cells. Indices count from the part's first vertex; with `sharedBit` they name an edge of the
    /// plane the part starts on, whose vertices the part before it made.
    fileprivate struct MeshPart: Sendable {
        var vertices: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        /// Vertices on the edges along y and z of the plane the part ends on: [2 · (j · nz + k) + (axis − 1)], −1 for none.
        var endPlane: [Int32] = []
    }

    /// Results of the parallel runs, each written once.
    private final class MeshParts: @unchecked Sendable {
        private let lock = NSLock()
        private var parts: [MeshPart]
        init(count: Int) { parts = [MeshPart](repeating: MeshPart(), count: count) }
        func set(_ i: Int, _ p: MeshPart) { lock.lock(); parts[i] = p; lock.unlock() }
        var all: [MeshPart] { lock.lock(); defer { lock.unlock() }; return parts }
    }

    /// Marching cubes over layers of cells, with everything about the grid worked out beforehand.
    private struct CellLayers: Sendable {
        static let sharedBit: UInt32 = 1 << 31
        let nx: Int, ny: Int, nz: Int
        let iso: Float, sgn: Float
        let a0: Vec3, a1: Vec3, a2: Vec3, org: Vec3
        let invT: simd_double3x3
        let reverse: Bool
        /// The triangulation table end to end: case c has the edges `tri[first[c]..<first[c + 1]]`.
        let tri: [UInt8], first: [Int]

        init(_ grid: VolumeGrid, isovalue: Float, sign: Float) {
            nx = grid.counts[0]; ny = grid.counts[1]; nz = grid.counts[2]
            iso = isovalue; sgn = sign
            a0 = grid.axes[0]; a1 = grid.axes[1]; a2 = grid.axes[2]; org = grid.origin
            let M = simd_double3x3(columns: (a0, a1, a2))
            let det = M.determinant
            invT = det != 0 ? M.inverse.transpose : matrix_identity_double3x3
            reverse = det < 0
            var t: [UInt8] = [], f = [0]
            for c in MarchingCubes.triangleTable { t += c.map(UInt8.init); f.append(t.count) }
            tri = t; first = f
        }

        func extract(_ values: UnsafePointer<Float>, from i0: Int, to i1: Int, openEnd: Bool) -> MeshPart {
            var part = MeshPart()
            let nx = nx, ny = ny, nz = nz, iso = iso, sgn = sgn, plane = ny * nz
            // Work on s = sign * (value - iso) so "inside" is always s > 0.
            @inline(__always) func s(_ i: Int, _ j: Int, _ k: Int) -> Float { sgn * (values[(i * ny + j) * nz + k] - iso) }
            // Gradient of s in index space (central differences, one-sided at the boundary).
            func gIndex(_ i: Int, _ j: Int, _ k: Int) -> SIMD3<Double> {
                func d(_ lo: Float, _ hi: Float, _ h: Int) -> Double { Double(hi - lo) / Double(h) }
                let gx = i == 0 ? d(s(0, j, k), s(1, j, k), 1) : i == nx - 1 ? d(s(i - 1, j, k), s(i, j, k), 1) : d(s(i - 1, j, k), s(i + 1, j, k), 2)
                let gy = j == 0 ? d(s(i, 0, k), s(i, 1, k), 1) : j == ny - 1 ? d(s(i, j - 1, k), s(i, j, k), 1) : d(s(i, j - 1, k), s(i, j + 1, k), 2)
                let gz = k == 0 ? d(s(i, j, 0), s(i, j, 1), 1) : k == nz - 1 ? d(s(i, j, k - 1), s(i, j, k), 1) : d(s(i, j, k - 1), s(i, j, k + 1), 2)
                return SIMD3(gx, gy, gz)
            }
            func vertex(_ i: Int, _ j: Int, _ k: Int, axis: Int) -> Int32 {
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
                part.vertices.append(SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z)))
                part.normals.append(SIMD3<Float>(Float(n.x), Float(n.y), Float(n.z)))
                return Int32(part.vertices.count - 1)
            }

            // Vertices on the edges of the planes on both sides of a layer (as `endPlane`) and on the edges between them.
            let edges = UnsafeMutablePointer<Int32>.allocate(capacity: 5 * plane)
            // 1 for points inside, for the planes on both sides, and per line: how many are inside.
            let inside = UnsafeMutablePointer<UInt8>.allocate(capacity: 2 * plane)
            let counts = UnsafeMutablePointer<Int>.allocate(capacity: 2 * ny)
            defer { edges.deallocate(); inside.deallocate(); counts.deallocate() }
            edges.update(repeating: -1, count: 5 * plane)
            var near = edges, far = edges + 2 * plane
            let across = edges + 4 * plane
            var inNear = inside, inFar = inside + plane, cNear = counts, cFar = counts + ny
            func mark(_ i: Int, _ into: UnsafeMutablePointer<UInt8>, _ count: UnsafeMutablePointer<Int>) {
                for j in 0..<ny {
                    let v = values + (i * ny + j) * nz, o = into + j * nz
                    var n = 0
                    if sgn > 0 { for k in 0..<nz { let b: UInt8 = v[k] > iso ? 1 : 0; o[k] = b; n &+= Int(b) } }
                    else { for k in 0..<nz { let b: UInt8 = v[k] < iso ? 1 : 0; o[k] = b; n &+= Int(b) } }
                    count[j] = n
                }
            }
            mark(i0, inNear, cNear)
            tri.withUnsafeBufferPointer { tri in first.withUnsafeBufferPointer { first in
                withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 12) { local in
                    for i in i0..<i1 {
                        mark(i + 1, inFar, cFar)
                        let borrowed = i == i0 && i0 > 0   // the near plane's vertices belong to the part before
                        for j in 0..<(ny - 1) {
                            let total = cNear[j] + cNear[j + 1] + cFar[j] + cFar[j + 1]
                            if total == 0 || total == 4 * nz { continue }
                            let p0 = inNear + j * nz, p1 = inFar + j * nz, p2 = p0 + nz, p3 = p1 + nz
                            @inline(__always) func column(_ k: Int) -> Int {
                                Int(p0[k]) | Int(p1[k]) << 1 | Int(p2[k]) << 2 | Int(p3[k]) << 3
                            }
                            var low = column(0)
                            for k in 0..<(nz - 1) {
                                let high = column(k + 1), cfg = low | high << 4
                                low = high
                                if cfg == 0 || cfg == 255 { continue }
                                // Edges 0–3 run along x, 4–7 along y, 8–11 along z (`MarchingCubes.edges`).
                                for e in 0..<12 {
                                    let bit = e & 3, axis = e >> 2
                                    let di, dj, dk: Int
                                    switch axis {
                                    case 0: di = 0; dj = bit & 1; dk = bit >> 1
                                    case 1: di = bit & 1; dj = 0; dk = bit >> 1
                                    default: di = bit & 1; dj = bit >> 1; dk = 0
                                    }
                                    let a = di | dj << 1 | dk << 2, b = a | 1 << axis
                                    if (cfg >> a) & 1 == (cfg >> b) & 1 { continue }
                                    let q = (j + dj) * nz + k + dk
                                    if axis > 0 && di == 0 && borrowed { local[e] = UInt32(2 * q + axis - 1) | Self.sharedBit; continue }
                                    let slot = axis == 0 ? across + q : (di == 0 ? near : far) + 2 * q + axis - 1
                                    if slot.pointee < 0 { slot.pointee = vertex(i + di, j + dj, k + dk, axis: axis) }
                                    local[e] = UInt32(slot.pointee)
                                }
                                var t = first[cfg]
                                let end = first[cfg + 1]
                                while t < end {
                                    let v0 = local[Int(tri[t])], v1 = local[Int(tri[t + 1])], v2 = local[Int(tri[t + 2])]
                                    t += 3
                                    if v0 == v1 || v1 == v2 || v0 == v2 { continue }
                                    part.indices.append(v0)
                                    part.indices.append(reverse ? v2 : v1)
                                    part.indices.append(reverse ? v1 : v2)
                                }
                            }
                        }
                        swap(&near, &far); swap(&inNear, &inFar); swap(&cNear, &cFar)
                        if i + 1 < i1 {
                            far.update(repeating: -1, count: 2 * plane)
                            across.update(repeating: -1, count: plane)
                        }
                    }
                }
            } }
            if openEnd { part.endPlane = Array(UnsafeBufferPointer(start: near, count: 2 * plane)) }
            return part
        }
    }

    // MARK: Diagnostics

    public static func surfaceArea(_ m: IsoSurfaceMesh) -> Double {
        var a = 0.0
        forEachTriangle(m) { p0, p1, p2 in a += 0.5 * simd_length(simd_cross(p1 - p0, p2 - p0)) }
        return a
    }

    /// Signed enclosed volume (positive for a closed mesh with outward CCW winding).
    public static func enclosedVolume(_ m: IsoSurfaceMesh) -> Double {
        var v = 0.0
        forEachTriangle(m) { p0, p1, p2 in v += simd_dot(p0, simd_cross(p1, p2)) / 6 }
        return v
    }

    /// True when every edge is shared by exactly two triangles that traverse it in opposite directions.
    public static func isClosedManifold(_ m: IsoSurfaceMesh) -> Bool {
        var directed = [UInt64: Int]()
        directed.reserveCapacity(m.indices.count)
        var t = 0
        while t + 2 < m.indices.count {
            let a = m.indices[t], b = m.indices[t + 1], c = m.indices[t + 2]
            for (u, v) in [(a, b), (b, c), (c, a)] {
                directed[UInt64(u) << 32 | UInt64(v), default: 0] += 1
            }
            t += 3
        }
        for (key, n) in directed {
            guard n == 1 else { return false }
            let u = key >> 32, v = key & 0xffff_ffff
            if directed[v << 32 | u] != 1 { return false }
        }
        return !m.indices.isEmpty
    }

    static func forEachTriangle(_ m: IsoSurfaceMesh, _ body: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) -> Void) {
        var t = 0
        while t + 2 < m.indices.count {
            let p0 = SIMD3<Double>(m.vertices[Int(m.indices[t])])
            let p1 = SIMD3<Double>(m.vertices[Int(m.indices[t + 1])])
            let p2 = SIMD3<Double>(m.vertices[Int(m.indices[t + 2])])
            body(p0, p1, p2)
            t += 3
        }
    }
}
