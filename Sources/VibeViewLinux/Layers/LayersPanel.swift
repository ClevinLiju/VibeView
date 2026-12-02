// Floating Layers card over the 3-D view (bottom right): the structure plus its overlaid layers, with opacity,
// colour, visibility, alignment and RMSD. GTK port of VibeViewApp/Layers/LayersPanel.swift.
import Foundation
import CGtk
import CCairo
import MolCore
import MolRender

@MainActor
final class LayersPanel {
    let root: Ptr
    private weak var editor: EditorModel?
    private weak var window: MainWindow?
    private let referenceName: Ptr
    private let referenceSlider: OpacityRow
    private let hint: Ptr
    private let list: Ptr
    private let scroller: Ptr
    private let footer: Ptr
    private let alignOn: Segmented
    private let addButton: Ptr
    private var rows: [UUID: LayerRow] = [:]
    private var rowOrder: [UUID] = []

    init(editor: EditorModel, window: MainWindow) {
        self.editor = editor
        self.window = window
        let title = Gtk.hbox(6, [Gtk.image("view-dual-symbolic"), Gtk.label("Layers", css: "vv-heading")])
        W(title).hexpand()
        addButton = Gtk.button("", icon: "list-add-symbolic", flat: true) { }
        W(addButton).tooltip("Add layers")
        let close = Gtk.button("", icon: "window-close-symbolic", flat: true) { [weak editor] in editor?.showLayers = false }
        W(close).tooltip("Hide the layers panel (layers stay visible)").css("circular")
        let head = Gtk.hbox(4, [title, addButton, close])

        referenceName = Gtk.label("Structure")
        Gtk.ellipsize(referenceName, PANGO_ELLIPSIZE_MIDDLE)
        W(referenceName).hexpand()
        let refCaption = Gtk.label("reference", css: "vv-caption")
        let refHead = Gtk.hbox(6, [Gtk.image("applications-science-symbolic"), referenceName, refCaption])
        referenceSlider = OpacityRow(value: editor.referenceOpacity) { [weak editor] v in editor?.referenceOpacity = v }
        W(referenceSlider.root).tooltip("Opacity of the structure, so layers underneath show through")
        let reference = Gtk.vbox(2, [refHead, referenceSlider.root])

        hint = Gtk.label("Drop structure files here, or use + to add files, a snapshot of this structure, optimisation frames or another window's structure. Layers are aligned on the structure and their RMSD is shown.",
                         wrap: true, css: "vv-caption")
        gtk_label_set_max_width_chars(cast(hint), 40)

        list = Gtk.vbox(6)
        scroller = Gtk.scrolled(list, hpolicy: GTK_POLICY_NEVER)
        gtk_scrolled_window_set_propagate_natural_height(cast(scroller), 1)
        gtk_scrolled_window_set_max_content_height(cast(scroller), 270)

        alignOn = Segmented(["Heavy atoms", "All atoms"], selected: editor.layerAlignAtoms == .heavy ? 0 : 1) { [weak editor] i in
            guard let e = editor else { return }
            e.layerAlignAtoms = i == 0 ? .heavy : .all
            if e.layers.contains(where: { $0.fit != nil }) { e.alignAllLayers() }
        }
        W(alignOn.root).tooltip("Atoms used for the fit and the RMSD (hydrogens follow the fit either way)")
        let alignAll = Gtk.button("Align All") { [weak editor] in editor?.alignAllLayers() }
        W(alignAll).tooltip("Superpose every layer on the structure (Kabsch fit) and report the RMSD")
        footer = Gtk.vbox(6, [Gtk.separator(), Gtk.hbox(8, [alignOn.root, alignAll])])

        root = Gtk.vbox(8, [head, reference, hint, scroller, footer])
        W(root).css("vv-card").css("vv-layers-card").size(330, -1).halign(GTK_ALIGN_END).valign(GTK_ALIGN_END).margin(10)

        Signal.void(addButton, "clicked") { [weak self] in
            guard let self, let e = self.editor else { return }
            Gtk.transientPopover(self.addMenu(e), parent: self.addButton)
        }
        editor.observe([.layers, .molecule, .result, .frame]) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func refresh() {
        guard let e = editor else { return }
        W(root).visible(e.showLayers)
        guard e.showLayers else { return }
        let t = e.molecule.title
        Gtk.setLabel(referenceName, t.isEmpty || t == "Untitled" ? "Structure" : t)
        referenceSlider.set(e.referenceOpacity)
        W(referenceSlider.root).sensitive(!e.layers.isEmpty)
        W(hint).visible(e.layers.isEmpty)
        W(scroller).visible(!e.layers.isEmpty)
        W(footer).visible(!e.layers.isEmpty)
        alignOn.select(e.layerAlignAtoms == .heavy ? 0 : 1)
        let ids = e.layers.map(\.id)
        if ids != rowOrder {
            // Keep the rows that stay alive while the box is emptied (removing a child drops the box's reference).
            let old = Array(rows.values)
            for r in old { g_object_ref(UnsafeMutableRawPointer(r.root)) }
            defer { for r in old { g_object_unref(UnsafeMutableRawPointer(r.root)) } }
            Gtk.clear(list)
            var kept: [UUID: LayerRow] = [:]
            for l in e.layers {
                let row = rows[l.id] ?? LayerRow(editor: e, id: l.id)
                kept[l.id] = row
                Gtk.append(list, row.root)
            }
            rows = kept
            rowOrder = ids
        }
        for l in e.layers { rows[l.id]?.update(l) }
    }

    /// The + menu: files, a snapshot, optimisation frames, other windows' structures, remove all.
    private func addMenu(_ e: EditorModel) -> Ptr {
        let box = Gtk.vbox(2)
        W(box).margin(4)
        func item(_ t: String, _ f: @escaping () -> Void) {
            let b = Gtk.button(t, flat: true) { if let p = gtk_widget_get_ancestor(cast(box), gtk_popover_get_type()) { Gtk.popdown(raw(p)!) }; f() }
            gtk_widget_set_halign(cast(b), GTK_ALIGN_FILL)
            if let l = gtk_button_get_child(cast(b)) { gtk_label_set_xalign(OpaquePointer(l), 0) }
            Gtk.append(box, b)
        }
        item("Add File…") { [weak e] in e?.chooseLayerFiles() }
        item("Add Snapshot of Structure") { [weak e] in e?.addSnapshotLayer() }
        if let n = e.result?.steps.count, n > 1 {
            item("Add First Frame") { [weak e] in e?.addFrameLayers([0]) }
            item("Add First and Last Frames") { [weak e] in e?.addFrameLayers([0, n - 1]) }
        }
        let others = MainWindow.windows.filter { $0.editor !== e && !$0.editor.displayedMolecule.atoms.isEmpty }
        if !others.isEmpty {
            Gtk.append(box, Gtk.separator())
            for w in others {
                let name = LayersPanel.windowName(w.editor)
                item("From Window “\(name)”") { [weak e, weak w] in
                    guard let e, let w else { return }
                    e.addLayer(fromWindowOf: w.editor, name: name)
                }
            }
        }
        if !e.layers.isEmpty {
            Gtk.append(box, Gtk.separator())
            item("Remove All Layers") { [weak e] in e?.clearLayers() }
        }
        return box
    }

    static func windowName(_ e: EditorModel) -> String {
        e.fileURL?.deletingPathExtension().lastPathComponent ?? (e.molecule.title.isEmpty ? "Untitled" : e.molecule.title)
    }
}

/// Opacity slider with its percentage.
@MainActor
final class OpacityRow {
    let root: Ptr
    private let scale: Ptr
    private let value: Ptr
    private var updating = false
    init(value v: Double, _ changed: @escaping (Double) -> Void) {
        value = Gtk.label("", css: "vv-caption")
        W(value).size(38, -1)
        gtk_label_set_xalign(cast(value), 1)
        weak var me: OpacityRow?
        scale = Gtk.scale(v, 0.05, 1, step: 0.01) { x in
            guard let me, !me.updating else { return }
            me.showValue(x)
            changed(x)
        }
        root = Gtk.hbox(6, [Gtk.image("display-brightness-symbolic", pixelSize: 12), scale, value])
        me = self
        showValue(v)
    }
    func set(_ v: Double) {
        guard abs(gtk_range_get_value(cast(scale)) - v) > 1e-6 else { return }
        updating = true
        Gtk.setScale(scale, v)
        updating = false
        showValue(v)
    }
    private func showValue(_ v: Double) { Gtk.setLabel(value, "\(Int((v * 100).rounded()))%") }
}

/// One layer: tint swatch, name, visibility, actions, opacity, RMSD.
@MainActor
final class LayerRow {
    let root: Ptr
    let id: UUID
    private weak var editor: EditorModel?
    private var tint: RGBA?
    private let swatch: Ptr
    private let swatchButton: Ptr
    private let name: Ptr
    private let eye: Ptr
    private let opacity: OpacityRow
    private let fit: Ptr

    init(editor: EditorModel, id: UUID) {
        self.editor = editor
        self.id = id
        weak var me: LayerRow?
        swatch = Gtk.drawingArea { cr, w, h in
            let r = Double(min(w, h)) / 2 - 1.5
            cairo_arc(cr, Double(w) / 2, Double(h) / 2, r, 0, 2 * .pi)
            if let t = me?.tint {
                cairo_set_source_rgb(cr, t.r, t.g, t.b)
                cairo_fill(cr)
            } else {
                // Element colours: a split C/O/N disc.
                let parts: [(Double, Double, Double)] = [(0.55, 0.55, 0.55), (0.9, 0.2, 0.2), (0.25, 0.4, 0.95)]
                for (k, c) in parts.enumerated() {
                    cairo_new_path(cr)
                    cairo_move_to(cr, Double(w) / 2, Double(h) / 2)
                    cairo_arc(cr, Double(w) / 2, Double(h) / 2, r, Double(k) * 2 * .pi / 3, Double(k + 1) * 2 * .pi / 3)
                    cairo_close_path(cr)
                    cairo_set_source_rgb(cr, c.0, c.1, c.2)
                    cairo_fill(cr)
                }
            }
        }
        W(swatch).size(14, 14)
        swatchButton = Gtk.menuButton(nil)
        gtk_menu_button_set_child(cast(swatchButton), cast(swatch))
        gtk_menu_button_set_has_frame(cast(swatchButton), 0)
        W(swatchButton).tooltip("Layer colour: a single tint or element colours")
        name = Gtk.label("")
        Gtk.ellipsize(name, PANGO_ELLIPSIZE_MIDDLE)
        W(name).hexpand()
        eye = Gtk.button("", icon: "view-reveal-symbolic", flat: true) {
            guard let me, let e = me.editor, let i = e.layerIndex(me.id) else { return }
            e.layers[i].visible.toggle()
        }
        let more = Gtk.menuButton(nil, icon: "view-more-symbolic")
        gtk_menu_button_set_has_frame(cast(more), 0)
        W(more).tooltip("Align, reset, use as structure, remove")
        opacity = OpacityRow(value: 0.55) { v in
            guard let me, let e = me.editor, let i = e.layerIndex(me.id) else { return }
            e.layers[i].opacity = v
        }
        fit = Gtk.label("", wrap: true, selectable: true, css: "vv-caption")
        gtk_label_set_max_width_chars(cast(fit), 40)
        let head = Gtk.hbox(4, [swatchButton, name, eye, more])
        root = Gtk.vbox(2, [head, opacity.root, fit])
        W(root).css("vv-layer-row")
        me = self

        // Colour popover: palette tints and element colours.
        let colors = Gtk.hbox(4)
        var colorPop: Ptr!
        for c in LayerPalette.colors {
            let dot = Gtk.drawingArea { cr, w, h in
                cairo_arc(cr, Double(w) / 2, Double(h) / 2, Double(min(w, h)) / 2 - 1, 0, 2 * .pi)
                cairo_set_source_rgb(cr, c.r, c.g, c.b); cairo_fill(cr)
            }
            W(dot).size(16, 16)
            let b = Gtk.button("", flat: true) {
                Gtk.popdown(colorPop)
                guard let me, let e = me.editor, let i = e.layerIndex(me.id) else { return }
                e.layers[i].tint = c
            }
            gtk_button_set_child(cast(b), cast(dot))
            Gtk.append(colors, b)
        }
        let element = Gtk.button("Element Colours", flat: true) {
            Gtk.popdown(colorPop)
            guard let me, let e = me.editor, let i = e.layerIndex(me.id) else { return }
            e.layers[i].tint = nil
        }
        let colorBox = Gtk.vbox(4, [colors, element])
        W(colorBox).margin(4)
        colorPop = Gtk.popover(colorBox)
        gtk_menu_button_set_popover(cast(swatchButton), cast(colorPop))

        // Actions popover.
        let box = Gtk.vbox(2)
        W(box).margin(4)
        var pop: Ptr!
        func item(_ t: String, _ f: @escaping (EditorModel, UUID) -> Void) {
            let b = Gtk.button(t, flat: true) {
                Gtk.popdown(pop)
                guard let me, let e = me.editor else { return }
                f(e, me.id)
            }
            if let l = gtk_button_get_child(cast(b)) { gtk_label_set_xalign(OpaquePointer(l), 0) }
            Gtk.append(box, b)
        }
        item("Align on Structure") { e, id in e.alignLayer(id) }
        item("Reset to File Coordinates") { e, id in e.resetLayer(id) }
        item("Use as Structure") { e, id in e.makeLayerReference(id) }
        Gtk.append(box, Gtk.separator())
        item("Remove") { e, id in e.removeLayer(id) }
        pop = Gtk.popover(box)
        gtk_menu_button_set_popover(cast(more), cast(pop))
    }

    func update(_ l: MoleculeLayer) {
        Gtk.setLabel(name, l.name)
        W(name).tooltip(l.name)
        if tint != l.tint { tint = l.tint; W(swatch).queueDraw() }
        gtk_button_set_icon_name(cast(eye), l.visible ? "view-reveal-symbolic" : "view-conceal-symbolic")
        W(eye).tooltip(l.visible ? "Hide layer" : "Show layer")
        W(name).css("dim-label", !l.visible)
        opacity.set(l.opacity)
        W(fit).css("warning", l.fit == nil && l.problem != nil)
        if let f = l.fit { Gtk.setLabel(fit, "RMSD " + EditorModel.fitSummary(f)) }
        else if let p = l.problem { Gtk.setLabel(fit, p) }
        else { Gtk.setLabel(fit, "Not aligned (file coordinates)") }
    }
}
