// Spotlight-style command palette (Ctrl+K): every command, element and fragment, fuzzy-matched, recent first.
// Linux port of VibeViewApp/Palette/{CommandPaletteView,PaletteCatalog,PaletteCommand}.swift and Shell/AppCommandCatalog.swift.
import Foundation
import CGtk
import MolCore
import MolBuild
import MolRender

struct PaletteCommand {
    var id: String
    var title: String
    var subtitle: String? = nil
    var icon: String
    var category: String
    var keywords: [String] = []
    var shortcut: String? = nil
    var isEnabled: Bool = true
    var perform: @MainActor () -> Void
}

@MainActor
enum AppCommandCatalog {
    static func commands(window w: MainWindow) -> [PaletteCommand] {
        let e = w.editor
        let has = !e.molecule.atoms.isEmpty
        func c(_ id: String, _ title: String, _ icon: String, _ cat: String, _ action: String? = nil, kw: [String] = [],
               enabled: Bool = true, _ run: @escaping @MainActor () -> Void) -> PaletteCommand {
            PaletteCommand(id: "action." + id, title: title, icon: icon, category: cat, keywords: kw,
                           shortcut: action.flatMap { AppMenus.label(for: $0) }, isEnabled: enabled, perform: run)
        }
        var out: [PaletteCommand] = [
            c("open", "Open…", "document-open-symbolic", "File", "app.open") { w.openDialog() },
            c("new", "New Structure", "document-new-symbolic", "File", "app.new") { _ = MainWindow.new() },
            c("save", "Save", "document-save-symbolic", "File", "win.save") { w.save() },
            c("saveas", "Save As…", "document-save-as-symbolic", "File", "win.save-as") { w.saveAs() },
            c("pubchem", "Find Molecule by Name…", "web-browser-symbolic", "File", "win.find-by-name",
              kw: ["pubchem", "download", "smiles", "cid", "name", "search"]) { w.showNameLookup() },
            c("session", "Save Session…", "document-save-symbolic", "File", "win.save-session") { SessionStore.save(e, window: w.window) },
            c("opensession", "Open Session…", "document-open-symbolic", "File", "app.open-session") { SessionStore.openPanel(window: w.window) },
            c("export", "Export Image…", "image-x-generic-symbolic", "File", "win.export-image", kw: ["png", "tiff", "picture", "render"]) { w.exportImageDialog() },
            c("exportstructure", "Export Structure…", "document-send-symbolic", "File", enabled: has) { w.exportStructureDialog() },
            c("exportanim", "Export Animation…", "video-x-generic-symbolic", "File", kw: ["gif", "mp4", "movie"], enabled: has) { w.exportAnimationDialog() },
            c("exporttable", "Export Table (CSV)…", "x-office-spreadsheet-symbolic", "File", enabled: e.result != nil) { w.exportTableDialog() },
            c("copyimage", "Copy Image", "edit-copy-symbolic", "Edit", "win.copy-image") { e.copyImage(widget: w.window) },
            c("undo", "Undo" + (e.undoActionName.map { " " + $0 } ?? ""), "edit-undo-symbolic", "Edit", "win.undo", enabled: e.canUndo) { e.undo() },
            c("redo", "Redo" + (e.redoActionName.map { " " + $0 } ?? ""), "edit-redo-symbolic", "Edit", "win.redo", enabled: e.canRedo) { e.redo() },
            c("selectall", "Select All Atoms", "edit-select-all-symbolic", "Edit", "win.select-all", enabled: has) { e.selectAll() },
            c("invertsel", "Invert Selection", "edit-select-symbolic", "Edit", "win.invert-selection", enabled: has) { e.invertSelection() },
            c("delete", "Delete Selected Atoms", "user-trash-symbolic", "Edit", enabled: !e.selection.isEmpty) { e.deleteSelection() },
            c("addh", "Add Hydrogens", "list-add-symbolic", "Structure", "win.add-hydrogens", kw: ["valence", "protonate"], enabled: has) { e.addHydrogens() },
            c("removeh", "Remove Hydrogens", "list-remove-symbolic", "Structure", "win.remove-hydrogens", enabled: has) { e.removeHydrogens() },
            c("cleanup", "Clean Up Geometry (Force Field)", "edit-clear-all-symbolic", "Structure", "win.clean-up",
              kw: ["uff", "relax", "minimize", "tidy"], enabled: has) { e.cleanUpGeometry() },
            c("xtb", "Optimize with xtb", "media-playback-start-symbolic", "Structure", "win.optimize-xtb",
              kw: ["gfn2", "semiempirical", "tight binding"], enabled: has) { e.optimizeWithXTB() },
            c("invert", "Invert Through Center", "object-flip-horizontal-symbolic", "Structure", enabled: has) { e.invertStructure() },
            c("mirror", "Mirror Through XY Plane", "object-flip-vertical-symbolic", "Structure", enabled: has) { e.mirrorStructure() },
            c("center", "Center at Origin", "find-location-symbolic", "Structure", enabled: has) { e.centerAtOrigin() },
            c("rebond", "Rebuild Bonds", "insert-link-symbolic", "Structure", kw: ["connectivity", "perceive"], enabled: has) { e.rebuildBonds() },
            c("zmatrix", "From Z-Matrix…", "format-justify-left-symbolic", "Structure", kw: ["internal coordinates"]) { w.showFromZMatrix() },
            c("calc", "New Calculation…", "accessories-calculator-symbolic", "Calculate", "win.new-calculation",
              kw: ["gaussian", "orca", "qchem", "q-chem", "xtb", "dft", "input"], enabled: has) { w.showCalcSetup() },
            c("wfnxtb", "Compute Wavefunction (xtb)", "applications-science-symbolic", "Calculate", "win.wavefunction-xtb",
              kw: ["orbitals", "molden", "homo", "lumo", "gfn2", "surfaces"], enabled: has) { e.computeWavefunctionXTB() },
            c("wfnorca", "Compute Wavefunction (ORCA)…", "applications-science-symbolic", "Calculate", "win.wavefunction-orca",
              kw: ["orbitals", "molden", "homo", "lumo", "dft", "b3lyp"], enabled: has) { e.computeWavefunctionORCA() },
            c("xtbsettings", "xtb Settings…", "preferences-system-symbolic", "Calculate", "win.xtb-settings") { w.showXTBSettings() },
            c("jobs", "Show Job Queue", "view-list-symbolic", "Calculate", "win.job-queue", kw: ["running", "log"]) { w.showJobQueue() },
            c("fit", "Fit to Window", "zoom-fit-best-symbolic", "View", "win.fit", kw: ["zoom", "reset"]) { e.fitView() },
            c("hydrogens", e.renderOptions.showHydrogens ? "Hide Hydrogens" : "Show Hydrogens", "view-reveal-symbolic", "View", "win.hydrogens") { e.toggleHydrogens() },
            c("charges", "Toggle Color by Charge", "color-select-symbolic", "View", kw: ["mulliken", "partial"]) { e.toggleChargeColors() },
            c("ao", "Toggle Ambient Occlusion", "weather-overcast-symbolic", "View", kw: ["ssao", "shadow"]) { e.toggleAmbientOcclusion() },
            c("depth", "Toggle Depth Cueing", "weather-fog-symbolic", "View", kw: ["fog"]) { e.toggleDepthCue() },
            c("ortho", "Toggle Orthographic Projection", "view-paged-symbolic", "View", kw: ["perspective"]) { e.toggleProjection() },
            c("inspector", e.showInspector ? "Hide Inspector" : "Show Inspector", "sidebar-show-right-symbolic", "View", "win.show-inspector") { e.showInspector.toggle() },
            c("library", e.showLibrary ? "Hide Library" : "Show Library", "sidebar-show-symbolic", "View", "win.show-library") { e.showLibrary.toggle() },
            c("console", e.showConsole ? "Hide Command Line" : "Show Command Line", "utilities-terminal-symbolic", "View", "win.show-console",
              kw: ["terminal", "shell", "console"]) { e.showConsole.toggle() },
            c("results", e.showResults ? "Hide Results" : "Show Results", "x-office-presentation-symbolic", "View", "win.show-results",
              enabled: e.result != nil) { e.showResults.toggle() },
            c("settings", "Preferences…", "preferences-system-symbolic", "App", "app.preferences", kw: ["settings", "paths", "programs"]) {
                PreferencesWindow.present(parent: w.window)
            },
            c("shortcuts", "Keyboard Shortcuts", "input-keyboard-symbolic", "App", "app.shortcuts") { ShortcutsWindow.present(parent: w.window) },
            c("about", "About \(AppInfo.name)", "help-about-symbolic", "App") { AboutDialog.present(parent: w.window) },
        ]
        out += DrawingPanel.paletteCommands(window: w)
        for t in EditorTool.allCases {
            out.append(c("tool." + t.rawValue, t.title + " Tool", t.icon, "Tools", "win.tool::\(t.rawValue)") { e.tool = t })
        }
        out.append(c("style.auto", "Style: Auto", "applications-graphics-symbolic", "View", kw: ["render", "display", "cartoon", "protein"]) { e.setAutoStyle() })
        for s in RenderStyle.allCases {
            var cmd = c("style." + s.rawValue, "Style: " + s.title, "applications-graphics-symbolic", "View", kw: ["render", "display"]) { e.setStyle(s) }
            cmd.shortcut = "Ctrl+Alt+\(s.shortcut)"
            out.append(cmd)
        }
        for l in LabelMode.menuCases {
            out.append(c("labels." + l.rawValue, "Labels: " + l.title, "format-text-bold-symbolic", "View") { e.setLabels(l) })
        }
        for m in MaterialPreset.allCases {
            out.append(c("material." + m.rawValue, "Material: " + m.rawValue.capitalized, "applications-graphics-symbolic", "View") { e.setMaterial(m) })
        }
        for l in RenderLook.allCases {
            out.append(c("look." + l.rawValue, "Look: " + l.title, "applications-graphics-symbolic", "View", kw: ["preset", "theme"]) { e.renderOptions.apply(l) })
        }
        for v in StandardView.allCases {
            out.append(c("view." + v.rawValue, "Look Along " + v.rawValue.replacingOccurrences(of: "along", with: "").capitalized,
                         "camera-photo-symbolic", "View", kw: ["orient", "camera"]) { e.standardView(v) })
        }
        return out + w.layerPaletteCommands() + PaletteCatalog.elementAndFragmentCommands(editor: e)
    }
}

enum PaletteCatalog {
    /// One command per element and per fragment.
    @MainActor static func elementAndFragmentCommands(editor: EditorModel) -> [PaletteCommand] {
        var cmds: [PaletteCommand] = []
        for el in Elements.all where el.atomicNumber > 0 {
            let z = el.atomicNumber
            cmds.append(PaletteCommand(
                id: "element.\(z)", title: "\(el.name) (\(el.symbol))", subtitle: "Atomic number \(z)",
                icon: "applications-science-symbolic", category: "Elements",
                keywords: [el.symbol, "\(z)", "element", "atom"],
                perform: { [weak editor] in editor?.payload = .element(z); editor?.tool = .build }))
        }
        for f in FragmentLibrary.all {
            let fid = f.id
            cmds.append(PaletteCommand(
                id: "fragment.\(fid)", title: f.name, subtitle: f.category.title,
                icon: "emblem-shared-symbolic", category: "Fragments",
                keywords: [f.category.title, "fragment", "group"],
                perform: { [weak editor] in editor?.payload = .fragment(fid); editor?.tool = .build }))
        }
        return cmds
    }
}

/// The palette window (one at a time).
@MainActor
final class CommandPalette {
    private static var current: CommandPalette?
    private static let recentKey = "palette.recentCommands"

    static func present(window: MainWindow) {
        if let c = current { c.close(); return }
        let p = CommandPalette(window: window)
        current = p
        p.show()
    }

    private struct Hit { var command: PaletteCommand; var titleMatches: [Int] }

    private let win: Ptr
    private let entry: Ptr
    private let list: Ptr
    private let scroller: Ptr
    private let empty: Ptr
    private let commands: [PaletteCommand]
    private var hits: [Hit] = []
    private var selection = 0
    private var closed = false

    private init(window: MainWindow) {
        commands = AppCommandCatalog.commands(window: window)
        win = raw(gtk_window_new())!
        gtk_window_set_transient_for(cast(win), cast(window.window))
        gtk_window_set_modal(cast(win), 1)
        gtk_window_set_decorated(cast(win), 0)
        gtk_window_set_resizable(cast(win), 0)
        gtk_window_set_default_size(cast(win), 560, -1)
        gtk_window_set_title(cast(win), "Command Palette")
        gtk_window_set_destroy_with_parent(cast(win), 1)

        entry = raw(gtk_search_entry_new())!
        gtk_search_entry_set_placeholder_text(cast(entry), "Type a command, element or fragment…")
        W(entry).css("vv-palette-entry").margin(10)
        list = Gtk.listBox()
        gtk_list_box_set_activate_on_single_click(cast(list), 1)
        W(list).css("navigation-sidebar")
        scroller = Gtk.scrolled(list, hpolicy: GTK_POLICY_NEVER)
        gtk_scrolled_window_set_propagate_natural_height(cast(scroller), 1)
        gtk_scrolled_window_set_max_content_height(cast(scroller), 420)
        empty = Gtk.label("No matching commands", xalign: 0.5, css: "dim-label")
        W(empty).margin(20).visible(false)
        let box = Gtk.vbox(0, [entry, Gtk.separator(), scroller, empty])
        W(box).size(560, -1)
        gtk_window_set_child(cast(win), cast(box))

        Signal.void(entry, "search-changed") { [weak self] in self?.update() }
        Signal.void(entry, "activate") { [weak self] in self?.run() }
        Signal.void(entry, "stop-search") { [weak self] in self?.close() }
        Signal.pointer(list, "row-activated") { [weak self] row in
            guard let self else { return }
            self.selection = Gtk.listRowIndex(row); self.run()
        }
        let keys = raw(gtk_event_controller_key_new())!
        gtk_event_controller_set_propagation_phase(cast(keys), GTK_PHASE_CAPTURE)
        Signal.key(keys, "key-pressed") { [weak self] kv, _, _ in
            guard let self else { return false }
            switch Int32(kv) {
            case GDK_KEY_Up: self.move(-1); return true
            case GDK_KEY_Down: self.move(1); return true
            case GDK_KEY_Page_Up: self.move(-8); return true
            case GDK_KEY_Page_Down: self.move(8); return true
            case GDK_KEY_Escape: self.close(); return true
            default: return false
            }
        }
        W(win).addController(keys)
        Signal.pointer(win, "notify::is-active") { [weak self] _ in
            guard let self, !self.closed else { return }
            if gtk_window_is_active(cast(self.win)) == 0 { MainLoop.after(0.05) { [weak self] in
                guard let self, !self.closed, gtk_window_is_active(cast(self.win)) == 0 else { return }
                self.close()
            } }
        }
        Signal.bool(win, "close-request") { [weak self] in
            self?.closed = true
            if CommandPalette.current === self { CommandPalette.current = nil }
            return false
        }
        update()
    }

    private func show() {
        gtk_window_present(cast(win))
        W(entry).grabFocus()
    }

    private func close() {
        guard !closed else { return }
        closed = true
        if CommandPalette.current === self { CommandPalette.current = nil }
        gtk_window_close(cast(win))
    }

    private func computeHits(_ query: String) -> [Hit] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            let recent = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
            let byID = Dictionary(commands.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let first = recent.compactMap { byID[$0] }
            let rest = commands.filter { !recent.contains($0.id) }
            return (first + rest).prefix(60).map { Hit(command: $0, titleMatches: []) }
        }
        var scored: [(Int, Hit)] = []
        for c in commands {
            var best: (Int, [Int])? = nil
            if let m = FuzzyMatch.score(q, c.title) { best = (m.score + 100, m.matched) }
            if best == nil {
                for k in c.keywords + [c.category] + (c.subtitle.map { [$0] } ?? []) {
                    if let m = FuzzyMatch.score(q, k) { best = (m.score, []); break }
                }
            }
            if let b = best { scored.append((b.0 + (c.isEnabled ? 0 : -500), Hit(command: c, titleMatches: b.1))) }
        }
        return scored.sorted { $0.0 > $1.0 }.prefix(60).map(\.1)
    }

    private func update() {
        hits = computeHits(Gtk.text(entry))
        selection = 0
        Gtk.listClear(list)
        for h in hits { Gtk.listAppend(list, row(h)) }
        W(empty).visible(hits.isEmpty)
        W(scroller).visible(!hits.isEmpty)
        Gtk.listSelect(list, hits.isEmpty ? nil : 0)
    }

    private func row(_ h: Hit) -> Ptr {
        let c = h.command
        let icon = Gtk.image(c.icon, pixelSize: 18)
        W(icon).size(22, -1)
        let set = Set(h.titleMatches)
        var markup = ""
        for (i, ch) in c.title.enumerated() { markup += set.contains(i) ? "<b>\(esc(String(ch)))</b>" : esc(String(ch)) }
        let title = Gtk.markup(markup)
        Gtk.ellipsize(title)
        let texts = Gtk.vbox(0, [title])
        if let s = c.subtitle { Gtk.append(texts, Gtk.label(s, css: "sub")) }
        W(texts).hexpand().valign(GTK_ALIGN_CENTER)
        let meta = Gtk.label(c.shortcut ?? c.category, css: "meta")
        let r = Gtk.hbox(10, [icon, texts, meta])
        W(r).css("vv-palette-row").size(-1, 36)
        if !c.isEnabled { W(r).css("disabled") }
        return r
    }

    private func move(_ d: Int) {
        guard !hits.isEmpty else { return }
        selection = max(0, min(hits.count - 1, selection + d))
        Gtk.listSelect(list, selection)
        if let row = Gtk.listRow(list, selection) {
            // Keep the selected row visible.
            var bounds = graphene_rect_t()
            if gtk_widget_compute_bounds(cast(row), cast(list), &bounds) != 0 {
                let adj = gtk_scrolled_window_get_vadjustment(cast(scroller))
                let top = Double(bounds.origin.y), bottom = top + Double(bounds.size.height)
                let v = gtk_adjustment_get_value(adj), page = gtk_adjustment_get_page_size(adj)
                if top < v { gtk_adjustment_set_value(adj, top) } else if bottom > v + page { gtk_adjustment_set_value(adj, bottom - page) }
            }
        }
    }

    private func run() {
        guard hits.indices.contains(selection) else { return }
        let c = hits[selection].command
        guard c.isEnabled else { Beep.play(); return }
        var recent = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        recent.removeAll { $0 == c.id }
        recent.insert(c.id, at: 0)
        UserDefaults.standard.set(Array(recent.prefix(6)), forKey: Self.recentKey)
        close()
        MainLoop.idle { c.perform() }
    }
}
