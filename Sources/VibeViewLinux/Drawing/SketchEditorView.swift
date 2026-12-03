// The 2D molecular editor (2D panel ▸ Edit): tool palette, a Cairo drawing surface driven by the shared Sketch2D
// model (MolCore), the sketch's live SMILES and "Render 3D". Linux port of VibeViewApp/Drawing/SketchCanvas.swift and
// the SketchEditor view in DrawingPanel.swift.
import Foundation
import CGtk
import CCairo
import MolCore

@MainActor
final class SketchEditorView {
    let root: Ptr
    private weak var panel: DrawingPanel?
    private let model: DrawingPanelModel
    private var canvas: Ptr!
    private var hint: Ptr!
    private var smilesLabel: Ptr!
    private var copyButton: Ptr!
    private var toolButtons: [(Sketch2D.Tool, Ptr)] = []
    private var undoButton: Ptr!, redoButton: Ptr!, cleanButton: Ptr!, clearButton: Ptr!
    private var renderButton: Ptr!, loadButton: Ptr!, copyMenu: Ptr!
    private var syncingTools = false
    /// Points per bond length.
    let scale = 32.0
    private var dragStart: (Double, Double)?
    private var dragNow: (Double, Double)?

    static let elements: [(String, Int)] = [("C", 6), ("N", 7), ("O", 8), ("S", 16), ("F", 9), ("Cl", 17), ("Br", 35), ("P", 15)]

    init(panel: DrawingPanel) {
        self.panel = panel
        model = panel.model
        root = Gtk.vbox(8)
        build()
    }

    private func build() {
        // Tools (one radio group with the element buttons).
        let tools: [(Sketch2D.Tool, SketchIcons.Kind, String)] = [
            (.draw, .draw, "Draw: click to add atoms and bonds, drag between atoms to bond them, click a bond to change its order"),
            (.chain, .chain, "Chain: drag to draw a zig-zag carbon chain"),
            (.bond(.double), .double, "Double bond: click a bond, or grow from an atom"),
            (.bond(.triple), .triple, "Triple bond"),
            (.ring(6, aromatic: true), .benzene, "Benzene ring: click space, an atom (spiro) or a bond (fused)"),
            (.ring(6, aromatic: false), .ring(6), "Cyclohexane ring"),
            (.ring(5, aromatic: false), .ring(5), "Cyclopentane ring"),
            (.charge(1), .plus, "Add a positive charge to an atom"),
            (.charge(-1), .minus, "Add a negative charge to an atom"),
            (.erase, .erase, "Erase: click an atom or bond"),
        ]
        var group: Ptr?
        func radio(_ t: Sketch2D.Tool, child: Ptr, tooltip: String, onSelect: @escaping () -> Void = {}) -> Ptr {
            let b = Gtk.toggle("", active: model.sketch.tool == t) { [weak self] on in
                guard let self, on, !self.syncingTools else { return }
                onSelect()
                self.model.sketch.tool = t
            }
            gtk_button_set_child(cast(b), cast(child))
            W(b).tooltip(tooltip).css("flat")
            if let g = group { gtk_toggle_button_set_group(cast(b), cast(g)) } else { group = b }
            toolButtons.append((t, b))
            return b
        }
        let row1 = Gtk.hbox(2)
        for (k, (t, kind, tip)) in tools.enumerated() {
            if k == 4 || k == 7 { Gtk.append(row1, Gtk.separator(true)) }
            let icon = Gtk.drawingArea { [weak self] cr, w, h in
                guard let self else { return }
                SketchIcons.draw(kind, cr: cr, width: Double(w), height: Double(h), color: ChartColors.foreground(self.root))
            }
            W(icon).size(18, 18)
            Gtk.append(row1, radio(t, child: icon, tooltip: tip))
        }
        let row2 = Gtk.hbox(2)
        for (sym, z) in Self.elements {
            let l = Gtk.label(sym, xalign: 0.5)
            W(l).size(18, -1).css("heading")
            Gtk.append(row2, radio(.element(z), child: l, tooltip: "\(sym): click an atom to change it, or click space to place one") { [weak self] in
                self?.model.sketch.drawElement = 6
            })
        }
        let spacer = Gtk.hbox(0); W(spacer).hexpand()
        Gtk.append(row2, spacer)
        undoButton = Gtk.button("", icon: "edit-undo-symbolic", flat: true) { [weak self] in self?.model.sketch.undo() }
        W(undoButton).tooltip("Undo (in the sketch)")
        redoButton = Gtk.button("", icon: "edit-redo-symbolic", flat: true) { [weak self] in self?.model.sketch.redo() }
        W(redoButton).tooltip("Redo (in the sketch)")
        cleanButton = Gtk.button("", icon: "view-refresh-symbolic", flat: true) { [weak self] in self?.model.sketch.clean() }
        W(cleanButton).tooltip("Clean up the layout")
        clearButton = Gtk.button("", icon: "user-trash-symbolic", flat: true) { [weak self] in self?.model.sketch.clear() }
        W(clearButton).tooltip("Clear the sketch")
        for b in [undoButton!, redoButton!, cleanButton!, clearButton!] { Gtk.append(row2, b) }

        // Canvas
        canvas = Gtk.drawingArea { [weak self] cr, w, h in self?.draw(cr, Double(w), Double(h)) }
        W(canvas).hexpand().vexpand().focusable(true)
        installInput()
        hint = Gtk.label("Click to place a carbon, click an atom to grow a chain, drag between atoms to bond them. Pick a ring or an element above.",
                         xalign: 0.5, wrap: true, css: "dim-label")
        W(hint).margin(28).valign(GTK_ALIGN_CENTER)
        gtk_widget_set_can_target(cast(hint), 0)
        let card = Gtk.frame(nil, Gtk.overlay(canvas, [hint]))
        W(card).vexpand().size(-1, 260)

        smilesLabel = Gtk.label("—", selectable: true, css: "vv-caption")
        W(smilesLabel).hexpand().css("monospace")
        Gtk.ellipsize(smilesLabel, PANGO_ELLIPSIZE_MIDDLE)
        copyButton = Gtk.button("", icon: "edit-copy-symbolic", flat: true) { [weak self] in
            guard let self, let s = self.model.sketch.smiles else { return }
            Clipboard.setText(self.root, s)
            self.panel?.editor.statusMessage = "Copied SMILES"
        }
        W(copyButton).tooltip("Copy SMILES")

        renderButton = DrawingPanel.splitButton("Render 3D", icon: "view-3d-symbolic",
                                                tooltip: "Build a 3D structure from the drawing (hydrogens added, UFF cleanup) and show it in the 3D view",
                                                menu: DrawingPanel.buildMenu(prefix: "draw2d.render")) { [weak self] in self?.panel?.renderSketch(.replace) }
        loadButton = Gtk.button("Load Structure") { [weak self] in self?.loadStructure() }
        W(loadButton).tooltip("Replace the sketch with the 2D drawing of the 3D structure")
        let m = Menu()
        m.item("Copy ChemDraw (CDXML)", "draw2d.sketch-copy-cdxml")
        m.item("Copy Molfile (2D)", "draw2d.sketch-copy-mol")
        m.item("Copy Image (PNG)", "draw2d.sketch-copy-image")
        copyMenu = Gtk.menuButton(nil, icon: "send-to-symbolic", menu: m.menu)
        W(copyMenu).tooltip("Copy the sketch")
        let spacer2 = Gtk.hbox(0); W(spacer2).hexpand()

        for w in [row1, row2, card, Gtk.hbox(6, [smilesLabel, copyButton]), Gtk.hbox(8, [renderButton, spacer2, loadButton, copyMenu])] {
            Gtk.append(root, w)
        }
    }

    func loadStructure() {
        guard let e = panel?.editor, !e.molecule.atoms.isEmpty else { return }
        model.sketch.load(Depictor.depict(e.molecule))
    }

    func refresh() {
        let s = model.sketch
        syncingTools = true
        for (t, b) in toolButtons where Gtk.isToggled(b) != (t == s.tool) { Gtk.setToggle(b, t == s.tool) }
        syncingTools = false
        W(undoButton).sensitive(s.canUndo)
        W(redoButton).sensitive(s.canRedo)
        W(cleanButton).sensitive(!s.isEmpty)
        W(clearButton).sensitive(!s.isEmpty)
        W(renderButton).sensitive(!s.isEmpty)
        W(copyMenu).sensitive(!s.isEmpty)
        W(copyButton).sensitive(!s.isEmpty)
        W(loadButton).sensitive(panel?.editor.molecule.atoms.isEmpty == false)
        W(hint).visible(s.isEmpty)
        Gtk.setLabel(smilesLabel, s.smiles ?? "—")
        W(canvas).queueDraw()
    }

    // MARK: Coordinates

    private var size: (Double, Double) { (Double(W(canvas).width), Double(W(canvas).height)) }

    private func toView(_ v: Vec2) -> (Double, Double) {
        let (w, h) = size
        return (w / 2 + v.x * scale, h / 2 - v.y * scale)
    }

    private func toModel(_ x: Double, _ y: Double) -> Vec2 {
        let (w, h) = size
        return Vec2((x - w / 2) / scale, (h / 2 - y) / scale)
    }

    // MARK: Input

    private func installInput() {
        let drag = raw(gtk_gesture_drag_new())!
        gtk_gesture_single_set_button(cast(drag), 1)
        Signal.xy(drag, "drag-begin") { [weak self] x, y in
            guard let self else { return }
            W(self.canvas).grabFocus()
            self.dragStart = (x, y); self.dragNow = (x, y)
        }
        Signal.xy(drag, "drag-update") { [weak self] dx, dy in
            guard let self, let s = self.dragStart else { return }
            self.dragNow = (s.0 + dx, s.1 + dy)
            if case .chain = self.model.sketch.tool { self.model.sketch.previewChain(from: self.toModel(s.0, s.1), to: self.toModel(s.0 + dx, s.1 + dy)) }
            W(self.canvas).queueDraw()
        }
        Signal.xy(drag, "drag-end") { [weak self] dx, dy in
            guard let self, let s = self.dragStart else { return }
            self.dragStart = nil; self.dragNow = nil
            let a = self.toModel(s.0, s.1), b = self.toModel(s.0 + dx, s.1 + dy)
            if hypot(dx, dy) < 5 { self.model.sketch.click(at: a) } else { self.model.sketch.drag(from: a, to: b) }
        }
        W(canvas).addController(drag)
        let motion = raw(gtk_event_controller_motion_new())!
        Signal.xy(motion, "motion") { [weak self] x, y in
            guard let self, self.dragStart == nil else { return }
            let h = self.model.sketch.hitTest(self.toModel(x, y))
            if h != self.model.sketch.hover { self.model.sketch.hover = h }
        }
        Signal.void(motion, "leave") { [weak self] in
            guard let self, self.model.sketch.hover != .none else { return }
            self.model.sketch.hover = .none
        }
        W(canvas).addController(motion)
        // Ctrl+Z / Ctrl+Shift+Z undo in the sketch while the canvas has the focus.
        let key = raw(gtk_event_controller_key_new())!
        gtk_event_controller_set_propagation_phase(cast(key), GTK_PHASE_CAPTURE)
        Signal.key(key, "key-pressed") { [weak self] kv, _, state in
            guard let self else { return false }
            let ctrl = state & UInt32(GDK_CONTROL_MASK.rawValue) != 0, shift = state & UInt32(GDK_SHIFT_MASK.rawValue) != 0
            if ctrl && (kv == UInt32(GDK_KEY_z) || kv == UInt32(GDK_KEY_Z)) {
                if shift { self.model.sketch.redo() } else { self.model.sketch.undo() }
                return true
            }
            if kv == UInt32(GDK_KEY_Escape) { self.model.sketch.tool = .draw; return true }
            return false
        }
        W(canvas).addController(key)
    }

    // MARK: Drawing

    private func draw(_ cr: OpaquePointer, _ w: Double, _ h: Double) {
        guard let panel else { return }
        let c = ChartCanvas(cr: cr)
        c.color(panel.paper); c.rect(0, 0, w, h)
        let s = model.sketch
        let accent = ChartColors.accent(root)
        // hover highlight under the drawing
        if case .atom(let i) = s.hover, s.points.indices.contains(i) {
            let p = toView(s.points[i])
            c.color(accent.alpha(0.25)); c.circle(p.0, p.1, 11)
        } else if case .bond(let k) = s.hover, s.molecule.bonds.indices.contains(k) {
            let b = s.molecule.bonds[k]
            let p = toView(s.points[b.a]), q = toView(s.points[b.b])
            c.color(accent.alpha(0.3))
            cairo_set_line_width(cr, 9); cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
            cairo_move_to(cr, p.0, p.1); cairo_line_to(cr, q.0, q.1); cairo_stroke(cr)
        }
        if !s.isEmpty {
            StructureCairo.render(StructureDrawing(s.depiction), style: panel.style, cr: cr, width: w, height: h, fixed: (scale, .zero))
        }
        // drag previews
        c.color(accent)
        cairo_set_line_width(cr, 1.5)
        var dash = [4.0, 3.0]
        cairo_set_dash(cr, &dash, 2, 0)
        if !s.chainPreview.isEmpty {
            let f = toView(s.chainPreview[0])
            cairo_move_to(cr, f.0, f.1)
            for q in s.chainPreview.dropFirst() { let p = toView(q); cairo_line_to(cr, p.0, p.1) }
            cairo_stroke(cr)
        } else if let a = dragStart, let b = dragNow, hypot(b.0 - a.0, b.1 - a.1) > 4 {
            cairo_move_to(cr, a.0, a.1); cairo_line_to(cr, b.0, b.1); cairo_stroke(cr)
        }
        cairo_set_dash(cr, nil, 0, 0)
    }
}

/// Small monochrome tool symbols drawn with Cairo (no matching freedesktop icons).
enum SketchIcons {
    enum Kind { case draw, chain, double, triple, benzene, ring(Int), plus, minus, erase }

    static func polygon(_ cr: OpaquePointer, sides n: Int, cx: Double, cy: Double, r: Double, lineWidth: Double) {
        cairo_set_line_width(cr, lineWidth)
        cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND)
        for k in 0...n {
            let a = -Double.pi / 2 + Double(k) * 2 * .pi / Double(n)
            let x = cx + r * cos(a), y = cy + r * sin(a)
            if k == 0 { cairo_move_to(cr, x, y) } else { cairo_line_to(cr, x, y) }
        }
        cairo_close_path(cr)
        cairo_stroke(cr)
    }

    static func draw(_ kind: Kind, cr: OpaquePointer, width w: Double, height h: Double, color: ChartRGB) {
        cairo_set_source_rgba(cr, color.r, color.g, color.b, color.a)
        cairo_set_line_width(cr, 1.4)
        cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
        let cx = w / 2, cy = h / 2, r = min(w, h) / 2 - 1.5
        func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) { cairo_move_to(cr, x0, y0); cairo_line_to(cr, x1, y1) }
        switch kind {
        case .draw:
            // a single bond with an atom dot: "draw atoms and bonds"
            line(cx - r * 0.8, cy + r * 0.5, cx, cy - r * 0.5); line(cx, cy - r * 0.5, cx + r * 0.8, cy + r * 0.5); cairo_stroke(cr)
        case .chain:
            cairo_move_to(cr, cx - r, cy + r * 0.4)
            for k in 1...4 { cairo_line_to(cr, cx - r + Double(k) * r / 2, k % 2 == 1 ? cy - r * 0.4 : cy + r * 0.4) }
            cairo_stroke(cr)
        case .double:
            line(cx - r, cy - 2.5, cx + r, cy - 2.5); line(cx - r, cy + 2.5, cx + r, cy + 2.5); cairo_stroke(cr)
        case .triple:
            for dy in [-4.0, 0, 4] { line(cx - r, cy + dy, cx + r, cy + dy) }
            cairo_stroke(cr)
        case .benzene:
            polygon(cr, sides: 6, cx: cx, cy: cy, r: r, lineWidth: 1.4)
            for k in stride(from: 0, to: 6, by: 2) {
                let a0 = -Double.pi / 2 + Double(k) * .pi / 3, a1 = a0 + .pi / 3
                let ri = r * 0.62
                line(cx + ri * cos(a0), cy + ri * sin(a0), cx + ri * cos(a1), cy + ri * sin(a1))
            }
            cairo_stroke(cr)
        case .ring(let n):
            polygon(cr, sides: n, cx: cx, cy: cy, r: r, lineWidth: 1.4)
        case .plus, .minus:
            cairo_new_sub_path(cr); cairo_arc(cr, cx, cy, r, 0, 2 * .pi); cairo_stroke(cr)
            line(cx - r * 0.5, cy, cx + r * 0.5, cy)
            if case .plus = kind { line(cx, cy - r * 0.5, cx, cy + r * 0.5) }
            cairo_stroke(cr)
        case .erase:
            // an eraser block, tilted
            cairo_save(cr)
            cairo_translate(cr, cx, cy); cairo_rotate(cr, -.pi / 4)
            cairo_rectangle(cr, -r * 0.9, -r * 0.45, r * 1.8, r * 0.9); cairo_stroke(cr)
            line(-r * 0.15, -r * 0.45, -r * 0.15, r * 0.45); cairo_stroke(cr)
            cairo_restore(cr)
        }
    }
}
