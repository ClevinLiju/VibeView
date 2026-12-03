import Foundation
import CGtk
import CGtkShim
import CCairo
import MolCore
import MolIO
import MolBuild
import MolRender
import MolCommand

/// One document window: header bar, menu bar, library | viewport + results + console | inspector, status bar.
/// Linux counterpart of VibeViewApp/Window/MainWindowView.swift and the SwiftUI menu commands.
@MainActor
final class MainWindow: EditorWindowActions {
    static var windows: [MainWindow] = []
    static weak var focused: MainWindow?

    let editor: EditorModel
    let window: Ptr
    private(set) var actions: ActionSet!
    private var viewport: ViewportWidget!
    private var library: LibrarySidebar!
    private var inspector: InspectorPanel!
    private var results: ResultsPanel!
    private var console: ConsolePanel?
    private var statusBar: StatusBar!
    private var overlays: ViewportOverlays!
    private(set) var layersPanel: LayersPanel!
    private var toolButtons: [EditorTool: Ptr] = [:]
    private var elementButton: Ptr!
    private var centerColumn: Ptr!
    private(set) var bottomPaned: Ptr!
    private(set) var notificationButton: NotificationButton!
    private var consoleHolder: Ptr!
    private(set) var drawingHolder: Ptr!
    private var refreshPending = false

    /// The document's source format (writable formats save in place).
    var sourceFormat: MolFormat?

    // MARK: Creation

    static func new(molecule: Molecule = Molecule(title: "Untitled"), result: CalculationResult? = nil,
                    wavefunction: Wavefunction? = nil, fileURL: URL? = nil, title: String? = nil) -> MainWindow {
        let w = MainWindow(editor: EditorModel(molecule: molecule, result: result, wavefunction: wavefunction))
        // An NMR job opens on its spectrum.
        if result?.nmr?.shieldings.isEmpty == false { w.editor.resultsTab = .nmr }
        if let title, w.editor.molecule.title.isEmpty || w.editor.molecule.title == "Untitled" { w.editor.molecule.title = title }
        if let fileURL {
            w.editor.fileURL = fileURL
            w.sourceFormat = MolFormat.forExtension(fileURL.pathExtension)
            w.editor.loadCompanions(for: fileURL)
        }
        w.present()
        return w
    }

    private init(editor: EditorModel) {
        self.editor = editor
        window = raw(gtk_application_window_new(App.shared.app))!
        gtk_window_set_default_size(cast(window), 1280, 820)
        gtk_application_window_set_show_menubar(cast(window), 1)
        editor.actions = self
        build()
        installActions()
        editor.observe { [weak self] _ in self?.scheduleRefresh() }
        Signal.bool(window, "close-request") { [weak self] in self?.closeRequested() ?? false }
        Signal.pointer(window, "notify::is-active") { [weak self] _ in
            guard let self else { return }
            if gtk_window_is_active(cast(self.window)) != 0 { MainWindow.focused = self; App.shared.windowFocused(self) }
        }
        Self.windows.append(self)
        MainWindow.focused = self
        refreshNow()
    }

    func present() { gtk_window_present(cast(window)) }

    /// The window's console, created (hidden) on first use; AI agents' commands are echoed there.
    func ensureConsole() -> ConsolePanel {
        if let c = console { return c }
        let c = ConsolePanel(editor: editor)
        console = c
        Gtk.append(consoleHolder, c.root)
        return c
    }

    // MARK: Layout

    private func build() {
        // Header bar
        let header = raw(gtk_header_bar_new())!
        let open = Gtk.button("", icon: "document-open-symbolic") { [weak self] in self?.openDialog() }
        W(open).tooltip("Open… (Ctrl+O)")
        gtk_header_bar_pack_start(cast(header), cast(open))
        let save = Gtk.button("", icon: "document-save-symbolic") { [weak self] in self?.save() }
        W(save).tooltip("Save (Ctrl+S)")
        gtk_header_bar_pack_start(cast(header), cast(save))

        // Tool switcher (linked toggle buttons)
        let tools = Gtk.hbox(0)
        W(tools).css("linked")
        var group: Ptr? = nil
        // Gauge (measure / modify) lives in the viewport's right-click menu (and Ctrl+6, Tools menu), like GaussView.
        for t in EditorTool.allCases where t != .measure {
            let b = Gtk.toggle("", icon: t.icon, active: t == editor.tool) { [weak self] on in if on { self?.editor.tool = t } }
            W(b).tooltip("\(t.title) (Ctrl+\(t.shortcutDigit))")
            if let g = group { gtk_toggle_button_set_group(cast(b), cast(g)) } else { group = b }
            toolButtons[t] = b
            Gtk.append(tools, b)
        }
        gtk_header_bar_set_title_widget(cast(header), cast(tools))

        let menuButton = Gtk.menuButton(nil, icon: "open-menu-symbolic", menu: AppMenus.shared.menubar.menu)
        W(menuButton).tooltip("Menu")
        gtk_header_bar_pack_end(cast(header), cast(menuButton))
        notificationButton = NotificationButton()
        gtk_header_bar_pack_end(cast(header), cast(notificationButton.root))
        let inspectorBtn = Gtk.button("", icon: "sidebar-show-right-symbolic") { [weak self] in self?.editor.showInspector.toggle() }
        W(inspectorBtn).tooltip("Show or hide the inspector (Ctrl+Alt+I)")
        gtk_header_bar_pack_end(cast(header), cast(inspectorBtn))
        let palette = Gtk.button("", icon: "system-search-symbolic") { [weak self] in self?.showPalette() }
        W(palette).tooltip("Search every command, element and fragment (Ctrl+K)")
        gtk_header_bar_pack_end(cast(header), cast(palette))
        let jobs = Gtk.button("", icon: "view-list-symbolic") { [weak self] in self?.showJobQueue() }
        W(jobs).tooltip("Show the job queue (Ctrl+Alt+J)")
        gtk_header_bar_pack_end(cast(header), cast(jobs))
        let calc = Gtk.button("Calculation", icon: "accessories-calculator-symbolic") { [weak self] in self?.showCalcSetup() }
        W(calc).tooltip("Set up a Gaussian, ORCA, Q-Chem or xtb calculation (Ctrl+Alt+C)")
        gtk_header_bar_pack_end(cast(header), cast(calc))
        let xtb = Gtk.button("", icon: "media-playback-start-symbolic") { [weak self] in self?.editor.optimizeWithXTB() }
        W(xtb).tooltip(XTBAvailability.helpText)
        xtbButton = xtb
        gtk_header_bar_pack_end(cast(header), cast(xtb))
        let addH = Gtk.button("+H") { [weak self] in self?.editor.addHydrogens() }
        W(addH).tooltip("Fill open valences with hydrogens (Ctrl+Shift+H)")
        gtk_header_bar_pack_end(cast(header), cast(addH))
        elementButton = Gtk.button("C") { [weak self] in self?.showPeriodicTable() }
        W(elementButton).tooltip("Element or fragment to sketch with").css("element-button")
        gtk_header_bar_pack_end(cast(header), cast(elementButton))
        gtk_window_set_titlebar(cast(window), cast(header))

        // Panels
        viewport = ViewportWidget(editor: editor)
        viewport.onContextMenu = { [weak self] p, hit in self?.showContextMenu(at: p, hit: hit) }
        viewport.onFilesDropped = { [weak self] urls in
            // Dropping while the Layers panel is open overlays the files as layers (macOS 0.5.2).
            if let self, self.dropAsLayers(urls) { return }
            for u in urls { DocumentOpener.openOrSession(u) }
        }
        overlays = ViewportOverlays(editor: editor, window: self)
        layersPanel = LayersPanel(editor: editor, window: self)
        viewportExtras = ViewportExtras(editor: editor)   // 0.5.2: focus pill, XYZ gizmo
        let viewportStack = Gtk.overlay(viewport.area, overlays.widgets + [layersPanel.root] + viewportExtras.widgets)

        results = ResultsPanel(editor: editor, window: self)
        consoleHolder = Gtk.vbox(0)
        W(consoleHolder).visible(false)

        // 2D drawing panel to the right of the 3D view (shown with View ▸ 2D Drawing & SMILES).
        drawingHolder = Gtk.vbox(0)
        W(drawingHolder).visible(false).size(380, -1)
        let viewRow = Gtk.paned(false, viewportStack, drawingHolder, position: 10_000, resizeStart: true, resizeEnd: false)
        bottomPaned = Gtk.paned(true, viewRow, results.root, position: 520, resizeStart: true, resizeEnd: false)
        centerColumn = Gtk.vbox(0, [bottomPaned, consoleHolder])
        W(bottomPaned).vexpand()
        statusBar = StatusBar(editor: editor)
        let center = Gtk.vbox(0, [centerColumn, Gtk.separator(), statusBar.root])
        W(centerColumn).vexpand()

        library = LibrarySidebar(editor: editor, window: self)
        inspector = InspectorPanel(editor: editor, window: self)
        let right = Gtk.paned(false, center, inspector.root, position: 900, resizeStart: true, resizeEnd: false)
        let outer = Gtk.paned(false, library.root, right, position: 220, resizeStart: false, resizeEnd: true)
        gtk_window_set_child(cast(window), cast(outer))
        rightPaned = right
        outerPaned = outer
        OrbitalsView.onWide = { [weak self] on in self?.setOrbitalsWide(on) }
    }

    /// Orbitals ▸ Wide: hides the library and inspector and gives the Results panel most of the height;
    /// turning it off (or leaving the tab) restores the previous layout.
    private var wideSaved: (library: Bool, inspector: Bool, split: Int32)?
    private func setOrbitalsWide(_ on: Bool) {
        if on {
            guard wideSaved == nil else { return }
            wideSaved = (editor.showLibrary, editor.showInspector, gtk_paned_get_position(cast(bottomPaned)))
            editor.showLibrary = false
            editor.showInspector = false
            let h = gtk_widget_get_height(cast(bottomPaned))
            gtk_paned_set_position(cast(bottomPaned), max(160, Int32(Double(h) * 0.38)))
        } else if let s = wideSaved {
            wideSaved = nil
            editor.showLibrary = s.library
            editor.showInspector = s.inspector
            gtk_paned_set_position(cast(bottomPaned), s.split)
        }
    }
    private var xtbButton: Ptr?
    private var viewportExtras: ViewportExtras!
    private var rightPaned: Ptr!
    private var outerPaned: Ptr!

    // MARK: Refresh

    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        MainLoop.idle { [weak self] in self?.refreshNow() }
    }

    func refreshNow() {
        refreshPending = false
        let e = editor
        // Title
        let name = e.fileURL?.deletingPathExtension().lastPathComponent ?? (e.molecule.title.isEmpty ? "Untitled" : e.molecule.title)
        let m = e.molecule
        let sub = m.atoms.isEmpty ? "" : " — \(m.formula) · \(m.atoms.count) atoms"
        gtk_window_set_title(cast(window), (e.isEdited ? "• " : "") + name + sub)
        for (t, b) in toolButtons where Gtk.isToggled(b) != (t == e.tool) { Gtk.setToggle(b, t == e.tool) }
        Gtk.setButtonLabel(elementButton, currentElementLabel)
        W(library.root).visible(e.showLibrary)
        W(inspector.root).visible(e.showInspector)
        let wantResults = e.showResults && (e.result != nil || (e.resultsTab == .zmatrix && !e.molecule.atoms.isEmpty))
        W(results.root).visible(wantResults)
        if e.showConsole && console == nil {
            console = ConsolePanel(editor: e)
            Gtk.append(consoleHolder, console!.root)
        }
        W(consoleHolder).visible(e.showConsole)
        syncDrawingPanel()
        if let x = xtbButton { W(x).sensitive(!e.molecule.atoms.isEmpty && e.busyMessage == nil) }
        if e.showCommandPalette { e.showCommandPalette = false; showPalette() }
        actions.refresh()
    }

    private var currentElementLabel: String {
        switch editor.payload {
        case .element(let z): return ElementInfo.symbol(z)
        case .fragment(let id): let n = BuildOps.fragmentName(id); return n.count <= 8 ? n : String(n.prefix(7)) + "…"
        case .group(let id): return BuildOps.groupLabel(id)
        }
    }

    // MARK: Actions & menus

    private func installActions() {
        let a = ActionSet(map: window)
        actions = a
        let e = editor
        let has = { !e.molecule.atoms.isEmpty }
        // File
        a.add("save") { [weak self] in self?.save() }
        a.add("save-as") { [weak self] in self?.saveAs() }
        a.add("close") { [weak self] in gtk_window_close(cast(self?.window)) }
        a.add("find-by-name") { [weak self] in self?.showNameLookup() }
        a.add("identify") { [weak self] in self?.editor.identifyStructure(force: true, announce: true) }
        a.add("save-session") { [weak self] in guard let self else { return }; SessionStore.save(self.editor, window: self.window) }
        a.add("export-structure", enabled: has) { [weak self] in self?.exportStructureDialog() }
        a.add("export-image") { [weak self] in self?.exportImageDialog() }
        a.add("export-animation", enabled: has) { [weak self] in self?.exportAnimationDialog() }
        a.add("export-table", enabled: { e.result != nil }) { [weak self] in self?.exportTableDialog() }
        // Edit
        a.add("undo", enabled: { e.canUndo }) { e.undo() }
        a.add("redo", enabled: { e.canRedo }) { e.redo() }
        a.add("copy-image") { [weak self] in guard let self else { return }; e.copyImage(widget: self.window) }
        a.add("select-all", enabled: has) { e.selectAll() }
        a.add("invert-selection", enabled: has) { e.invertSelection() }
        a.add("delete-selection", enabled: { !e.selection.isEmpty }) { e.deleteSelection() }
        // View
        a.add("palette") { [weak self] in self?.showPalette() }
        a.radio("style", get: { e.styleIsAuto ? "auto" : e.renderOptions.style.rawValue }) { v in
            if v == "auto" { e.setAutoStyle() } else if let s = RenderStyle(rawValue: v) { e.setStyle(s) }
        }
        a.toggle("cartoon-chain", get: { e.renderOptions.cartoonColoring == .chain || (e.renderOptions.cartoonColoring == .auto && (e.viewport.renderer.protein?.chains.count ?? 0) >= 2) }) { on in e.renderOptions.cartoonColoring = on ? .chain : .secondaryStructure }
        a.toggle("cartoon-water", get: { e.renderOptions.cartoonHidesWater }) { on in e.renderOptions.cartoonHidesWater = on }
        a.radio("labels", get: { e.renderOptions.labelMode.rawValue }) { v in if let l = LabelMode(rawValue: v) { e.setLabels(l) } }
        a.radio("material", get: { e.renderOptions.material.rawValue }) { v in if let m = MaterialPreset(rawValue: v) { e.setMaterial(m) } }
        a.toggle("hydrogens", get: { e.renderOptions.showHydrogens }) { _ in e.toggleHydrogens() }
        a.toggle("charge-colors", get: { if case .charge = e.renderOptions.colorScheme { return true }; return false }) { _ in e.toggleChargeColors() }
        a.toggle("ambient-occlusion", get: { e.renderOptions.ambientOcclusion }) { _ in e.toggleAmbientOcclusion() }
        a.toggle("shadows", get: { e.renderOptions.shadows }) { on in e.renderOptions.shadows = on }
        a.toggle("outline", get: { e.renderOptions.outline }) { on in e.renderOptions.outline = on }
        a.toggle("depth-cue", get: { e.renderOptions.depthCueing }) { _ in e.toggleDepthCue() }
        a.toggle("orthographic", get: { e.renderOptions.projection == .orthographic }) { _ in e.toggleProjection() }
        a.toggle("calc-info", get: { UserDefaults.standard.object(forKey: "viewport.calcInfo.visible") as? Bool ?? true }) { [weak self] on in
            UserDefaults.standard.set(on, forKey: "viewport.calcInfo.visible"); self?.overlays.refresh()
        }
        a.radio("look", get: { "" }) { v in if let l = RenderLook(rawValue: v) { e.renderOptions.apply(l) } }
        a.add("fit") { e.fitView() }
        a.radio("look-along", get: { "" }) { v in if let sv = StandardView(rawValue: v) { e.standardView(sv) } }
        a.toggle("show-library", get: { e.showLibrary }) { on in e.showLibrary = on }
        a.toggle("show-inspector", get: { e.showInspector }) { on in e.showInspector = on }
        a.toggle("show-console", get: { e.showConsole }) { on in e.showConsole = on }
        a.toggle("show-results", get: { e.showResults }, enabled: { e.result != nil }) { on in e.showResults = on }
        a.add("show-zmatrix", enabled: has) { e.resultsTab = .zmatrix; e.showResults = true }
        installLayerActions(a)
        installDrawingActions(a)
        // Structure
        a.radio("tool", get: { e.tool.rawValue }) { v in if let t = EditorTool(rawValue: v) { e.tool = t } }
        a.add("add-hydrogens", enabled: has) { e.addHydrogens() }
        a.add("remove-hydrogens", enabled: has) { e.removeHydrogens() }
        a.add("clean-up", enabled: has) { e.cleanUpGeometry() }
        a.add("optimize-xtb", enabled: has) { e.optimizeWithXTB() }
        a.add("invert", enabled: has) { e.invertStructure() }
        a.add("mirror", enabled: has) { e.mirrorStructure() }
        a.add("center", enabled: has) { e.centerAtOrigin() }
        a.add("rebuild-bonds", enabled: has) { e.rebuildBonds() }
        a.add("from-zmatrix") { [weak self] in self?.showFromZMatrix() }
        // Calculate
        a.add("new-calculation") { [weak self] in self?.showCalcSetup() }
        a.add("xtb-settings") { [weak self] in self?.showXTBSettings() }
        a.add("job-queue") { [weak self] in self?.showJobQueue() }
        a.add("wavefunction-xtb", enabled: has) { e.computeWavefunctionXTB() }
        a.add("wavefunction-orca", enabled: has) { e.computeWavefunctionORCA() }
        a.refresh()
    }

    // MARK: EditorWindowActions

    func showCalcSetup() {
        // No molecule: take a pasted, typed or imported geometry first (Windows 0.5.1).
        guard !editor.molecule.atoms.isEmpty else {
            GeometryEntrySheet.present(editor: editor, parent: window) { [weak self] g in
                guard let self else { return }
                CalcSetupSheet.present(editor: self.editor, parent: self.window, from: g)
            }
            return
        }
        CalcSetupSheet.present(editor: editor, parent: window)
    }
    func showNameLookup() { NameLookupSheet.present(editor: editor, parent: window) }
    func showXTBSettings() {
        // No molecule: the Calculation Setup (xtb) takes a pasted, typed or imported geometry (Windows 0.5.1 runXTB).
        guard !editor.molecule.atoms.isEmpty else {
            GeometryEntrySheet.present(editor: editor, parent: window) { [weak self] g in
                guard let self else { return }
                CalcSetupSheet.present(editor: self.editor, parent: self.window, from: g, program: .xtb)
            }
            return
        }
        XTBSettingsSheet.present(editor: editor, parent: window)
    }
    func showFromZMatrix() { FromZMatrixSheet.present(editor: editor, parent: window) }
    func showJobQueue() { JobQueueWindow.shared.present() }
    func showPalette() { CommandPalette.present(window: self) }
    @discardableResult func showPeriodicTable() -> Ptr { PeriodicTablePopover.present(editor: editor, anchor: elementButton) }

    private func showContextMenu(at p: CGPoint, hit: PickTarget) {
        let e = editor
        let n = e.selection.count
        let box = Gtk.vbox(2)
        W(box).margin(4)
        var pop: Ptr!
        func item(_ t: String, _ enabled: Bool = true, _ f: @escaping () -> Void) {
            let b = Gtk.button(t, flat: true) { Gtk.popdown(pop); f() }
            gtk_widget_set_halign(cast(b), GTK_ALIGN_FILL)
            if let l = gtk_button_get_child(cast(b)) { gtk_label_set_xalign(OpaquePointer(l), 0) }
            W(b).sensitive(enabled)
            Gtk.append(box, b)
        }
        // GaussView-style Modify Bond / Angle / Dihedral.
        let editable = e.frameIndex == nil && e.molecule.atoms.count >= 2
        for (kind, title) in [(MeasureMode.distance, "Modify Bond…"), (.angle, "Modify Angle…"), (.dihedral, "Modify Dihedral…")] {
            let atoms = e.modifyAtoms(kind, hit: hit)
            item(title, editable && e.molecule.atoms.count >= kind.atomCount) { e.beginModify(kind, atoms: atoms) }
        }
        Gtk.append(box, Gtk.separator())
        item(n == 1 ? "Delete Atom" : "Delete \(n) Atoms", n > 0 && e.frameIndex == nil) { e.deleteSelection() }
        addColorItems(box, item: item)
        Gtk.append(box, Gtk.separator())
        item("Select All") { e.selectAll() }
        item("Deselect", n > 0) { e.selection = []; e.selectedBond = nil }
        Gtk.append(box, Gtk.separator())
        item("Add Hydrogens") { e.addHydrogens() }
        item("Clean Up Geometry", e.molecule.atoms.count > 1 && e.frameIndex == nil) { e.cleanUpGeometry() }
        item("Fit to Window") { e.fitView() }
        if !e.monitors.isEmpty { item("Clear Monitors") { e.monitors = []; e.measurePicks = [] } }
        pop = Gtk.popover(box, parent: viewport.area)
        var rect = GdkRectangle(x: Int32(p.x), y: Int32(p.y), width: 1, height: 1)
        gtk_popover_set_pointing_to(cast(pop), &rect)
        gtk_popover_set_has_arrow(cast(pop), 0)
        Signal.void(pop, "closed") { MainLoop.idle { gtk_widget_unparent(cast(pop)) } }
        Gtk.popup(pop)
    }

    /// Colour the selected atoms: a row of swatches, then reset / colour-all-of-element items.
    private func addColorItems(_ box: Ptr, item: (String, Bool, @escaping () -> Void) -> Void) {
        let e = editor
        let sel = e.selection
        let anyCustom = e.molecule.atoms.contains { $0.customColor != nil }
        guard (!sel.isEmpty || anyCustom) && e.frameIndex == nil else { return }
        if !sel.isEmpty {
            let caption = Gtk.label(sel.count > 1 ? "Colour \(sel.count) Atoms" : "Colour Atom", css: "vv-caption")
            W(caption).margin(4)
            Gtk.append(box, caption)
            let swatches = Gtk.hbox(2)
            W(swatches).margin(4)
            for (name, c) in EditorModel.colorPresets {
                let area = Gtk.drawingArea { cr, w, h in
                    let r = Double(min(w, h)) / 2 - 1
                    cairo_arc(cr, Double(w) / 2, Double(h) / 2, r, 0, 2 * .pi)
                    cairo_set_source_rgb(cr, c.x, c.y, c.z); cairo_fill_preserve(cr)
                    cairo_set_source_rgba(cr, 0, 0, 0, 0.3); cairo_set_line_width(cr, 0.8); cairo_stroke(cr)
                }
                gtk_widget_set_size_request(cast(area), 14, 14)
                let b = Gtk.button("", flat: true) { [weak e] in e?.setAtomColor(sel, c) }
                gtk_button_set_child(cast(b), cast(area))
                W(b).tooltip(name)
                Gtk.append(swatches, b)
            }
            Gtk.append(box, swatches)
        }
        item("Other Colour…", !sel.isEmpty) { [weak e] in e?.showInspector = true }
        if sel.count == 1, let i = sel.first, e.molecule.atoms.indices.contains(i) {
            let z = e.molecule.atoms[i].atomicNumber
            item("Colour All \(ElementInfo.symbol(z)) Atoms Like This", e.molecule.atoms[i].customColor != nil) { [weak e] in
                guard let e else { return }
                e.setAtomColor(e.atomsOfElement(z), e.molecule.atoms[i].customColor)
            }
        }
        item("Reset to Element Colour", sel.contains { e.molecule.atoms.indices.contains($0) && e.molecule.atoms[$0].customColor != nil }) { [weak e] in
            e?.setAtomColor(sel, nil)
        }
        item("Reset All Atom Colours", anyCustom) { [weak e] in
            guard let e else { return }
            e.setAtomColor(Set(e.molecule.atoms.indices), nil)
        }
    }

    // MARK: Files

    func openDialog() {
        Dialogs.open(window: window, title: "Open", folder: editor.fileURL?.deletingLastPathComponent(),
                     patterns: MolFormat.openPatterns, filterName: "Structures and calculation outputs") { url in
            if let url { DocumentOpener.openOrSession(url, preferring: self) }
        }
    }

    /// Replace this (empty, unedited) window's contents with a loaded file.
    func load(_ loaded: LoadedFile, url: URL) {
        editor.molecule = loaded.molecule
        editor.result = loaded.result
        // An NMR job opens on its spectrum.
        if loaded.result?.nmr?.shieldings.isEmpty == false { editor.resultsTab = .nmr }
        editor.wavefunction = loaded.wavefunction
        editor.fileURL = url
        sourceFormat = MolFormat.forExtension(url.pathExtension)
        editor.markSaved()
        editor.showResults = true
        editor.loadCompanions(for: url)
        editor.renderer.fitToView(animated: false)
    }

    var isBlank: Bool { editor.fileURL == nil && editor.molecule.atoms.isEmpty && !editor.isEdited && editor.result == nil }

    func save() {
        if let url = editor.fileURL, let f = sourceFormat, f.canWrite {
            write(to: url, ext: f.ext)
        } else {
            saveAs()
        }
    }

    func saveAs() {
        let base = editor.fileURL?.deletingPathExtension().lastPathComponent ?? (editor.molecule.title.isEmpty || editor.molecule.title == "Untitled" ? "molecule" : editor.molecule.title)
        let ext = (sourceFormat?.canWrite == true ? sourceFormat!.ext : "xyz")
        Dialogs.save(window: window, title: "Save As", folder: editor.fileURL?.deletingLastPathComponent(), name: base + "." + ext) { [weak self] url in
            guard let self, var url else { return }
            if MolFormat.forExtension(url.pathExtension)?.canWrite != true { url.appendPathExtension("xyz") }
            guard let f = MolFormat.forExtension(url.pathExtension) else { return }
            self.write(to: url, ext: f.ext)
            if self.editor.fileURL == nil || self.sourceFormat?.canWrite == true || true {
                self.editor.fileURL = url
                self.sourceFormat = f
            }
        }
    }

    private func write(to url: URL, ext: String) {
        do {
            try IOBridge.write(editor.molecule, ext: ext).write(to: url, options: .atomic)
            editor.markSaved()
            RecentFiles.add(url)
            editor.statusMessage = "Saved \(url.lastPathComponent)"
        } catch {
            Dialogs.error(window: window, "“\(url.lastPathComponent)” could not be saved.", error)
        }
    }

    private var closeConfirmed = false
    private func closeRequested() -> Bool {
        if editor.isEdited && !editor.molecule.atoms.isEmpty && !closeConfirmed {
            let name = editor.fileURL?.lastPathComponent ?? "Untitled"
            Dialogs.alert(window: window, "Save changes to “\(name)” before closing?", detail: "Your changes will be lost if you don't save them.",
                          buttons: ["Cancel", "Don't Save", "Save…"], cancel: 0, defaultButton: 2) { [weak self] i in
                guard let self else { return }
                switch i {
                case 1: self.closeConfirmed = true; gtk_window_close(cast(self.window))
                case 2: self.save()
                default: break
                }
            }
            return true   // keep open for now
        }
        MainWindow.windows.removeAll { $0 === self }
        return false
    }

    // MARK: Export dialogs

    func exportImageDialog() { ExportDialogs.image(window: self) }
    func exportStructureDialog() { ExportDialogs.structure(window: self) }
    func exportAnimationDialog() { ExportDialogs.animation(window: self) }
    func exportTableDialog() { ExportDialogs.table(window: self) }
}

/// One entry per supported format.
struct MolFormat: Sendable, Hashable {
    let name: String
    let extensions: [String]
    let canWrite: Bool
    var ext: String { extensions[0] }

    static let all: [MolFormat] = [
        MolFormat(name: "Gaussian Input", extensions: ["gjf", "com"], canWrite: true),
        MolFormat(name: "Calculation Output", extensions: ["log", "out"], canWrite: false),
        MolFormat(name: "Formatted Checkpoint", extensions: ["fchk", "fch"], canWrite: false),
        MolFormat(name: "Cube", extensions: ["cube", "cub"], canWrite: false),
        MolFormat(name: "XYZ", extensions: ["xyz"], canWrite: true),
        MolFormat(name: "PDB", extensions: ["pdb", "ent"], canWrite: true),
        MolFormat(name: "PDBx/mmCIF", extensions: ["cif", "mmcif"], canWrite: false),
        MolFormat(name: "MDL Molfile", extensions: ["mol"], canWrite: true),
        MolFormat(name: "SD File", extensions: ["sdf", "sd"], canWrite: true),
        MolFormat(name: "CML", extensions: ["cml"], canWrite: true),
        MolFormat(name: "ORCA Input", extensions: ["inp"], canWrite: false),
        MolFormat(name: "Molden", extensions: ["molden", "input"], canWrite: false),
        MolFormat(name: "ORCA Hessian", extensions: ["hess"], canWrite: false),
        MolFormat(name: "AIM Wavefunction", extensions: ["wfn", "wfx"], canWrite: false),
        MolFormat(name: "GAMESS / NWChem / DIRAC Output", extensions: ["gamout", "gukout", "nwout", "diracout"], canWrite: false),
    ]
    static func forExtension(_ e: String) -> MolFormat? { all.first { $0.extensions.contains(e.lowercased()) } }
    static var openPatterns: [String] {
        all.flatMap(\.extensions).flatMap { ["*.\($0)", "*.\($0.uppercased())"] } + ["*.vibeview", "*.qcin", "*.in"]
    }
}

/// Opens files as documents, reporting failures in an alert.
@MainActor
enum DocumentOpener {
    @discardableResult
    static func open(_ url: URL, preferring: MainWindow? = nil) -> MainWindow? {
        debugLog("open \(url.path)")
        if let existing = MainWindow.windows.first(where: { $0.editor.fileURL?.standardizedFileURL == url.standardizedFileURL }) {
            existing.present(); return existing
        }
        do {
            let loaded = try IOBridge.read(url: url)
            RecentFiles.add(url)
            if let w = preferring ?? MainWindow.focused, w.isBlank {
                w.load(loaded, url: url)
                return w
            }
            let w = MainWindow.new(molecule: loaded.molecule, result: loaded.result, wavefunction: loaded.wavefunction, fileURL: url)
            w.editor.markSaved()
            return w
        } catch {
            Dialogs.alert(window: MainWindow.focused?.window, "“\(url.lastPathComponent)” could not be opened.",
                          detail: (error as? LocalizedError)?.errorDescription ?? "\(error)")
            return nil
        }
    }

    static func openOrSession(_ url: URL, preferring: MainWindow? = nil) {
        if url.pathExtension.lowercased() == "vibeview" { SessionStore.open(url, window: MainWindow.focused?.window) }
        else { open(url, preferring: preferring) }
    }
}
