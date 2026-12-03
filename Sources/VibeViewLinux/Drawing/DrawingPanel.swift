// Side panel beside the 3D view: the structure as a ChemDraw-style 2D drawing with its SMILES. Type or paste a SMILES
// to draw it, then build it in 3D (replace the structure or open a new window). "Tilt 3D" shows the flat drawing as
// sticks you can turn; "Edit" is the 2D editor. Linux port of VibeViewApp/Drawing/DrawingPanel.swift.
import Foundation
import CGtk
import CGtkShim
import CCairo
import CGL
import MolCore
import MolBuild
import MolRender
import MolCommand

@MainActor
final class DrawingPanel {
    enum BuildTarget { case replace, newWindow, layer }

    let root: Ptr
    let editor: EditorModel
    let model: DrawingPanelModel
    private var modeButtons: [DrawingPanelModel.Mode: Ptr] = [:]
    private var viewPage: Ptr!
    private var editPage: Ptr!
    private var entry: Ptr!
    private var entryChanged: UInt = 0
    private var copySmilesButton: Ptr!
    private var statusLabel: Ptr!
    private var contentStack: Ptr!
    private var flatArea: Ptr!
    private var emptyLabel: Ptr!
    private var tilt: TiltGLView?
    private var tiltHolder: Ptr!
    private var buildButtons: [Ptr] = []
    private var exportButton: Ptr!
    private var numbersCheck: Ptr!, colourCheck: Ptr!, hydrogensCheck: Ptr!
    private(set) var sketchView: SketchEditorView!
    private let actions: ActionSet
    private var followPending = false

    /// Whether the panel is on screen (it follows the structure only then).
    var isShown = false { didSet { if isShown && !oldValue { model.follow(editor.molecule); refreshTiltIfNeeded() } } }

    init(editor: EditorModel) {
        self.editor = editor
        model = editor.drawingModel
        root = Gtk.vbox(8)
        W(root).margin(10).size(340, -1).css("vv-drawing-panel")
        let group = raw(g_simple_action_group_new())!
        actions = ActionSet(map: group)
        gtk_widget_insert_action_group(cast(root), "draw2d", cast(group))
        g_object_unref(group)
        build()
        installActions()
        model.observe { [weak self] c in self?.modelChanged(c) }
        editor.observe([.molecule, .renderOptions]) { [weak self] c in
            guard let self, self.isShown else { return }
            if c == .renderOptions { self.syncTiltTheme(); return }
            // Coalesce bursts of edits (dragging atoms) into one redraw.
            guard !self.followPending else { return }
            self.followPending = true
            MainLoop.idle { [weak self] in
                guard let self else { return }
                self.followPending = false
                self.model.follow(self.editor.molecule)
            }
        }
        refreshAll()
    }

    // MARK: Layout

    private func build() {
        // Header: title, Flat | Edit | Tilt 3D, close.
        let icon = Gtk.drawingArea { [weak self] cr, w, h in
            guard let self else { return }
            ChartCanvas(cr: cr).color(ChartColors.foreground(self.root))
            SketchIcons.polygon(cr, sides: 6, cx: Double(w) / 2, cy: Double(h) / 2, r: Double(min(w, h)) / 2 - 1.5, lineWidth: 1.4)
        }
        W(icon).size(16, 16).valign(GTK_ALIGN_CENTER)
        let title = Gtk.label("2D Structure", css: "heading")
        let modes = Gtk.hbox(0)
        W(modes).css("linked").hexpand().halign(GTK_ALIGN_END)
        var first: Ptr?
        for m in DrawingPanelModel.Mode.allCases {
            let b = Gtk.toggle(m.title, active: m == model.mode) { [weak self] on in if on { self?.setMode(m) } }
            if let f = first { gtk_toggle_button_set_group(cast(b), cast(f)) } else { first = b }
            modeButtons[m] = b
            Gtk.append(modes, b)
        }
        W(modes).tooltip("Flat: the skeletal drawing. Edit: draw a structure in 2D, then render it in 3D. Tilt 3D: the drawing as sticks; drag to turn it.")
        let close = Gtk.button("", icon: "window-close-symbolic", flat: true) { [weak self] in self?.editor.showDrawing = false }
        W(close).tooltip("Close the 2D panel (Ctrl+Alt+D)").valign(GTK_ALIGN_CENTER)
        Gtk.append(root, Gtk.hbox(8, [icon, title, modes, close]))

        // View page (Flat / Tilt 3D)
        entry = Gtk.entry("", placeholder: "Type or paste a SMILES, e.g. CC(=O)Oc1ccccc1C(=O)O") { [weak self] _ in self?.model.preview() }
        W(entry).hexpand().css("monospace")
        entryChanged = Signal.void(entry, "changed") { [weak self] in
            guard let self else { return }
            self.model.textEdited(Gtk.text(self.entry))
        }
        copySmilesButton = Gtk.button("", icon: "edit-copy-symbolic") { [weak self] in self?.copySMILES() }
        W(copySmilesButton).tooltip("Copy SMILES")
        statusLabel = Gtk.label("", wrap: true, css: "vv-caption")
        gtk_label_set_lines(cast(statusLabel), 2)

        flatArea = Gtk.drawingArea { [weak self] cr, w, h in self?.drawFlat(cr, Double(w), Double(h)) }
        W(flatArea).hexpand().vexpand()
        let rightClick = raw(gtk_gesture_click_new())!
        gtk_gesture_single_set_button(cast(rightClick), 3)
        Signal.press(rightClick, "pressed") { [weak self] _, x, y in self?.showExportMenu(at: x, y) }
        W(flatArea).addController(rightClick)
        emptyLabel = Gtk.label("", xalign: 0.5, wrap: true, css: "dim-label")
        W(emptyLabel).margin(24).valign(GTK_ALIGN_CENTER)
        tiltHolder = Gtk.vbox(0)
        W(tiltHolder).hexpand().vexpand()
        contentStack = raw(gtk_stack_new())!
        gtk_stack_add_named(cast(contentStack), cast(flatArea), "flat")
        gtk_stack_add_named(cast(contentStack), cast(emptyLabel), "empty")
        gtk_stack_add_named(cast(contentStack), cast(tiltHolder), "tilt")
        let card = Gtk.frame(nil, contentStack)
        W(card).vexpand().size(-1, 220)

        numbersCheck = Gtk.check("Atom numbers", active: model.atomNumbers) { [weak self] on in self?.model.atomNumbers = on }
        colourCheck = Gtk.check("Colour", active: model.colorByElement) { [weak self] on in self?.model.colorByElement = on }
        W(colourCheck).tooltip("Colour heteroatom labels by element")
        hydrogensCheck = Gtk.check("Explicit H", active: model.showHydrogens) { [weak self] on in self?.model.showHydrogens = on }
        W(hydrogensCheck).tooltip("Draw every hydrogen as its own atom instead of folding them into labels")
        let options = Gtk.hbox(10, [numbersCheck, colourCheck, hydrogensCheck])

        let build = Self.splitButton("Build 3D", icon: "view-3d-symbolic",
                                     tooltip: "Make a 3D structure from the SMILES (UFF cleanup; use Optimize with xtb afterwards for a real geometry)",
                                     menu: Self.buildMenu(prefix: "draw2d.build")) { [weak self] in
            guard let self else { return }
            self.build(self.model.isTyped ? .replace : .newWindow, smiles: self.model.text)
        }
        buildButtons = [build]
        let exportMenu = raw(gtk_menu_button_new())!
        gtk_menu_button_set_label(cast(exportMenu), "Copy / Export")
        gtk_menu_button_set_menu_model(cast(exportMenu), UnsafeMutablePointer<GMenuModel>(Self.exportMenuModel()))
        exportButton = exportMenu
        let spacer = Gtk.hbox(0); W(spacer).hexpand()
        let actionsRow = Gtk.hbox(8, [build, spacer, exportMenu])

        viewPage = Gtk.vbox(8, [Gtk.hbox(6, [entry, copySmilesButton]), statusLabel, card, options, actionsRow])
        W(viewPage).vexpand()

        sketchView = SketchEditorView(panel: self)
        editPage = sketchView.root
        W(editPage).vexpand()
        Gtk.append(root, viewPage)
        Gtk.append(root, editPage)
    }

    /// A linked [action | ▾ menu] pair.
    static func splitButton(_ title: String, icon: String, tooltip: String, menu: OpaquePointer, _ primary: @escaping () -> Void) -> Ptr {
        let main = Gtk.button(title, icon: nil, primary)
        let img = Gtk.image(icon)
        let lbl = Gtk.label(title)
        gtk_button_set_child(cast(main), cast(Gtk.hbox(6, [img, lbl])))
        W(main).tooltip(tooltip)
        let more = raw(gtk_menu_button_new())!
        gtk_menu_button_set_menu_model(cast(more), UnsafeMutablePointer<GMenuModel>(menu))
        W(more).tooltip("More ways to build it")
        let box = Gtk.hbox(0, [main, more])
        W(box).css("linked")
        return box
    }

    static func buildMenu(prefix: String) -> OpaquePointer {
        let m = Menu()
        m.item("Replace Structure", "\(prefix)-replace")
        m.item("Open in New Window", "\(prefix)-new")
        m.item("Add as Layer", "\(prefix)-layer")
        return m.menu
    }

    static func exportMenuModel() -> OpaquePointer {
        let m = Menu()
        m.section { s in
            s.item("Copy Image (PNG)", "draw2d.copy-image")
            s.item("Copy SVG", "draw2d.copy-svg")
            s.item("Copy SMILES", "draw2d.copy-smiles")
            s.item("Copy ChemDraw (CDXML)", "draw2d.copy-cdxml")
            s.item("Copy Molfile (2D)", "draw2d.copy-mol")
        }
        m.section { s in
            s.item("Export ChemDraw (.cdxml)…", "draw2d.export::cdxml")
            s.item("Export Molfile 2D (.mol)…", "draw2d.export::mol")
            s.item("Export SVG…", "draw2d.export::svg")
            s.item("Export PNG…", "draw2d.export::png")
            s.item("Export PDF…", "draw2d.export::pdf")
        }
        return m.menu
    }

    private func installActions() {
        let a = actions
        let m = model
        let hasDrawing = { m.drawing != nil }
        a.add("build-replace", enabled: { m.depiction != nil && !m.text.isEmpty }) { [weak self] in self?.build(.replace, smiles: m.text) }
        a.add("build-new", enabled: { m.depiction != nil && !m.text.isEmpty }) { [weak self] in self?.build(.newWindow, smiles: m.text) }
        a.add("render-replace", enabled: { !m.sketch.isEmpty }) { [weak self] in self?.renderSketch(.replace) }
        a.add("render-new", enabled: { !m.sketch.isEmpty }) { [weak self] in self?.renderSketch(.newWindow) }
        a.add("build-layer", enabled: { m.depiction != nil && !m.text.isEmpty }) { [weak self] in self?.build(.layer, smiles: m.text) }
        a.add("render-layer", enabled: { !m.sketch.isEmpty }) { [weak self] in self?.renderSketch(.layer) }
        a.add("copy-image", enabled: hasDrawing) { [weak self] in self?.copyImage() }
        a.add("copy-svg", enabled: hasDrawing) { [weak self] in
            guard let self, let d = m.drawing else { return }
            self.copy(Drawing2DExport.svg(d, colorByElement: m.colorByElement), what: "SVG")
        }
        a.add("copy-smiles", enabled: { !m.text.isEmpty }) { [weak self] in self?.copySMILES() }
        a.add("copy-cdxml", enabled: hasDrawing) { [weak self] in if let d = m.depiction { self?.copy(d.cdxml(), what: "ChemDraw CDXML") } }
        a.add("copy-mol", enabled: hasDrawing) { [weak self] in if let d = m.depiction { self?.copy(d.molfile2D(), what: "2D molfile") } }
        a.radio("export", get: { "" }) { [weak self] ext in self?.exportDialog(ext) }
        // The editor's copy menu.
        a.add("sketch-copy-cdxml", enabled: { !m.sketch.isEmpty }) { [weak self] in self?.copy(m.sketch.depiction.cdxml(), what: "ChemDraw CDXML") }
        a.add("sketch-copy-mol", enabled: { !m.sketch.isEmpty }) { [weak self] in self?.copy(m.sketch.depiction.molfile2D(), what: "2D molfile") }
        a.add("sketch-copy-image", enabled: { !m.sketch.isEmpty }) { [weak self] in
            guard let self else { return }
            do { try Drawing2DExport.copyImage(StructureDrawing(m.sketch.depiction), style: self.style, widget: self.root); self.editor.statusMessage = "Copied the drawing" }
            catch { self.editor.statusMessage = "Copy failed: \(error)" }
        }
        a.refresh()
    }

    // MARK: Refresh

    private func modelChanged(_ c: DrawingPanelModel.Change) {
        switch c {
        case .text:
            if Gtk.text(entry) != model.text {
                Signal.block(entry, entryChanged)
                Gtk.setText(entry, model.text)
                Signal.unblock(entry, entryChanged)
            }
            actions.refresh()
            W(copySmilesButton).sensitive(!model.text.isEmpty)
        case .status: refreshStatus()
        case .drawing: refreshContent(); refreshTiltIfNeeded(); actions.refresh()
        case .mode: refreshAll(); refreshTiltIfNeeded()
        case .sketch: sketchView.refresh(); actions.refresh()
        case .tilt: break
        }
    }

    private func refreshAll() {
        for (m, b) in modeButtons where Gtk.isToggled(b) != (m == model.mode) { Gtk.setToggle(b, m == model.mode) }
        W(viewPage).visible(model.mode != .edit)
        W(editPage).visible(model.mode == .edit)
        if Gtk.text(entry) != model.text { modelChanged(.text) }
        W(copySmilesButton).sensitive(!model.text.isEmpty)
        refreshStatus()
        refreshContent()
        sketchView.refresh()
        actions.refresh()
    }

    private func refreshStatus() {
        Gtk.setLabel(statusLabel, model.status)
        W(statusLabel).css("error", model.error != nil)
    }

    private func refreshContent() {
        let page: String
        if model.drawing == nil { page = "empty"; Gtk.setLabel(emptyLabel, model.emptyMessage) }
        else { page = model.mode == .tilt ? "tilt" : "flat" }
        if page == "tilt" && tilt == nil {
            let t = TiltGLView(panel: self)
            tilt = t
            Gtk.append(tiltHolder, t.root)
        }
        gtk_stack_set_visible_child_name(cast(contentStack), page)
        W(flatArea).queueDraw()
        W(exportButton).sensitive(model.drawing != nil)
    }

    // MARK: Drawing

    /// Paper colours: white paper with black ink in a light theme; a dark card with light ink in a dark one.
    var isDark: Bool { ChartColors.isDark(root) }
    var paper: ChartRGB { isDark ? ChartRGB(r: 0.11, g: 0.11, b: 0.12) : ChartRGB(r: 1, g: 1, b: 1) }
    var style: Drawing2DStyle {
        var s = Drawing2DStyle()
        s.foreground = isDark ? ChartRGB(r: 0.92, g: 0.92, b: 0.93) : ChartRGB(r: 0, g: 0, b: 0)
        s.colorByElement = model.colorByElement
        return s
    }

    private func drawFlat(_ cr: OpaquePointer, _ w: Double, _ h: Double) {
        let c = ChartCanvas(cr: cr)
        c.color(paper); c.rect(0, 0, w, h)
        guard let d = model.drawing else { return }
        StructureCairo.render(d, style: style, cr: cr, width: w, height: h)
    }

    // MARK: Tilt

    private func refreshTiltIfNeeded() {
        guard isShown, model.mode == .tilt, let t = tilt, let m = model.tiltMolecule else { return }
        t.show(m, theme: editor.renderOptions.theme)
    }

    private func syncTiltTheme() { tilt?.setTheme(editor.renderOptions.theme) }

    // MARK: Actions

    func setMode(_ m: DrawingPanelModel.Mode) {
        model.mode = m
    }

    func build(_ target: BuildTarget, smiles: String) {
        let smi = smiles.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !smi.isEmpty else { return }
        editor.busyMessage = "Building 3D structure…"
        Task { @MainActor [weak self] in
            let result = await DrawingPanelModel.build3D(smi)
            guard let self else { return }
            self.editor.busyMessage = nil
            switch result {
            case .failure(let e): self.model.buildFailed(e)
            case .success(let m):
                Self.place(m, target, editor: self.editor)
                self.model.adoptTyped()
            }
        }
    }

    /// Put a built structure where it was asked for.
    static func place(_ m: Molecule, _ target: BuildTarget, editor: EditorModel) {
        switch target {
        case .replace:
            editor.replaceMolecule(m, actionName: "Structure from SMILES")
            // Fit once the renderer has the new structure.
            MainLoop.idle { [weak editor] in editor?.fitView() }
            editor.statusMessage = "Built \(m.formula) (\(m.atoms.count) atoms, UFF geometry)"
        case .newWindow:
            let w = MainWindow.new(molecule: m, title: m.formula)
            MainLoop.after(0.2) { w.editor.fitView() }
        case .layer:
            // Overlay it on the structure (aligned when the atoms match), as macOS "Add as Layer".
            let l = editor.addLayer(m, name: m.formula)
            MainLoop.idle { [weak editor] in editor?.fitView() }
            editor.statusMessage = "Added \(m.formula) as a layer" + (l.fit.map { " · " + "RMSD " + EditorModel.fitSummary($0) } ?? "")
        }
    }

    func renderSketch(_ t: BuildTarget) {
        guard let s = model.sketch.smiles else { return }
        build(t, smiles: s)
    }

    private func copy(_ s: String, what: String) {
        Clipboard.setText(root, s)
        editor.statusMessage = "Copied \(what)"
    }

    func copySMILES() {
        guard !model.text.isEmpty else { return }
        copy(model.text, what: "SMILES")
    }

    private func copyImage() {
        guard let d = model.drawing else { return }
        do { try Drawing2DExport.copyImage(d, style: style, widget: root); editor.statusMessage = "Copied the drawing" }
        catch { editor.statusMessage = "Copy failed: \(error)" }
    }

    private func exportDialog(_ ext: String) {
        guard model.drawing != nil else { return }
        let name = (editor.fileURL?.deletingPathExtension().lastPathComponent ?? "structure") + "-2d." + ext
        Dialogs.save(window: W(root).root, title: "Export 2D Drawing", folder: editor.fileURL?.deletingLastPathComponent(), name: name) { [weak self] url in
            guard let self, var url else { return }
            if url.pathExtension.lowercased() != ext { url.appendPathExtension(ext) }
            self.export(to: url)
        }
    }

    /// Save the current drawing (format by extension).
    func export(to url: URL) {
        guard let d = model.drawing, let dep = model.depiction else { return }
        do {
            try Drawing2DExport.write(d, depiction: dep, style: style, to: url)
            editor.statusMessage = "Saved \(url.lastPathComponent)"
        } catch {
            Dialogs.error(window: W(root).root, "The drawing could not be saved.", error)
        }
    }

    private func showExportMenu(at x: Double, _ y: Double) {
        guard model.drawing != nil else { return }
        let pop = raw(gtk_popover_menu_new_from_model(UnsafeMutablePointer<GMenuModel>(Self.exportMenuModel())))!
        gtk_widget_set_parent(cast(pop), cast(flatArea))
        var rect = GdkRectangle(x: Int32(x), y: Int32(y), width: 1, height: 1)
        gtk_popover_set_pointing_to(cast(pop), &rect)
        gtk_popover_set_has_arrow(cast(pop), 0)
        Signal.void(pop, "closed") { MainLoop.idle { gtk_widget_unparent(cast(pop)) } }
        Gtk.popup(pop)
    }

    var tiltView: TiltGLView? { tilt }
    var entryWidget: Ptr? { entry }
    /// Modes whose toggle is pressed (test hook).
    var pressedModes: [String] { modeButtons.filter { Gtk.isToggled($0.value) }.map(\.key.rawValue).sorted() }
}

/// The flat drawing as sticks in a small 3D view you can turn ("Tilt 3D"), with Flat On / Tilt / Rock.
/// Rendered offscreen with the GL renderer (its shared EGL context) and painted with Cairo: a second GtkGLArea in the
/// window was not presented reliably by GTK (the panel kept showing a stale frame).
@MainActor
final class TiltGLView {
    private(set) var root: Ptr!
    private(set) var area: Ptr!
    let renderer: MoleculeRenderer
    private var ticking = false
    private var lastTick = 0.0
    private var failed = false
    private var center = Vec3.zero
    private var radius = 3.0
    private(set) var wobble = false
    private var wobblePhase = 0.0
    private var rockButton: Ptr!
    private var pendingFit = false
    private var frame: (surface: OpaquePointer, w: Int, h: Int)?
    private var dirty = true

    init(panel: DrawingPanel) {
        var o = RenderOptions()
        o.style = .tube
        o.theme = panel.editor.renderOptions.theme
        renderer = MoleculeRenderer(molecule: Molecule(), options: o)
        renderer.autoSelect = false
        renderer.dragTool = .rotate
        area = Gtk.drawingArea { [weak self] cr, w, h in self?.draw(cr, Int(w), Int(h)) }
        W(area).hexpand().vexpand()
        renderer.onNeedsDisplay = { [weak self] in self?.queueRender() }
        renderer.onNeedsFrames = { [weak self] in self?.startTicking() }
        Signal.intInt(area, "resize") { [weak self] w, h in
            guard let self else { return }
            self.renderer.viewSize = CGSize(width: Double(w), height: Double(h))
            if self.pendingFit { self.pendingFit = false; self.tiltToStart() }
            self.queueRender()
        }
        // Drag turns the sticks; scroll zooms.
        let drag = raw(gtk_gesture_drag_new())!
        var sx = 0.0, sy = 0.0
        Signal.xy(drag, "drag-begin") { [weak self] x, y in sx = x; sy = y; self?.renderer.pointerDown(at: CGPoint(x: x, y: y), button: 1, modifiers: []) }
        Signal.xy(drag, "drag-update") { [weak self] dx, dy in self?.renderer.pointerDragged(to: CGPoint(x: sx + dx, y: sy + dy), modifiers: []) }
        Signal.xy(drag, "drag-end") { [weak self] dx, dy in self?.renderer.pointerUp(at: CGPoint(x: sx + dx, y: sy + dy), modifiers: [], clickCount: 1) }
        W(area).addController(drag)
        let scroll = raw(gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES))!
        Signal.xyBool(scroll, "scroll") { [weak self] dx, dy in
            guard let self else { return false }
            self.renderer.scroll(dx: dx, dy: dy, precise: gtk_event_controller_scroll_get_unit(cast(scroll)) == GDK_SCROLL_UNIT_SURFACE, modifiers: [])
            return true
        }
        W(area).addController(scroll)

        let flatOn = Gtk.button("Flat On") { [weak self] in
            guard let self else { return }
            self.renderer.camera.setStandardView(.front)
            self.renderer.camera.fit(center: self.center, radius: self.radius * 1.1, animated: true)
        }
        let tiltB = Gtk.button("Tilt") { [weak self] in self?.tiltToStart() }
        rockButton = Gtk.button("Rock") { [weak self] in self?.toggleWobble() }
        let buttons = Gtk.hbox(4, [flatOn, tiltB, rockButton])
        for b in [flatOn, tiltB, rockButton!] { W(b).css("osd") }
        W(buttons).halign(GTK_ALIGN_END).valign(GTK_ALIGN_END).margin(8)
        root = Gtk.overlay(area, [buttons])
        W(root).hexpand().vexpand()
    }

    func show(_ m: Molecule, theme: RenderTheme) {
        setTheme(theme)
        renderer.setMolecule(m)
        let s = renderer.boundingSphere()
        center = s.center; radius = s.radius
        // Fit once the view has its real size, then turn it so it reads as 3D.
        if W(area).width > 1 { renderer.viewSize = CGSize(width: Double(W(area).width), height: Double(W(area).height)); tiltToStart() }
        else { pendingFit = true }
    }

    func setTheme(_ t: RenderTheme) {
        var o = renderer.options
        o.theme = t
        if renderer.options != o { renderer.options = o }
    }

    func tiltToStart() {
        renderer.camera.setStandardView(.front)
        renderer.camera.fit(center: center, radius: radius * 1.1, animated: false)
        let k = renderer.camera.orbitSensitivity
        renderer.camera.orbit(dx: 0.6 / k, dy: 0.45 / k)
        queueRender()
    }

    func toggleWobble() {
        wobble.toggle()
        Gtk.setButtonLabel(rockButton, wobble ? "Stop" : "Rock")
        guard wobble else { return }
        MainLoop.every(1.0 / 30) { [weak self] in
            guard let self, self.wobble else { return false }
            guard gtk_widget_get_mapped(cast(self.area)) != 0 else { self.wobble = false; Gtk.setButtonLabel(self.rockButton, "Rock"); return false }
            let prev = sin(self.wobblePhase) * 0.6
            self.wobblePhase += 0.06
            let now = sin(self.wobblePhase) * 0.6
            self.renderer.camera.orbit(dx: (now - prev) / self.renderer.camera.orbitSensitivity, dy: 0)
            self.queueRender()
            return true
        }
    }

    func queueRender() { dirty = true; W(area).queueDraw() }

    /// Render the scene into a Cairo image (device pixels) when it changed, then paint it.
    private func draw(_ cr: OpaquePointer, _ w: Int, _ h: Int) {
        guard w > 1, h > 1, !failed else { return }
        let scale = Int(W(area).scaleFactor)
        let pw = w * scale, ph = h * scale
        if dirty || frame?.w != pw || frame?.h != ph {
            dirty = false
            renderer.viewSize = CGSize(width: Double(w), height: Double(h))
            var o = ImageExportOptions.pixels(width: pw, height: ph, dpi: 72 * Double(scale))
            o.supersampling = 1
            do {
                let img = try renderer.renderImage(o)
                if let f = frame { cairo_surface_destroy(f.surface) }
                frame = (Self.surface(img), pw, ph)
            } catch {
                failed = true
                FileHandle.standardError.write(Data("VibeView: tilt view rendering failed: \(error)\n".utf8))
                return
            }
        }
        guard let f = frame else { return }
        cairo_save(cr)
        cairo_scale(cr, 1 / Double(scale), 1 / Double(scale))
        cairo_set_source_surface(cr, f.surface, 0, 0)
        cairo_paint(cr)
        cairo_restore(cr)
    }

    /// Straight RGBA (top row first) → premultiplied Cairo ARGB32.
    private static func surface(_ img: RGBAImage) -> OpaquePointer {
        let s = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32(img.width), Int32(img.height))!
        cairo_surface_flush(s)
        let stride = Int(cairo_image_surface_get_stride(s))
        let data = cairo_image_surface_get_data(s)!
        img.pixels.withUnsafeBufferPointer { src in
            for y in 0..<img.height {
                let row = data + y * stride
                for x in 0..<img.width {
                    let i = (y * img.width + x) * 4
                    let a = UInt32(src[i + 3])
                    let r = UInt32(src[i]) * a / 255, g = UInt32(src[i + 1]) * a / 255, b = UInt32(src[i + 2]) * a / 255
                    row.advanced(by: x * 4).withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee = (a << 24) | (r << 16) | (g << 8) | b }
                }
            }
        }
        cairo_surface_mark_dirty(s)
        return s
    }

    private func startTicking() {
        guard !ticking else { return }
        ticking = true
        lastTick = 0
        MainLoop.tick(area) { [weak self] t in
            guard let self else { return false }
            let dt = self.lastTick == 0 ? 1.0 / 60 : t - self.lastTick
            self.lastTick = t
            self.renderer.tick(dt: dt)
            self.queueRender()
            if !self.renderer.needsFrames { self.ticking = false; return false }
            return true
        }
    }

    deinit { if let f = frame { cairo_surface_destroy(f.surface) } }
}
