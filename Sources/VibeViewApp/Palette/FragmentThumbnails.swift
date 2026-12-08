import AppKit
import SwiftUI
import simd
import MolCore
import MolBuild

/// A 2-D skeletal drawing computed from a fragment's own 3-D template geometry: heavy atoms are projected onto
/// their best-fit plane (principal axes), carbons are bare vertices, heteroatoms are labelled with their
/// hydrogens, aromatic rings use one Kekulé structure, and the attachment point is drawn as an accent stub.
struct FragmentSketch: Equatable {
    struct Node: Equatable { var p: CGPoint; var label: String?; var z: Int }
    struct Edge: Equatable { var a: Int; var b: Int; var order: Int }
    var nodes: [Node] = []
    var edges: [Edge] = []
    /// Attachment stub: from the anchor node toward where the host would be.
    var stub: (anchor: Int, to: CGPoint)?

    static func == (l: FragmentSketch, r: FragmentSketch) -> Bool {
        l.nodes == r.nodes && l.edges == r.edges && l.stub?.anchor == r.stub?.anchor && l.stub?.to == r.stub?.to
    }

    /// Positions are normalised into the unit square [0,1]² (y down), aspect preserved and centred.
    static func make(_ f: Fragment) -> FragmentSketch {
        let m = f.molecule
        let heavyOnly = m.atoms.indices.filter { m.atoms[$0].atomicNumber > 1 }
        guard !heavyOnly.isEmpty else { return FragmentSketch() }
        // A single-atom template (element picker: C sp³, N sp²…) shows its hydrogens so the geometry reads.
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
        // Non-planar groups (tert-butyl, CF3…): tilt the view about both in-plane axes and keep the projection in which
        // atoms (and the stub end) overlap least.
        let w = simd_normalize(simd_cross(u, v))
        var best = (score: Double.infinity, u: u, v: v)
        for a in stride(from: -60.0, through: 60.0, by: 15.0) {
            for b in stride(from: -60.0, through: 60.0, by: 15.0) {
                let ra = a * .pi / 180, rb = b * .pi / 180
                let v1 = cos(ra) * v + sin(ra) * w
                let w1 = simd_cross(u, v1)
                let u1 = cos(rb) * u + sin(rb) * w1
                let q = pts.map { CGPoint(x: simd_dot($0 - c, u1), y: simd_dot($0 - c, v1)) }
                var sc = 0.0
                for i in q.indices { for j in q.indices where j > i {
                    let d2 = max(Double((q[i].x - q[j].x) * (q[i].x - q[j].x) + (q[i].y - q[j].y) * (q[i].y - q[j].y)), 0.01)
                    sc += 1 / d2
                } }
                sc *= 1 + 0.002 * (a * a + b * b) / 100   // prefer the principal plane when it is about as good
                if sc < best.score { best = (sc, u1, v1) }
            }
        }
        u = best.u; v = best.v
        func proj(_ p: Vec3) -> CGPoint { let d = p - c; return CGPoint(x: simd_dot(d, u), y: -simd_dot(d, v)) }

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
            let o: Int = switch kek.indices.contains(k) ? kek[k] : b.order {
            case .double: 2
            case .triple: 3
            default: 1
            }
            s.edges.append(Edge(a: ia, b: ib, order: o))
        }
        if let ai = index[f.anchor] {
            let a = proj(m.atoms[f.anchor].position), l = proj(m.atoms[f.leaving].position)
            let dx = l.x - a.x, dy = l.y - a.y, len = max(hypot(dx, dy), 1e-6)
            // A full bond length so the stub reads as "attaches here", even if the H was foreshortened.
            s.stub = (ai, CGPoint(x: a.x + dx / len * 1.0, y: a.y + dy / len * 1.0))
            // Turn the drawing so every stub points right (same reading direction across the library).
            let ang = -atan2(dy, dx)
            let ca = cos(ang), sa = sin(ang)
            func rot(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * ca - p.y * sa, y: p.x * sa + p.y * ca) }
            s.nodes = s.nodes.map { var n = $0; n.p = rot(n.p); return n }
            if let st = s.stub { s.stub = (st.anchor, rot(st.to)) }
        }
        // Normalise.
        var all = s.nodes.map(\.p); if let st = s.stub { all.append(st.to) }
        let minX = all.map(\.x).min()!, maxX = all.map(\.x).max()!, minY = all.map(\.y).min()!, maxY = all.map(\.y).max()!
        let span = max(maxX - minX, maxY - minY, 1.2)
        func norm(_ p: CGPoint) -> CGPoint {
            CGPoint(x: 0.5 + (p.x - (minX + maxX) / 2) / span, y: 0.5 + (p.y - (minY + maxY) / 2) / span)
        }
        s.nodes = s.nodes.map { var n = $0; n.p = norm(n.p); return n }
        if let st = s.stub { s.stub = (st.anchor, norm(st.to)) }
        return s
    }

    /// Draw into `rect` (flipped coordinates, y down).
    func draw(in rect: CGRect, ink: NSColor, accent: NSColor) {
        guard !nodes.isEmpty else { return }
        let pad = rect.width * 0.12
        let box = rect.insetBy(dx: pad, dy: pad)
        func P(_ p: CGPoint) -> CGPoint { CGPoint(x: box.minX + p.x * box.width, y: box.minY + p.y * box.height) }
        let lw = max(1.0, rect.width / 26)
        let fontSize = max(7, rect.width * 0.2)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let margin = lw * 1.3
        let center = nodes.reduce(CGPoint.zero) { CGPoint(x: $0.x + P($1.p).x, y: $0.y + P($1.p).y) }
        let cen = CGPoint(x: center.x / CGFloat(nodes.count), y: center.y / CGFloat(nodes.count))

        var neighbours = [[Int]](repeating: [], count: nodes.count)
        for ed in edges { neighbours[ed.a].append(ed.b); neighbours[ed.b].append(ed.a) }

        // Label layout: the element symbol is centred on its atom; hydrogens ("H", "H2") go on the side away from
        // the bonds, so "NH" in a ring reads "HN" when the ring lies to its right. The box (cap height, not the
        // font's line height) is what bonds are trimmed against.
        struct LabelLayout { var text: NSAttributedString; var origin: CGPoint; var box: CGRect }
        var layouts = [LabelLayout?](repeating: nil, count: nodes.count)
        var extraLabels: [(NSAttributedString, CGPoint)] = []
        for (i, n) in nodes.enumerated() {
            guard let label = n.label else { continue }
            let p = P(n.p)
            let sym = Elements.symbol(n.z)
            let hPart = String(label.dropFirst(sym.count))
            var dirs: [CGPoint] = neighbours[i].map { CGPoint(x: P(nodes[$0].p).x - p.x, y: P(nodes[$0].p).y - p.y) }
            if stub?.anchor == i, let st = stub { dirs.append(CGPoint(x: P(st.to).x - p.x, y: P(st.to).y - p.y)) }
            let eps: CGFloat = 0.5
            let bondsLeft = dirs.contains { $0.x < -eps }, bondsRight = dirs.contains { $0.x > eps }
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: FragmentSketch.labelColor(n.z, ink: ink)]
            let symW = NSAttributedString(string: sym, attributes: [.font: font]).size().width
            if !hPart.isEmpty && bondsLeft && bondsRight {
                // Bonds on both sides (N–H in a chain with the attachment stub): stack the H above or below the
                // symbol, on the side with fewer bonds.
                let below = dirs.reduce(0) { $0 + $1.y } < 0
                let symStr = NSAttributedString(string: sym, attributes: attrs)
                let hStr = NSAttributedString(string: hPart, attributes: attrs)
                let ssz = symStr.size(), hsz = hStr.size()
                let symOrigin = CGPoint(x: p.x - symW / 2, y: p.y - ssz.height / 2)
                let capTop = symOrigin.y + (font.ascender - font.capHeight)
                let symBox = CGRect(x: symOrigin.x, y: capTop, width: ssz.width, height: font.capHeight)
                let step = font.capHeight * 1.25
                let hOrigin = CGPoint(x: p.x - hsz.width / 2, y: symOrigin.y + (below ? step : -step))
                layouts[i] = LabelLayout(text: symStr, origin: symOrigin, box: symBox.insetBy(dx: -margin, dy: -margin))
                extraLabels.append((hStr, hOrigin))
                continue
            }
            let hLeft = !hPart.isEmpty && bondsRight && !bondsLeft
            let text = hLeft ? hPart + sym : label
            let str = NSAttributedString(string: text, attributes: attrs)
            let sz = str.size()
            var x = hLeft ? p.x + symW / 2 - sz.width : p.x - symW / 2
            x = min(max(x, rect.minX + 1), rect.maxX - sz.width - 1)
            let origin = CGPoint(x: x, y: p.y - sz.height / 2)
            // Glyph box: cap height centred where the text's cap line sits (flipped: y down).
            let capTop = origin.y + (font.ascender - font.capHeight)
            let box = CGRect(x: x, y: capTop, width: sz.width, height: font.capHeight).insetBy(dx: -margin, dy: -margin)
            layouts[i] = LabelLayout(text: str, origin: origin, box: box)
        }
        /// Distance from `p` (inside `r`) along the unit direction (ux, uy) to the edge of `r`.
        func exit(_ p: CGPoint, _ ux: CGFloat, _ uy: CGFloat, _ r: CGRect) -> CGFloat {
            var t = CGFloat.infinity
            if ux > 1e-6 { t = min(t, (r.maxX - p.x) / ux) } else if ux < -1e-6 { t = min(t, (r.minX - p.x) / ux) }
            if uy > 1e-6 { t = min(t, (r.maxY - p.y) / uy) } else if uy < -1e-6 { t = min(t, (r.minY - p.y) / uy) }
            return t.isFinite ? max(t, 0) : 0
        }
        func trimmed(_ a: Int, _ pa: CGPoint, _ pb: CGPoint, toward b: Int?) -> (CGPoint, CGPoint) {
            let dx = pb.x - pa.x, dy = pb.y - pa.y, len = max(hypot(dx, dy), 1e-6)
            let ux = dx / len, uy = dy / len
            var s = pa, e = pb
            if let l = layouts[a] { let t = exit(pa, ux, uy, l.box); s = CGPoint(x: pa.x + ux * t, y: pa.y + uy * t) }
            if let b, let l = layouts[b] { let t = exit(pb, -ux, -uy, l.box); e = CGPoint(x: pb.x - ux * t, y: pb.y - uy * t) }
            return (s, e)
        }
        /// Centre of the smallest ring through edge a–b (shortest other path from a to b), nil when not in a ring.
        func ringCentre(_ a: Int, _ b: Int) -> CGPoint? {
            var prev = [Int](repeating: -1, count: nodes.count)
            prev[a] = a
            var queue = [a], k = 0
            while k < queue.count {
                let x = queue[k]; k += 1
                for y in neighbours[x] where prev[y] == -1 && !(x == a && y == b) {
                    prev[y] = x; queue.append(y)
                }
            }
            guard prev[b] != -1 else { return nil }
            var path = [b], x = b
            while x != a { x = prev[x]; path.append(x) }
            let sum = path.reduce(CGPoint.zero) { CGPoint(x: $0.x + P(nodes[$1].p).x, y: $0.y + P(nodes[$1].p).y) }
            return CGPoint(x: sum.x / CGFloat(path.count), y: sum.y / CGFloat(path.count))
        }
        func line(_ s: CGPoint, _ e: CGPoint, _ color: NSColor, width: CGFloat) {
            let path = NSBezierPath(); path.move(to: s); path.line(to: e)
            path.lineWidth = width; path.lineCapStyle = .round
            color.setStroke(); path.stroke()
        }

        if let st = stub {
            let (s, e) = trimmed(st.anchor, P(nodes[st.anchor].p), P(st.to), toward: nil)
            line(s, e, accent, width: lw)
            accent.setFill()
            let r = lw * 1.4
            NSBezierPath(ovalIn: CGRect(x: e.x - r, y: e.y - r, width: 2 * r, height: 2 * r)).fill()
        }
        for ed in edges {
            let pa = P(nodes[ed.a].p), pb = P(nodes[ed.b].p)
            let (s, e) = trimmed(ed.a, pa, pb, toward: ed.b)
            let dx = e.x - s.x, dy = e.y - s.y, len = max(hypot(dx, dy), 1e-6)
            var nx = -dy / len, ny = dx / len
            let off = lw * 2.0
            switch ed.order {
            case 2:
                let mid = CGPoint(x: (s.x + e.x) / 2, y: (s.y + e.y) / 2)
                if let rc = ringCentre(ed.a, ed.b) {
                    // In a ring: full line on the ring bond, shorter second line inside the ring (toward its centre).
                    if (rc.x - mid.x) * nx + (rc.y - mid.y) * ny < 0 { nx = -nx; ny = -ny }
                    line(s, e, ink, width: lw)
                    let shA = layouts[ed.a] == nil ? 0.16 : 0.06, shB = layouts[ed.b] == nil ? 0.16 : 0.06
                    let s2 = CGPoint(x: s.x + dx * shA + nx * off, y: s.y + dy * shA + ny * off)
                    let e2 = CGPoint(x: e.x - dx * shB + nx * off, y: e.y - dy * shB + ny * off)
                    line(s2, e2, ink, width: lw)
                } else {
                    // Chain or terminal (C=O, C=C): two lines centred on the bond.
                    if (cen.x - mid.x) * nx + (cen.y - mid.y) * ny < 0 { nx = -nx; ny = -ny }
                    let h = off / 2
                    line(CGPoint(x: s.x + nx * h, y: s.y + ny * h), CGPoint(x: e.x + nx * h, y: e.y + ny * h), ink, width: lw)
                    line(CGPoint(x: s.x - nx * h, y: s.y - ny * h), CGPoint(x: e.x - nx * h, y: e.y - ny * h), ink, width: lw)
                }
            case 3:
                line(s, e, ink, width: lw)
                line(CGPoint(x: s.x + nx * off, y: s.y + ny * off), CGPoint(x: e.x + nx * off, y: e.y + ny * off), ink, width: lw)
                line(CGPoint(x: s.x - nx * off, y: s.y - ny * off), CGPoint(x: e.x - nx * off, y: e.y - ny * off), ink, width: lw)
            default:
                line(s, e, ink, width: lw)
            }
        }
        for l in layouts.compactMap({ $0 }) { l.text.draw(at: l.origin) }
        for (t, o) in extraLabels { t.draw(at: o) }
    }

    static func labelColor(_ z: Int, ink: NSColor) -> NSColor {
        switch z {
        case 7: return NSColor.systemBlue
        case 8: return NSColor.systemRed
        case 9, 17: return NSColor.systemGreen
        case 16: return NSColor.systemYellow.blended(withFraction: 0.35, of: .systemOrange) ?? .systemYellow
        case 35: return NSColor.systemBrown
        case 53: return NSColor.systemPurple
        case 15: return NSColor.systemOrange
        default: return ink
        }
    }
}

/// Cached thumbnails for the fragment palette (generated once per fragment and size).
@MainActor
enum FragmentThumbnails {
    private static let cache = NSCache<NSString, NSImage>()
    private static var sketches: [String: FragmentSketch] = [:]
    /// Thumbnail ids starting with this name a GroupLibrary entry instead of a fragment.
    static let groupPrefix = "group:"
    /// Bumped when a user fragment changes (rename, new attachment point), so its thumbnail is drawn again.
    private static var generation: [String: Int] = [:]
    static func invalidate(_ id: String) { sketches[id] = nil; generation[id, default: 0] += 1 }
    static func generation(of id: String) -> Int { generation[id] ?? 0 }

    static func sketch(_ id: String) -> FragmentSketch? {
        if let s = sketches[id] { return s }
        let f: Fragment
        if id.hasPrefix(groupPrefix) {
            guard let g = GroupLibrary.group(id: String(id.dropFirst(groupPrefix.count))) else { return nil }
            f = g.fragment
        } else {
            guard let ff = FragmentLibrary.fragment(id: id) else { return nil }
            f = ff
        }
        let s = FragmentSketch.make(f)
        sketches[id] = s
        return s
    }

    static func image(_ id: String, side: CGFloat = 30) -> NSImage {
        let key = "\(id)#\(generation[id] ?? 0)@\(side)" as NSString
        if let img = cache.object(forKey: key) { return img }
        let s = sketch(id) ?? FragmentSketch()
        // Drawn lazily in the current appearance (label colours adapt to light/dark).
        let img = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            s.draw(in: rect, ink: .labelColor, accent: .controlAccentColor)
            return true
        }
        cache.setObject(img, forKey: key)
        return img
    }
}

extension FragmentThumbnails {
    /// Dev aid (`VIBEVIEW_FRAGMENT_SHEET=out.png`): every library fragment's thumbnail on one sheet, dark and light.
    static func writeContactSheet(to path: String, side: CGFloat = 60) {
        let items = FragmentLibrary.all
        let cols = 8, rows = (items.count + cols - 1) / cols
        let cell = side + 10
        let w = CGFloat(cols) * cell, h = CGFloat(rows) * cell
        let sheet = NSImage(size: NSSize(width: w * 2, height: h), flipped: true) { _ in
            for (pane, dark) in [(0, true), (1, false)] {
                (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill()
                CGRect(x: CGFloat(pane) * w, y: 0, width: w, height: h).fill()
                let ink: NSColor = dark ? NSColor(white: 0.92, alpha: 1) : .black
                for (k, f) in items.enumerated() {
                    let r = CGRect(x: CGFloat(pane) * w + CGFloat(k % cols) * cell + 5, y: CGFloat(k / cols) * cell + 5, width: side, height: side)
                    (sketch(f.id) ?? FragmentSketch()).draw(in: r, ink: ink, accent: .systemBlue)
                }
            }
            return true
        }
        guard let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }
}

/// SwiftUI wrapper.
struct FragmentThumbnail: View {
    let id: String
    var side: CGFloat = 30
    /// `FragmentThumbnails.generation(of:)`: a changed value makes SwiftUI draw the row again.
    var generation = 0
    var body: some View {
        Image(nsImage: FragmentThumbnails.image(id, side: side))
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}
