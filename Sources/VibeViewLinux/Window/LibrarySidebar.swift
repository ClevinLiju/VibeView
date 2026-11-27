// Left sidebar: quick element tiles, the periodic table, element-group picker and the searchable fragment library.
// Linux port of VibeViewApp/Window/{LibrarySidebar,ElementGroupPicker}.swift and Palette/FragmentThumbnails.swift.
import Foundation
import CGtk
import simd
import MolCore
import MolBuild

@MainActor
final class LibrarySidebar {
    let root: Ptr
    private weak var editor: EditorModel?
    private var tiles: [(Int, Ptr)] = []
    private var fragmentRows: [(id: String, name: String, row: Ptr, section: Ptr)] = []
    private var sections: [Ptr] = []
    private let hint: Ptr
    private let emptyLabel: Ptr

    static let quickElements = [1, 6, 7, 8, 9, 15, 16, 17, 35, 53, 5, 14]

    init(editor: EditorModel, window: MainWindow) {
        self.editor = editor
        let content = Gtk.vbox(4)
        W(content).margins(top: 6, bottom: 10, start: 10, end: 10)

        let search = Gtk.searchEntry(placeholder: "Fragments") { _ in }
        W(search).margins(top: 8, bottom: 2, start: 10, end: 10)

        Gtk.append(content, Gtk.label("Elements", css: "vv-section-title"))
        let grid = Gtk.grid(rowSpacing: 6, columnSpacing: 6)
        gtk_grid_set_column_homogeneous(cast(grid), 1)
        for (i, z) in Self.quickElements.enumerated() {
            let b = Gtk.button(ElementInfo.symbol(z)) { }
            W(b).css("vv-tile").css("vv-el-\(z)").hexpand()
                .tooltip("\(ElementInfo.name(z)) — click to sketch; hybridized forms and functional groups are offered")
            Signal.void(b, "clicked") { [weak editor] in
                guard let editor else { return }
                editor.payload = .element(z); editor.tool = .build
                if ElementGroupPicker.hasGroups(z) {
                    var pop: Ptr?
                    let picker = ElementGroupPicker.make(editor: editor, z: z) { if let p = pop { Gtk.popdown(p) } }
                    W(picker).margin(12)
                    pop = Gtk.transientPopover(picker, parent: b, position: GTK_POS_RIGHT)
                }
            }
            Gtk.attach(grid, b, Int32(i % 4), Int32(i / 4))
            tiles.append((z, b))
        }
        Gtk.append(content, grid)
        let ptable = Gtk.button("Periodic Table…", icon: "view-grid-symbolic", flat: true) { }
        W(ptable).halign(GTK_ALIGN_START)
        Signal.void(ptable, "clicked") { [weak editor] in
            guard let editor else { return }
            PeriodicTablePopover.present(editor: editor, anchor: ptable, position: GTK_POS_RIGHT)
        }
        Gtk.append(content, ptable)

        emptyLabel = Gtk.label("No matching fragments", css: "vv-caption")
        W(emptyLabel).visible(false).margins(top: 8)
        for cat in BuildOps.categories {
            let sec = Gtk.vbox(1)
            Gtk.append(sec, Gtk.label(cat.title, css: "vv-section-title"))
            for f in cat.fragments {
                let row = Gtk.hbox(8)
                let thumb = FragmentThumbnails.widget(f.id, side: 30)
                Gtk.append(row, thumb)
                Gtk.append(row, Gtk.label(f.name))
                let b = raw(gtk_button_new())!
                gtk_button_set_child(cast(b), cast(row))
                gtk_button_set_has_frame(cast(b), 0)
                W(b).css("vv-fragment-row").tooltip(f.name)
                let id = f.id
                Signal.void(b, "clicked") { [weak editor] in editor?.payload = .fragment(id); editor?.tool = .build }
                Gtk.append(sec, b)
                fragmentRows.append((f.id, f.name, b, sec))
            }
            sections.append(sec)
            Gtk.append(content, sec)
        }
        Gtk.append(content, emptyLabel)

        let scroller = Gtk.scrolled(content, hpolicy: GTK_POLICY_NEVER)
        W(scroller).vexpand()

        hint = Gtk.vbox(3, [
            Gtk.label("Sketching", css: "vv-heading"),
            Gtk.label("Click empty space to place · click a hydrogen to substitute it · click a heavy atom to replace it in place · Alt-click an atom to grow from it · click a bond to cycle its order",
                      wrap: true, css: "vv-caption"),
        ])
        W(hint).css("vv-hint-section")
        gtk_label_set_max_width_chars(cast(gtk_widget_get_last_child(cast(hint))), 24)

        root = Gtk.vbox(0, [search, scroller, hint])
        W(root).css("vv-sidebar").size(200, -1)

        Signal.void(search, "search-changed") { [weak self] in self?.filter(Gtk.text(search)) }
        editor.observe([.payload, .tool]) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func filter(_ q: String) {
        let q = q.trimmingCharacters(in: .whitespaces)
        var visibleBySection: [UnsafeMutableRawPointer: Bool] = [:]
        for r in fragmentRows {
            let on = q.isEmpty || r.name.localizedCaseInsensitiveContains(q)
            W(r.row).visible(on)
            if on { visibleBySection[r.section] = true }
        }
        for s in sections { W(s).visible(visibleBySection[s] ?? false) }
        W(emptyLabel).visible(visibleBySection.isEmpty)
    }

    private func refresh() {
        guard let e = editor else { return }
        for (z, b) in tiles {
            var on = e.payload == .element(z)
            if case .group(let id) = e.payload { on = GroupLibrary.group(id: id)?.element == z }
            W(b).css("selected", on)
        }
        for r in fragmentRows { W(r.row).css("selected", e.payload == .fragment(r.id)) }
        W(hint).visible(e.tool == .build)
    }
}

// MARK: - Element group picker

/// What can be sketched for one element: the atom alone (hydrogens added automatically), its hybridized forms and
/// the functional groups built on it (MolBuild `GroupLibrary`), each with a thumbnail drawn from its template.
@MainActor
enum ElementGroupPicker {
    static func hasGroups(_ z: Int) -> Bool { !GroupLibrary.groups(forElement: z).isEmpty }

    static func make(editor: EditorModel, z: Int, thumb: Int32 = 40, onPick: @escaping () -> Void) -> Ptr {
        let all = GroupLibrary.groups(forElement: z)
        let atoms = all.filter { $0.kind == .atom }
        let groups = all.filter { $0.kind == .group }
        let box = Gtk.vbox(8)
        let head = Gtk.hbox(8, [
            Gtk.label(ElementInfo.name(z), css: "vv-heading"),
            Gtk.label("Click empty space to place, a hydrogen to substitute it, a heavy atom to replace it", css: "vv-caption"),
        ])
        Gtk.append(box, head)

        func section(_ title: String, _ items: [(BuildPayload, String?, String, String, String)]) {
            Gtk.append(box, Gtk.label(title, css: "vv-section-title"))
            let flow = raw(gtk_flow_box_new())!
            gtk_flow_box_set_selection_mode(cast(flow), GTK_SELECTION_NONE)
            gtk_flow_box_set_max_children_per_line(cast(flow), 7)
            gtk_flow_box_set_min_children_per_line(cast(flow), 7)
            gtk_flow_box_set_row_spacing(cast(flow), 4)
            gtk_flow_box_set_column_spacing(cast(flow), 4)
            gtk_flow_box_set_homogeneous(cast(flow), 1)
            for (payload, thumbID, title, sub, help) in items {
                let v = Gtk.vbox(1)
                if let id = thumbID {
                    let t = FragmentThumbnails.widget(id, side: thumb)
                    W(t).halign(GTK_ALIGN_CENTER)
                    Gtk.append(v, t)
                } else {
                    let l = Gtk.markup("<span size='large' weight='bold'>\(esc(title))</span>", xalign: 0.5)
                    W(l).size(thumb, thumb)
                    Gtk.append(v, l)
                }
                let tl = Gtk.label(title, xalign: 0.5, css: "title"); Gtk.ellipsize(tl)
                let sl = Gtk.label(sub, xalign: 0.5, css: "sub"); Gtk.ellipsize(sl)
                Gtk.append(v, tl); Gtk.append(v, sl)
                let b = raw(gtk_button_new())!
                gtk_button_set_child(cast(b), cast(v))
                gtk_button_set_has_frame(cast(b), 0)
                W(b).css("vv-group-tile").css("selected", editor.payload == payload).tooltip(help).size(thumb + 32, thumb + 30)
                Signal.void(b, "clicked") { [weak editor] in
                    editor?.payload = payload; editor?.tool = .build; onPick()
                }
                gtk_flow_box_append(cast(flow), cast(b))
            }
            Gtk.append(box, flow)
        }

        var atomItems: [(BuildPayload, String?, String, String, String)] = [
            (.element(z), atoms.first.map { FragmentThumbnails.groupPrefix + $0.id }, ElementInfo.symbol(z), "alone, +H",
             "\(ElementInfo.name(z)) with hydrogens added automatically"),
        ]
        for g in atoms {
            atomItems.append((.group(g.id), FragmentThumbnails.groupPrefix + g.id, g.label, g.hybridization.map(hybTitle) ?? "", g.name))
        }
        section("Atom", atomItems)
        if !groups.isEmpty {
            section("Functional groups", groups.map { (.group($0.id), FragmentThumbnails.groupPrefix + $0.id, $0.label, shortName($0.name), $0.name) })
        }
        W(box).size(520, -1)
        return box
    }

    private static func hybTitle(_ h: Hybridization) -> String {
        switch h { case .sp: "linear"; case .sp2: "trigonal"; case .sp3: "tetrahedral"; case .none: "" }
    }
    private static func shortName(_ s: String) -> String {
        let t = s.components(separatedBy: " (").first ?? s
        return t.count <= 14 ? t : String(t.prefix(13)) + "…"
    }
}

// MARK: - Fragment thumbnails (cairo)

/// A 2-D skeletal drawing computed from a fragment's own 3-D template geometry: heavy atoms projected on their
/// best-fit plane, carbons as bare vertices, heteroatoms labelled with their hydrogens, one Kekulé structure for
/// aromatic rings, and the attachment point drawn as an accent stub.
struct FragmentSketch {
    struct Node { var p: CGPoint; var label: String?; var z: Int }
    struct Edge { var a: Int; var b: Int; var order: Int }
    var nodes: [Node] = []
    var edges: [Edge] = []
    var stub: (anchor: Int, to: CGPoint)?

    /// Positions normalised into the unit square [0,1]² (y down), aspect preserved and centred.
    static func make(_ f: Fragment) -> FragmentSketch {
        let m = f.molecule
        let heavyOnly = m.atoms.indices.filter { m.atoms[$0].atomicNumber > 1 }
        guard !heavyOnly.isEmpty else { return FragmentSketch() }
        let showH = heavyOnly.count == 1
        let heavy = showH ? m.atoms.indices.filter { $0 != f.leaving } : heavyOnly
        let index = Dictionary(uniqueKeysWithValues: heavy.enumerated().map { ($1, $0) })

        var pts = heavy.map { m.atoms[$0].position }
        if m.atoms.indices.contains(f.leaving) { pts.append(m.atoms[f.leaving].position) }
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
                sc *= 1 + 0.002 * (a * a + b * b) / 100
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
        if let ai = index[f.anchor], m.atoms.indices.contains(f.leaving) {
            let a = proj(m.atoms[f.anchor].position), l = proj(m.atoms[f.leaving].position)
            let dx = l.x - a.x, dy = l.y - a.y, len = max(hypot(dx, dy), 1e-6)
            s.stub = (ai, CGPoint(x: a.x + dx / len, y: a.y + dy / len))
        }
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

    typealias RGB = (r: Double, g: Double, b: Double)

    /// Draw into a `side`×`side` cairo surface.
    func draw(_ cr: OpaquePointer, side: Double, ink: RGB, accent: RGB, dark: Bool) {
        guard !nodes.isEmpty else { return }
        let pad = side * 0.12
        let boxW = side - 2 * pad
        func P(_ p: CGPoint) -> CGPoint { CGPoint(x: pad + p.x * boxW, y: pad + p.y * boxW) }
        let lw = max(1.0, side / 26)
        let fontSize = max(7, side * 0.2)
        let labelGap = fontSize * 0.55
        let center = nodes.reduce(CGPoint.zero) { CGPoint(x: $0.x + P($1.p).x, y: $0.y + P($1.p).y) }
        let cen = CGPoint(x: center.x / CGFloat(nodes.count), y: center.y / CGFloat(nodes.count))

        func trimmed(_ a: Int, _ pa: CGPoint, _ pb: CGPoint, toward b: Int?) -> (CGPoint, CGPoint) {
            let dx = pb.x - pa.x, dy = pb.y - pa.y, len = max(hypot(dx, dy), 1e-6)
            var s = pa, e = pb
            if nodes[a].label != nil { s = CGPoint(x: pa.x + dx / len * labelGap, y: pa.y + dy / len * labelGap) }
            if let b, nodes[b].label != nil { e = CGPoint(x: pb.x - dx / len * labelGap, y: pb.y - dy / len * labelGap) }
            return (s, e)
        }
        func line(_ s: CGPoint, _ e: CGPoint, _ c: RGB) {
            cairo_set_source_rgb(cr, c.r, c.g, c.b)
            cairo_set_line_width(cr, lw)
            cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
            cairo_move_to(cr, Double(s.x), Double(s.y)); cairo_line_to(cr, Double(e.x), Double(e.y))
            cairo_stroke(cr)
        }
        if let st = stub {
            let (s, e) = trimmed(st.anchor, P(nodes[st.anchor].p), P(st.to), toward: nil)
            line(s, e, accent)
            cairo_set_source_rgb(cr, accent.r, accent.g, accent.b)
            cairo_arc(cr, Double(e.x), Double(e.y), lw * 1.4, 0, 2 * .pi)
            cairo_fill(cr)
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
                if (cen.x - mid.x) * nx + (cen.y - mid.y) * ny < 0 { nx = -nx; ny = -ny }
                let inRingLike = nodes[ed.a].label == nil && nodes[ed.b].label == nil && edges.count >= 3
                if inRingLike {
                    line(s, e, ink)
                    let sh = 0.16
                    line(CGPoint(x: s.x + dx * sh + nx * off, y: s.y + dy * sh + ny * off),
                         CGPoint(x: e.x - dx * sh + nx * off, y: e.y - dy * sh + ny * off), ink)
                } else {
                    let h = off / 2
                    line(CGPoint(x: s.x + nx * h, y: s.y + ny * h), CGPoint(x: e.x + nx * h, y: e.y + ny * h), ink)
                    line(CGPoint(x: s.x - nx * h, y: s.y - ny * h), CGPoint(x: e.x - nx * h, y: e.y - ny * h), ink)
                }
            case 3:
                line(s, e, ink)
                line(CGPoint(x: s.x + nx * off, y: s.y + ny * off), CGPoint(x: e.x + nx * off, y: e.y + ny * off), ink)
                line(CGPoint(x: s.x - nx * off, y: s.y - ny * off), CGPoint(x: e.x - nx * off, y: e.y - ny * off), ink)
            default:
                line(s, e, ink)
            }
        }
        // Labels (pango): element symbol centred on the atom, trailing "H2" to the right.
        let layout = pango_cairo_create_layout(cr)
        defer { g_object_unref(UnsafeMutableRawPointer(layout)) }
        let fd = pango_font_description_from_string("Sans Semi-Bold")
        pango_font_description_set_absolute_size(fd, fontSize * Double(PANGO_SCALE))
        pango_layout_set_font_description(layout, fd)
        pango_font_description_free(fd)
        func textSize(_ t: String) -> (Double, Double) {
            pango_layout_set_text(layout, t, -1)
            var w: Int32 = 0, h: Int32 = 0
            pango_layout_get_pixel_size(layout, &w, &h)
            return (Double(w), Double(h))
        }
        for n in nodes {
            guard let label = n.label else { continue }
            let col = Self.labelColor(n.z, ink: ink, dark: dark)
            let symW = textSize(Elements.symbol(n.z)).0
            let (w, h) = textSize(label)
            let p = P(n.p)
            var x = Double(p.x) - symW / 2
            x = min(max(x, 1), side - w - 1)
            cairo_set_source_rgb(cr, col.r, col.g, col.b)
            cairo_move_to(cr, x, Double(p.y) - h / 2)
            pango_cairo_show_layout(cr, layout)
        }
    }

    static func labelColor(_ z: Int, ink: RGB, dark: Bool) -> RGB {
        switch z {
        case 7: return dark ? (0.35, 0.6, 1.0) : (0.0, 0.35, 0.9)
        case 8: return dark ? (1.0, 0.4, 0.38) : (0.85, 0.12, 0.1)
        case 9, 17: return dark ? (0.3, 0.85, 0.4) : (0.1, 0.6, 0.2)
        case 16: return (0.85, 0.65, 0.05)
        case 35: return (0.6, 0.4, 0.22)
        case 53: return dark ? (0.75, 0.45, 0.95) : (0.55, 0.2, 0.75)
        case 15: return (0.95, 0.5, 0.05)
        default: return ink
        }
    }
}

/// Cached sketches for the fragment palette; thumbnails are small drawing areas painted with the widget's colour.
@MainActor
enum FragmentThumbnails {
    private static var sketches: [String: FragmentSketch] = [:]
    /// Thumbnail ids starting with this name a GroupLibrary entry instead of a fragment.
    static let groupPrefix = "group:"
    private static var areas: [WeakPtr] = []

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

    static func widget(_ id: String, side: Int32 = 30) -> Ptr {
        let a = Gtk.drawingArea { cr, w, h in
            guard let s = sketch(id) else { return }
            draw(s, cr: cr, side: Double(min(w, h)))
        }
        W(a).size(side, side)
        gtk_drawing_area_set_content_width(cast(a), side)
        gtk_drawing_area_set_content_height(cast(a), side)
        areas.append(WeakPtr(a))
        return a
    }

    private static func draw(_ s: FragmentSketch, cr: OpaquePointer, side: Double) {
        let dark = AppTheme.prefersDark
        let ink: FragmentSketch.RGB = dark ? (0.92, 0.92, 0.94) : (0.15, 0.15, 0.17)
        let accent: FragmentSketch.RGB = (0.21, 0.52, 0.89)
        s.draw(cr, side: side, ink: ink, accent: accent, dark: dark)
    }

    /// Redraw every thumbnail (after a light/dark switch).
    static func clear() {
        areas.removeAll { $0.p == nil }
        for a in areas { if let p = a.p { W(p).queueDraw() } }
    }
}

/// A widget pointer that becomes nil when the widget is finalized (GObject weak pointer).
final class WeakPtr {
    var p: Ptr? { storage.pointee }
    init(_ p: Ptr) {
        let storage = UnsafeMutablePointer<gpointer?>.allocate(capacity: 1)
        storage.initialize(to: p)
        self.storage = storage
        g_object_add_weak_pointer(UnsafeMutablePointer(OpaquePointer(p)), storage)
    }
    private let storage: UnsafeMutablePointer<gpointer?>
}
