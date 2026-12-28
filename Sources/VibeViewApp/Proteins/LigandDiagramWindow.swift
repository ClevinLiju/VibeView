import SwiftUI
import AppKit
import UniformTypeIdentifiers
import simd
import MolCore
import MolAnalysis

/// What the diagram window shows. Holds its document's editor weakly: the diagram doesn't keep a closed window's structure.
@MainActor
final class LigandDiagramModel: ObservableObject {
    weak var editor: EditorModel?
    @Published var choices: [(group: Int, label: String)] = []
    @Published var group: Int? { didSet { if group != oldValue { rebuild() } } }
    @Published var waters = false { didSet { if waters != oldValue { rebuild() } } }
    @Published var diagram: LigandDiagram?
    @Published var message = ""
    @Published var selected: Int?
    private var sequence: StructureSequence?
    private var generation = 0

    init(_ e: EditorModel) { editor = e }

    /// The ligand of the selection, else the likeliest.
    static func preferred(_ e: EditorModel, _ s: StructureSequence, _ list: [StructureSequence.Ligand]) -> Int? {
        let near = Set(e.selection.compactMap { $0 < s.residues.atomGroup.count ? s.residues.atomGroup[$0] : nil })
        return (list.first { near.contains($0.group) } ?? list.first)?.group
    }

    func load(group wanted: Int?) {
        guard let e = editor else { return }
        message = "Reading the structure…"
        Task { [weak self, weak e] in
            guard let s = await e?.loadStructureSequence(), let self, let e else { return }
            sequence = s
            let list = LigandDiagram.choices(s, in: e.molecule)
            choices = list.map { l in (l.group, s.residues.label(l.group) + (l.compound.map { "  \($0.prefix(40))" } ?? "")) }
            let pick = wanted ?? Self.preferred(e, s, list)
            if let pick, !choices.contains(where: { $0.group == pick }) { choices.append((pick, s.residues.label(pick))) }
            message = pick == nil ? "The structure has no ligand." : ""
            if pick == group { rebuild() } else { group = pick }
        }
    }

    private func rebuild() {
        selected = nil
        generation += 1
        guard let e = editor, let s = sequence, let group else { diagram = nil; return }
        let m = e.molecule, waters = waters, g = generation
        guard s.atomCount == m.atoms.count else { load(group: nil); return }
        Task { [weak self] in
            let r = await Task.detached(priority: .userInitiated) { Result { try LigandDiagram(m, sequence: s, group: group, waters: waters) } }.value
            guard let self, g == generation else { return }
            switch r {
            case .success(let d): diagram = d; message = d.contacts.isEmpty ? "No contacts within the distances used." : ""
            case .failure(let e): diagram = nil; let t = (e as? LigandDiagram.Refusal)?.description ?? "\(e)"; message = t.prefix(1).uppercased() + t.dropFirst() + "."
            }
        }
    }

    func show(_ node: Int?) {
        selected = node
        guard let node, let d = diagram, let e = editor, let s = sequence, d.atomCount == e.molecule.atoms.count else { return }
        e.focusResidue(atoms: s.residues.atoms[d.nodes[node].group])
    }
}

@MainActor
enum LigandDiagramWindow {
    private static var open: [Int: (window: NSWindow, model: LigandDiagramModel, watch: NSObjectProtocol?)] = [:]

    static func show(_ e: EditorModel, group: Int? = nil) {
        if let o = open[e.uid] { o.model.load(group: group ?? (o.model.diagram?.atomCount == e.molecule.atoms.count ? o.model.group : nil)); o.window.makeKeyAndOrderFront(nil); return }
        let model = LigandDiagramModel(e), id = e.uid
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 680), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Ligand Diagram: \(e.tableName)"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: LigandDiagramView(model: model))
        w.contentMinSize = NSSize(width: 520, height: 420)
        let own = e.viewport.renderer.view.window
        if let f = own?.frame { w.setFrameOrigin(NSPoint(x: f.midX - 390, y: f.midY - 340)) } else { w.center() }
        // Goes with its document's window.
        let watch = own.map { doc in
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: doc, queue: .main) { _ in MainActor.assumeIsolated { close(id: id) } }
        }
        open[id] = (w, model, watch)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated { if let t = open.removeValue(forKey: id)?.watch { NotificationCenter.default.removeObserver(t) } }
        }
        model.load(group: group)
        w.makeKeyAndOrderFront(nil)
    }

    static func close(_ e: EditorModel) { close(id: e.uid) }
    private static func close(id: Int) { open[id]?.window.close() }
}

private extension LigandInteractions.Kind {
    /// Darker colours of the Okabe–Ito palette; every kind also has its own dash pattern.
    var look: (colour: Color, dash: [CGFloat], width: CGFloat) {
        func c(_ h: Int) -> Color { Color(red: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255) }
        switch self {
        case .hydrogenBond: return (c(0x0072B2), [6, 4], 1.8)
        case .saltBridge: return (c(0xD55E00), [2, 3.5], 2.6)
        case .stacking: return (c(0x007A5A), [10, 4], 1.8)
        case .cationPi: return (c(0xB3478A), [10, 3, 2, 3], 1.8)
        case .halogenBond: return (c(0x0E8C99), [4, 2], 2.2)
        case .metal: return (c(0x6B4FA3), [], 1.8)
        case .covalent: return (c(0x222222), [], 2.6)
        case .hydrophobic: return (c(0x8A8F98), [1.5, 4], 1.5)
        }
    }
}

/// The diagram on white paper, on the screen and in exported files.
struct LigandDiagramCanvas: View {
    let diagram: LigandDiagram
    /// Labels moved by hand.
    var moved: [Int: Vec2] = [:]
    var selected: Int?

    func position(_ i: Int) -> Vec2 { moved[i] ?? diagram.nodes[i].position }

    private var kinds: [LigandInteractions.Kind] {
        let used = Set(diagram.drawnContacts.map(\.contact.kind))
        return LigandInteractions.Kind.allCases.filter(used.contains)
    }
    private func columns(_ width: CGFloat) -> Int { max(1, min(kinds.count, Int((width - 24) / 158))) }

    /// What is drawn, in the diagram's frame: the ligand and all labels, with room for the title and the legend.
    var frame: CGRect {
        var r = CGRect(x: 0, y: 0, width: diagram.drawing.size.x * LigandDiagram.scale, height: diagram.drawing.size.y * LigandDiagram.scale)
        for i in diagram.nodes.indices {
            let p = position(i), s = diagram.nodes[i].size
            r = r.union(CGRect(x: p.x - s.x / 2, y: p.y - s.y / 2, width: s.x, height: s.y))
        }
        r = r.insetBy(dx: -18, dy: -18)
        if r.width < 340 { r = r.insetBy(dx: (r.width - 340) / 2, dy: 0) }
        let rows = kinds.isEmpty ? 0 : (kinds.count + columns(r.width) - 1) / columns(r.width)
        return CGRect(x: r.minX, y: r.minY - 26, width: r.width, height: r.height + 26 + (rows > 0 ? CGFloat(rows) * 18 + 8 : 0))
    }

    static func fit(_ f: CGRect, in size: CGSize) -> CGFloat { min(size.width / f.width, size.height / f.height, 1.6) }

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            let f = frame, k = Self.fit(f, in: size)
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.scaleBy(x: k, y: k)
            ctx.translateBy(x: -f.midX, y: -f.midY)
            draw(&ctx, f)
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ f: CGRect) {
        let ink = Color(red: 0.11, green: 0.11, blue: 0.13), pale = Color(red: 0.4, green: 0.42, blue: 0.45)
        let title = Text(diagram.label).font(.system(size: 13, weight: .bold)).foregroundStyle(ink)
            + Text(diagram.compound.map { "   " + ($0.count > 60 ? $0.prefix(59) + "…" : $0) } ?? "").font(.system(size: 11)).foregroundStyle(pale)
        ctx.draw(ctx.resolve(title), in: CGRect(x: f.minX + 12, y: f.minY + 8, width: f.width - 24, height: 16))

        var texts: [(at: CGPoint, text: GraphicsContext.ResolvedText, size: CGSize)] = [], dots: [(CGPoint, Color)] = []
        for c in diagram.drawnContacts {
            let n = position(c.node), half = diagram.nodes[c.node].size / 2, look = c.contact.kind.look
            // From the drawing to the edge of the label.
            let d = c.start - n
            let t = min(1, min(abs(d.x) > 1e-6 ? half.x / abs(d.x) : .infinity, abs(d.y) > 1e-6 ? half.y / abs(d.y) : .infinity))
            let end = n + d * t, len = max(simd_length(end - c.start), 1)
            let single = c.contact.ligandAtoms.count == 1
            let from = c.start + (end - c.start) * (single ? min(10, len / 4) / len : 0)
            var p = Path(); p.move(to: CGPoint(x: from.x, y: from.y)); p.addLine(to: CGPoint(x: end.x, y: end.y))
            ctx.stroke(p, with: .color(look.colour), style: StrokeStyle(lineWidth: look.width + (selected == c.node ? 1 : 0), dash: look.dash))
            if !single { dots.append((CGPoint(x: c.start.x, y: c.start.y), look.colour)) }
            guard c.contact.kind != .hydrophobic else { continue }
            // The distance beside the line's middle, moved along it when another is there.
            let text = ctx.resolve(Text(String(format: "%.1f Å", c.contact.distance)).font(.system(size: 10.5)).foregroundStyle(look.colour))
            let size = text.measure(in: CGSize(width: 200, height: 40))
            func at(_ s: Double) -> CGPoint { let q = from + (end - from) * s; return CGPoint(x: q.x, y: q.y) }
            let free = [0.55, 0.42, 0.68, 0.3, 0.8].first { s in !texts.contains { abs($0.at.x - at(s).x) < size.width + 4 && abs($0.at.y - at(s).y) < 14 } }
            texts.append((at(free ?? 0.55), text, size))
        }
        // The ligand over the lines, at its own size.
        let size = CGSize(width: diagram.drawing.size.x * LigandDiagram.scale, height: diagram.drawing.size.y * LigandDiagram.scale)
        StructureCanvas.render(diagram.drawing, style: DrawingStyle(foreground: ink), in: &ctx, size: size,
                               fixed: (scale: CGFloat(LigandDiagram.scale), center: (diagram.drawing.minPoint + diagram.drawing.maxPoint) / 2))
        for (p, c) in dots { ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(c)) }
        for t in texts {
            ctx.fill(Path(CGRect(x: t.at.x - t.size.width / 2 - 2, y: t.at.y - 7, width: t.size.width + 4, height: 14)), with: .color(.white.opacity(0.88)))
            ctx.draw(t.text, at: t.at)
        }
        for (i, n) in diagram.nodes.enumerated() {
            let p = position(i), box = Path(roundedRect: CGRect(x: p.x - n.size.x / 2, y: p.y - n.size.y / 2, width: n.size.x, height: n.size.y), cornerRadius: 7)
            let (fill, border) = Self.colours(n)
            ctx.fill(box, with: .color(fill))
            ctx.stroke(box, with: .color(selected == i ? .accentColor : border), lineWidth: selected == i ? 2.4 : 1.2)
            ctx.draw(Text(n.label).font(.system(size: 12.5)).foregroundStyle(ink), at: CGPoint(x: p.x, y: p.y))
        }
        let cols = columns(f.width), rows = kinds.isEmpty ? 0 : (kinds.count + cols - 1) / cols
        for (i, k) in kinds.enumerated() {
            let x = f.minX + 14 + CGFloat(i % cols) * 158, y = f.maxY - CGFloat(rows - i / cols) * 18 + 4
            var p = Path(); p.move(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x + 26, y: y))
            ctx.stroke(p, with: .color(k.look.colour), style: StrokeStyle(lineWidth: k.look.width, dash: k.look.dash))
            ctx.draw(Text(LigandDiagram.title(k)).font(.system(size: 11)).foregroundStyle(pale), at: CGPoint(x: x + 32, y: y), anchor: .leading)
        }
    }

    /// By the residue's character: acidic, basic, polar, apolar.
    static func colours(_ n: LigandDiagram.Node) -> (Color, Color) {
        func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
        switch n.kind {
        case .metal: return (c(0.91, 0.89, 0.96), c(0.42, 0.31, 0.64))
        case .water: return (c(0.89, 0.95, 0.98), c(0.36, 0.61, 0.84))
        case .molecule, .residue:
            switch n.name.uppercased() {
            case "ASP", "GLU": return (c(0.98, 0.89, 0.86), c(0.77, 0.34, 0.17))
            case "ARG", "LYS", "HIS": return (c(0.86, 0.91, 0.97), c(0.23, 0.43, 0.66))
            case "SER", "THR", "ASN", "GLN", "TYR", "CYS": return (c(0.90, 0.95, 0.94), c(0.30, 0.55, 0.53))
            case "GLY", "ALA", "VAL", "LEU", "ILE", "MET", "PHE", "TRP", "PRO": return (c(0.96, 0.95, 0.87), c(0.65, 0.60, 0.31))
            default: return (c(0.94, 0.94, 0.95), c(0.54, 0.56, 0.60))
            }
        }
    }
}

struct LigandDiagramView: View {
    @ObservedObject var model: LigandDiagramModel
    @State private var moved: [Int: Vec2] = [:]
    @State private var dragging: (node: Int, from: Vec2)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Ligand", selection: $model.group) { ForEach(model.choices, id: \.group) { Text($0.label).tag(Int?.some($0.group)) } }
                    .frame(maxWidth: 360).disabled(model.choices.isEmpty)
                Toggle("Waters", isOn: $model.waters).help("Also show the waters the ligand touches")
                Spacer(minLength: 0)
                Button("Tidy") { moved = [:] }.disabled(moved.isEmpty).help("Put the labels back where they were")
                Menu("Export") {
                    Button("Picture (PNG)…") { export(.png) }
                    Button("Vector Picture (PDF)…") { export(.pdf) }
                    Button("Contacts (CSV)…") { export(.commaSeparatedText) }
                }
                .fixedSize().disabled(model.diagram == nil)
            }
            .padding(10)
            Divider()
            if let d = model.diagram {
                VSplitView {
                    diagram(d).frame(minHeight: 220)
                    table(d).frame(minHeight: 80, idealHeight: 180)
                }
            } else {
                Text(model.message).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: model.diagram?.group) { _, _ in moved = [:] }
        .onChange(of: model.waters) { _, _ in moved = [:] }
    }

    private func diagram(_ d: LigandDiagram) -> some View {
        GeometryReader { geo in
            let canvas = LigandDiagramCanvas(diagram: d, moved: moved, selected: model.selected)
            let f = canvas.frame, k = LigandDiagramCanvas.fit(f, in: geo.size)
            let inside = { (p: CGPoint) in Vec2(Double((p.x - geo.size.width / 2) / k + f.midX), Double((p.y - geo.size.height / 2) / k + f.midY)) }
            let node = { (p: CGPoint) -> Int? in
                let q = inside(p)
                return d.nodes.indices.reversed().first { i in let c = canvas.position(i), h = d.nodes[i].size / 2; return abs(q.x - c.x) <= h.x && abs(q.y - c.y) <= h.y }
            }
            canvas.contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { v in model.show(node(v.location)) })
                .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { v in
                    if dragging == nil, let i = node(v.startLocation) { dragging = (i, canvas.position(i)) }
                    // Kept inside the paper, so the picture doesn't shrink while a label is dragged.
                    guard let g = dragging else { return }
                    let half = d.nodes[g.node].size / 2 + Vec2(18, 18)
                    var p = g.from + Vec2(Double(v.translation.width / k), Double(v.translation.height / k))
                    p.x = min(max(p.x, f.minX + half.x), f.maxX - half.x); p.y = min(max(p.y, f.minY + half.y + 26), f.maxY - half.y - 20)
                    moved[g.node] = p
                }.onEnded { _ in dragging = nil })
        }
        .accessibilityElement()
        .accessibilityLabel("Diagram of \(d.label) with \(d.nodes.count) neighbours; the table below lists the contacts")
        .help("Click a residue to see it in 3D; drag its label to move it")
        .overlay(alignment: .bottom) { if !model.message.isEmpty { Text(model.message).foregroundStyle(.gray).padding(8) } }
    }

    private struct Row: Identifiable { var id: Int; var c: LigandDiagram.Contact; var residue: String }

    private func table(_ d: LigandDiagram) -> some View {
        let rows = d.contacts.enumerated().map { Row(id: $0.offset, c: $0.element, residue: d.nodes[$0.element.node].label) }
        func names(_ n: [String]) -> String { n.count > 4 ? "ring (\(n[0])…)" : n.joined(separator: ", ") }
        return Table(rows, selection: Binding(get: { model.selected.flatMap { n in rows.first { $0.c.node == n }?.id } },
                                              set: { id in if let id { model.show(rows[id].c.node) } })) {
            TableColumn("Interaction") { Text(LigandDiagram.title($0.c.contact.kind)) }.width(min: 110, ideal: 140)
            TableColumn("Residue") { Text($0.residue) }.width(min: 70, ideal: 90)
            TableColumn("Residue atoms") { Text(names($0.c.partnerNames)) }
            TableColumn("Ligand atoms") { Text(names($0.c.ligandNames)) }
            TableColumn("Å") { Text(String(format: "%.2f", $0.c.contact.distance)).monospacedDigit() }.width(44)
            TableColumn("Angle") { Text($0.c.contact.angle.map { String(format: "%.0f°", $0) } ?? "") }.width(50)
            TableColumn("") { Text(LigandDiagram.role($0.c.contact)).foregroundStyle(.secondary) }
        }
        .help("Distances and angles follow the default criteria of PLIP 3 (Salentin et al., Nucleic Acids Res. 2015, 43, W443)")
    }

    private func export(_ type: UTType) {
        guard let d = model.diagram, let e = model.editor else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [type]
        p.nameFieldStringValue = "\(e.tableName)_\(d.label.replacingOccurrences(of: " ", with: "_")).\(type.preferredFilenameExtension ?? "csv")"
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            if type == .commaSeparatedText { try d.csv.write(to: u, atomically: true, encoding: .utf8) } else {
                let canvas = LigandDiagramCanvas(diagram: d, moved: moved)
                try PictureExport.write(canvas, size: canvas.frame.size, type: type, to: u)
            }
            e.statusMessage = "Saved \(u.lastPathComponent)"
        } catch { NSAlert(error: error).runModal() }
    }
}

/// A SwiftUI drawing as a PNG (4 pixels per point) or a vector PDF, on white.
@MainActor enum PictureExport {
    static func png(_ view: some View, size: CGSize) -> Data? {
        let r = renderer(view, size)
        r.scale = 4
        return r.cgImage.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
    private static func renderer(_ view: some View, _ size: CGSize) -> ImageRenderer<some View> {
        ImageRenderer(content: view.frame(width: size.width, height: size.height).background(Color.white).environment(\.colorScheme, .light))
    }
    static func write(_ view: some View, size: CGSize, type: UTType, to url: URL) throws {
        if type == .png {
            guard let data = png(view, size: size) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
            return
        }
        let out = NSMutableData()
        var box = CGRect(origin: .zero, size: size), done = false
        renderer(view, size).render { _, draw in
            guard let consumer = CGDataConsumer(data: out), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil); draw(ctx); ctx.endPDFPage(); ctx.closePDF()
            done = true
        }
        guard done, out.length > 0 else { throw CocoaError(.fileWriteUnknown) }
        try (out as Data).write(to: url, options: .atomic)
    }
}
