import Foundation
import MolSIMD
import MolCore

// Windows port of macOS VibeViewApp/Palette/FragmentThumbnails.swift `FragmentSketch.make` (b9f4ab8, 33ceb70: the
// attachment stub points right). Only the geometry lives here; the Electron sidebar draws it
// (windows/renderer/src/fragment-sketch.js: labels, bonds trimmed at the glyphs, ring double bonds inside the ring).

/// A 2-D skeletal drawing computed from a fragment's own 3-D template geometry: heavy atoms are projected onto
/// their best-fit plane (principal axes), carbons are bare vertices, heteroatoms are labelled with their
/// hydrogens, aromatic rings use one Kekulé structure, and the attachment point is a stub from the anchor.
public struct FragmentSketch: Equatable, Sendable {
    public struct Point: Equatable, Sendable { public var x: Double; public var y: Double }
    public struct Node: Equatable, Sendable { public var p: Point; public var label: String?; public var z: Int }
    public struct Edge: Equatable, Sendable { public var a: Int; public var b: Int; public var order: Int }
    public var nodes: [Node] = []
    public var edges: [Edge] = []
    /// Attachment stub: from node `stubAnchor` toward where the host would be (`stubTo`).
    public var stubAnchor: Int?
    public var stubTo: Point?
    public init() {}

    /// Positions are normalised into the unit square [0,1]² (y down), aspect preserved and centred.
    public static func make(_ f: Fragment) -> FragmentSketch {
        let m = f.molecule
        let heavyOnly = m.atoms.indices.filter { m.atoms[$0].atomicNumber > 1 }
        guard !heavyOnly.isEmpty, m.atoms.indices.contains(f.leaving) else { return FragmentSketch() }
        // A single-atom template (C sp³, N sp²…) shows its hydrogens so the geometry reads.
        let showH = heavyOnly.count == 1
        let heavy = showH ? m.atoms.indices.filter { $0 != f.leaving } : heavyOnly
        let index = Dictionary(uniqueKeysWithValues: heavy.enumerated().map { ($1, $0) })

        // Best-fit plane of the heavy atoms (+ the attachment direction so the stub is not foreshortened).
        var pts = heavy.map { m.atoms[$0].position }
        pts.append(m.atoms[f.leaving].position)
        let c = pts.reduce(Vec3.zero, +) / Double(pts.count)
        var cov = simd_double3x3(0)
        for p in pts { let d = p - c; cov += simd_double3x3(columns: (d * d.x, d * d.y, d * d.z)) }
        let eig = VecMath.symmetricEigen(cov)
        let vals = [eig.values.x, eig.values.y, eig.values.z]
        let cols = [eig.vectors.columns.0, eig.vectors.columns.1, eig.vectors.columns.2]
        let order = [0, 1, 2].sorted { vals[$0] > vals[$1] }
        var u = cols[order[0]], v = cols[order[1]]
        if simd_length(u) < 1e-9 { u = Vec3(1, 0, 0) }
        if simd_length(v) < 1e-9 || pts.count < 3 { v = buildPerpendicular(u) }
        // Non-planar groups (tert-butyl, CF3…): tilt the view about both in-plane axes and keep the projection in
        // which atoms (and the stub end) overlap least.
        let w = simd_normalize(simd_cross(u, v))
        var best = (score: Double.infinity, u: u, v: v)
        for a in stride(from: -60.0, through: 60.0, by: 15.0) {
            for b in stride(from: -60.0, through: 60.0, by: 15.0) {
                let ra = a * .pi / 180, rb = b * .pi / 180
                let v1 = cos(ra) * v + sin(ra) * w
                let w1 = simd_cross(u, v1)
                let u1 = cos(rb) * u + sin(rb) * w1
                let q = pts.map { (simd_dot($0 - c, u1), simd_dot($0 - c, v1)) }
                var sc = 0.0
                for i in q.indices { for j in q.indices where j > i {
                    let dx = q[i].0 - q[j].0, dy = q[i].1 - q[j].1
                    sc += 1 / max(dx * dx + dy * dy, 0.01)
                } }
                sc *= 1 + 0.002 * (a * a + b * b) / 100   // prefer the principal plane when it is about as good
                if sc < best.score { best = (sc, u1, v1) }
            }
        }
        u = best.u; v = best.v
        func proj(_ p: Vec3) -> Point { let d = p - c; return Point(x: simd_dot(d, u), y: -simd_dot(d, v)) }

        let kek = m.kekuleDisplayOrders()
        var s = FragmentSketch()
        for i in heavy {
            let z = m.atoms[i].atomicNumber
            let hCount = m.buildNeighbors(of: i).filter { $0 != f.leaving && m.atoms[$0].atomicNumber == 1 }.count
            var label: String? = nil
            if showH {
                label = Elements.symbol(z)
            } else if z != 6 || heavy.count == 1 {
                let sym = Elements.symbol(z)
                label = hCount == 0 ? sym : sym + "H" + (hCount > 1 ? "\(hCount)" : "")
            }
            s.nodes.append(Node(p: proj(m.atoms[i].position), label: label, z: z))
        }
        for (k, b) in m.bonds.enumerated() {
            guard let ia = index[b.a], let ib = index[b.b] else { continue }
            let o: Int
            switch kek.indices.contains(k) ? kek[k] : b.order {
            case .double: o = 2
            case .triple: o = 3
            default: o = 1
            }
            s.edges.append(Edge(a: ia, b: ib, order: o))
        }
        if let ai = index[f.anchor] {
            let a = proj(m.atoms[f.anchor].position), l = proj(m.atoms[f.leaving].position)
            let dx = l.x - a.x, dy = l.y - a.y, len = max(hypot(dx, dy), 1e-6)
            // A full bond length so the stub reads as "attaches here", even if the H was foreshortened.
            s.stubAnchor = ai
            s.stubTo = Point(x: a.x + dx / len, y: a.y + dy / len)
            // Turn the drawing so every stub points right (same reading direction across the library).
            let ang = -atan2(dy, dx)
            let ca = cos(ang), sa = sin(ang)
            func rot(_ p: Point) -> Point { Point(x: p.x * ca - p.y * sa, y: p.x * sa + p.y * ca) }
            s.nodes = s.nodes.map { var n = $0; n.p = rot(n.p); return n }
            s.stubTo = s.stubTo.map(rot)
        }
        // Normalise.
        var all = s.nodes.map(\.p); if let st = s.stubTo { all.append(st) }
        let minX = all.map(\.x).min()!, maxX = all.map(\.x).max()!, minY = all.map(\.y).min()!, maxY = all.map(\.y).max()!
        let span = max(maxX - minX, maxY - minY, 1.2)
        func norm(_ p: Point) -> Point { Point(x: 0.5 + (p.x - (minX + maxX) / 2) / span, y: 0.5 + (p.y - (minY + maxY) / 2) / span) }
        s.nodes = s.nodes.map { var n = $0; n.p = norm(n.p); return n }
        s.stubTo = s.stubTo.map(norm)
        return s
    }
}
