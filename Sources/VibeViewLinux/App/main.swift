// GtkApplication entry point, menu bar, accelerators, theme and app-wide CSS.
// Linux counterpart of VibeViewApp/Shell/VibeViewApp.swift (VibeViewCommands + app delegate).
import Foundation
import CGtk
import CGtkShim
import MolCore
import MolRender
import MolCompute

@MainActor final class App {
    static let shared = App()
    var app: UnsafeMutablePointer<GtkApplication>!
    private(set) var appActions: ActionSet!
    /// Files given on the command line (opened on "open"; GLib parses them for us).
    private var launched = false

    func windowFocused(_ w: MainWindow) { AppMenus.shared.updateUndoLabels(w.editor) }

    func run(_ argv: [String]) -> Int32 {
        // VIBEVIEW_NON_UNIQUE=1 runs a separate instance (no D-Bus single-instance forwarding), e.g. for testing.
        var flags = G_APPLICATION_HANDLES_OPEN
        if AppEnv.isSet("NON_UNIQUE") { flags = GApplicationFlags(flags.rawValue | G_APPLICATION_NON_UNIQUE.rawValue) }
        app = gtk_application_new(AppInfo.applicationID, flags)
        g_set_application_name(AppInfo.name)
        Signal.void(raw(app)!, "startup") { [weak self] in self?.startup() }
        Signal.void(raw(app)!, "activate") { [weak self] in self?.activate() }
        // open: (GApplication*, GFile**, gint, gchar*, gpointer)
        let openThunk: @convention(c) (Ptr?, UnsafeMutablePointer<OpaquePointer?>?, Int32, UnsafePointer<CChar>?, Ptr?) -> Void = { _, files, n, _, _ in
            var urls: [URL] = []
            for i in 0..<Int(n) {
                guard let f = files?[i], let p = g_file_get_path(f) else { continue }
                urls.append(URL(fileURLWithPath: String(cString: p)))
                g_free(p)
            }
            MainActor.assumeIsolated { App.shared.open(urls) }
        }
        vv_signal_connect(raw(app)!, "open", unsafeBitCast(openThunk, to: GCallback.self), nil, nil)

        let cargs = argv.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var ptrs = cargs
        let status = ptrs.withUnsafeMutableBufferPointer { buf in
            g_application_run(UnsafeMutablePointer(OpaquePointer(app)), Int32(argv.count), buf.baseAddress)
        }
        g_object_unref(app)
        return status
    }

    private func startup() {
        // GTK has called setlocale(LC_ALL, "") by now. Keep the user's language for GTK's own texts, but format and
        // parse numbers the C way: on Linux String(format:) / strtod follow LC_NUMERIC, so a locale with a decimal
        // comma (it_IT, de_DE, fr_FR…) would write "1,5" into Gaussian/ORCA/XYZ files and break them.
        setlocale(LC_NUMERIC, "C")
        UserShellPath.warmUp()   // read the PATH of the user's shell (programs set up in ~/.bashrc)
        vv_install_main_queue_bridge()
        AppTheme.detect()
        AppStyle.load()
        InterfaceStyle.apply()   // Preferences ▸ General ▸ Interface (Classic / Graphite)
        installAppActions()
        AppMenus.shared.build()
        gtk_application_set_menubar(app, AppMenus.shared.menubar.model)
        AppMenus.shared.installAccelerators(app)
        RecentFiles.onChange = { AppMenus.shared.rebuildRecent() }
        MainLoop.every(0.5) { AppMenus.shared.syncFocusedState(); return true }
        AgentFeatureWiring.install()   // layers, 2D drawing and panel flags for agent requests
        AgentServer.shared.sync()   // Preferences ▸ Agents (off by default)
        Signal.void(raw(app)!, "shutdown") { AgentServer.shared.stop() }
    }

    private func activate() {
        if let w = MainWindow.focused ?? MainWindow.windows.last { w.present(); return }
        _ = MainWindow.new()
    }

    func open(_ urls: [URL]) {
        for u in urls { DocumentOpener.openOrSession(u) }
        if MainWindow.windows.isEmpty { _ = MainWindow.new() }
    }

    private func installAppActions() {
        let a = ActionSet(map: raw(app)!)
        appActions = a
        a.add("new") { _ = MainWindow.new() }
        a.add("open") {
            if let w = MainWindow.focused { w.openDialog(); return }
            Dialogs.open(window: nil, title: "Open", patterns: MolFormat.openPatterns, filterName: "Structures and calculation outputs") { url in
                if let url { DocumentOpener.openOrSession(url) }
            }
        }
        a.add("open-session") { SessionStore.openPanel(window: MainWindow.focused?.window) }
        a.add("quit") { App.shared.quit() }
        a.add("preferences") { PreferencesWindow.present(parent: MainWindow.focused?.window) }
        a.add("about") { AboutDialog.present(parent: MainWindow.focused?.window) }
        a.add("shortcuts") { ShortcutsWindow.present(parent: MainWindow.focused?.window) }
        a.add("clear-recent") { RecentFiles.clear() }
        // Parameterized: app.open-recent::/path/to/file
        let t = g_variant_type_new("s")
        let recent = raw(g_simple_action_new("open-recent", t))!
        g_variant_type_free(t)
        Signal.pointer(recent, "activate") { param in
            guard let param else { return }
            let s = String(cString: g_variant_get_string(OpaquePointer(param), nil))
            DocumentOpener.openOrSession(URL(fileURLWithPath: s))
        }
        g_action_map_add_action(cast(raw(app)!), cast(recent))
        g_object_unref(recent)
    }

    /// Close every window (each asks about unsaved changes), then quit when none is left.
    func quit() {
        let wins = MainWindow.windows
        if wins.isEmpty { g_application_quit(UnsafeMutablePointer(OpaquePointer(app))); return }
        for w in wins { gtk_window_close(cast(w.window)) }
        MainLoop.after(0.2) {
            if MainWindow.windows.isEmpty { g_application_quit(UnsafeMutablePointer(OpaquePointer(self.app))) }
        }
    }
}

// MARK: - Menus

@MainActor final class AppMenus {
    static let shared = AppMenus()
    let menubar = Menu()
    private var recentMenu: Menu?
    private var undoSection: Menu?
    private var lastUndo: (String?, String?) = ("?", "?")

    func build() {
        let m = menubar
        m.submenu("_File") { f in
            f.section { s in
                s.item("New", "app.new")
                s.item("Open…", "app.open")
                let r = Menu()
                self.recentMenu = r
                g_menu_append_submenu(s.menu, "Open Recent", r.model)
                s.item("Find Molecule by Name…", "win.find-by-name")
                s.item("Identify Structure (PubChem)", "win.identify")
            }
            f.section { s in
                s.item("Save", "win.save")
                s.item("Save As…", "win.save-as")
            }
            f.section { s in
                s.item("Add Layer…", "win.add-layer")
                s.item("Save Session…", "win.save-session")
                s.item("Open Session…", "app.open-session")
                s.submenu("Export") { e in
                    e.item("Structure…", "win.export-structure")
                    e.item("Image…", "win.export-image")
                    e.item("Animation (GIF / MP4)…", "win.export-animation")
                    e.item("Table (CSV)…", "win.export-table")
                }
            }
            f.section { s in
                s.item("Preferences", "app.preferences")
            }
            f.section { s in
                s.item("Close Window", "win.close")
                s.item("Quit", "app.quit")
            }
        }
        m.submenu("_Edit") { e in
            let u = Menu()
            self.undoSection = u
            u.item("Undo", "win.undo")
            u.item("Redo", "win.redo")
            g_menu_append_section(e.menu, nil, u.model)
            e.section { s in
                s.item("Copy Image", "win.copy-image")
            }
            e.section { s in
                s.item("Select All Atoms", "win.select-all")
                s.item("Invert Selection", "win.invert-selection")
                s.item("Delete Selected Atoms", "win.delete-selection")
            }
        }
        m.submenu("_View") { v in
            v.section { s in s.item("Command Palette…", "win.palette") }
            v.section { s in
                s.submenu("Style") { st in
                    st.section { x in x.item("Auto (Cartoon for Proteins)", "win.style::auto") }
                    st.section { x in for r in RenderStyle.allCases { x.item(r.title, "win.style::\(r.rawValue)") } }
                    st.section { x in
                        x.item("Cartoon Colored by Chain", "win.cartoon-chain")
                        x.item("Cartoon Hides Water", "win.cartoon-water")
                    }
                }
                s.submenu("Labels") { l in for lm in LabelMode.menuCases { l.item(lm.title, "win.labels::\(lm.rawValue)") } }
                s.submenu("Material") { l in for mp in MaterialPreset.allCases { l.item(mp.rawValue.capitalized, "win.material::\(mp.rawValue)") } }
                s.submenu("Look") { l in
                    for lk in RenderLook.allCases { l.item(lk.title, "win.look::\(lk.rawValue)") }
                }
            }
            v.section { s in
                s.item("Show Hydrogens", "win.hydrogens")
                s.item("Color by Charge", "win.charge-colors")
                s.item("Ambient Occlusion", "win.ambient-occlusion")
                s.item("Shadows", "win.shadows")
                s.item("Outline", "win.outline")
                s.item("Depth Cueing", "win.depth-cue")
                s.item("Orthographic Projection", "win.orthographic")
                s.item("Calculation Info", "win.calc-info")
            }
            v.section { s in
                s.item("Fit to Window", "win.fit")
                s.submenu("Look Along") { l in
                    l.section { x in
                        for sv in [StandardView.front, .back, .left, .right, .top, .bottom] { x.item(sv.rawValue.capitalized, "win.look-along::\(sv.rawValue)") }
                    }
                    l.section { x in
                        x.item("X Axis", "win.look-along::alongX")
                        x.item("Y Axis", "win.look-along::alongY")
                        x.item("Z Axis", "win.look-along::alongZ")
                    }
                }
            }
            v.section { s in
                s.item("Library", "win.show-library")
                s.item("Inspector", "win.show-inspector")
                s.item("Command Line", "win.show-console")
                s.item("Results", "win.show-results")
                s.item("Show Z-Matrix", "win.show-zmatrix")
                s.item("Layers", "win.show-layers")
                s.item("2D Drawing & SMILES", "win.show-drawing")
            }
        }
        m.submenu("_Structure") { st in
            st.section { s in for t in EditorTool.allCases { s.item(t.title + " Tool", "win.tool::\(t.rawValue)") } }
            st.section { s in
                s.item("Add Hydrogens", "win.add-hydrogens")
                s.item("Remove Hydrogens", "win.remove-hydrogens")
                s.item("Clean Up Geometry", "win.clean-up")
                s.item("Optimize with xtb", "win.optimize-xtb")
            }
            st.section { s in
                s.item("Invert Through Center", "win.invert")
                s.item("Mirror Through XY Plane", "win.mirror")
                s.item("Center at Origin", "win.center")
                s.item("Rebuild Bonds", "win.rebuild-bonds")
            }
            st.section { s in
                s.item("From Z-Matrix…", "win.from-zmatrix")
                s.item("Edit in 2D Editor", "win.draw-edit")
                s.item("Structure from SMILES…", "win.smiles-entry")
            }
        }
        m.submenu("_Calculate") { c in
            c.section { s in
                s.item("New Calculation…", "win.new-calculation")
                s.item("Optimize with xtb", "win.optimize-xtb")
                s.item("xtb Settings…", "win.xtb-settings")
            }
            c.section { s in
                s.item("Compute Wavefunction (xtb)", "win.wavefunction-xtb")
                s.item("Compute Wavefunction (ORCA)…", "win.wavefunction-orca")
            }
            c.section { s in s.item("Show Job Queue", "win.job-queue") }
        }
        m.submenu("_Help") { h in
            h.item("Keyboard Shortcuts", "app.shortcuts")
            h.item("About \(AppInfo.name)", "app.about")
        }
        rebuildRecent()
    }

    func rebuildRecent() {
        guard let r = recentMenu else { return }
        g_menu_remove_all(r.menu)
        let files = RecentFiles.all
        let sec = Menu()
        for u in files {
            let item = g_menu_item_new(u.lastPathComponent, nil)
            g_menu_item_set_action_and_target_value(item, "app.open-recent", g_variant_new_string(u.path))
            g_menu_append_item(sec.menu, item)
            g_object_unref(UnsafeMutableRawPointer(item))
        }
        if files.isEmpty {
            sec.item("No Recent Files", "app.no-recent")
        }
        g_menu_append_section(r.menu, nil, sec.model)
        g_object_unref(UnsafeMutableRawPointer(sec.menu))
        if !files.isEmpty {
            let c = Menu(); c.item("Clear Menu", "app.clear-recent")
            g_menu_append_section(r.menu, nil, c.model)
            g_object_unref(UnsafeMutableRawPointer(c.menu))
        }
    }

    /// "Undo Add Carbon" / "Redo …" labels for the focused window.
    func updateUndoLabels(_ e: EditorModel) {
        guard let u = undoSection else { return }
        let state = (e.undoActionName, e.redoActionName)
        guard state != lastUndo else { return }
        lastUndo = state
        g_menu_remove_all(u.menu)
        u.item("Undo" + (e.undoActionName.map { " " + $0 } ?? ""), "win.undo")
        u.item("Redo" + (e.redoActionName.map { " " + $0 } ?? ""), "win.redo")
    }

    func syncFocusedState() {
        if let w = MainWindow.focused { updateUndoLabels(w.editor) }
    }

    /// Accelerators: the macOS shortcuts with Ctrl in place of ⌘.
    static let accelerators: [(String, String)] = [
        ("app.new", "<Control>n"), ("app.open", "<Control>o"), ("win.find-by-name", "<Control>l"), ("win.identify", "<Control><Shift>l"),
        ("win.save", "<Control>s"), ("win.save-as", "<Control><Shift>s"),
        ("win.save-session", "<Control><Alt>s"), ("app.open-session", "<Control><Alt>o"),
        ("win.export-image", "<Control><Shift>e"), ("win.close", "<Control>w"), ("app.quit", "<Control>q"),
        ("app.preferences", "<Control>comma"), ("app.shortcuts", "<Control>question"),
        ("win.undo", "<Control>z"), ("win.redo", "<Control><Shift>z"),
        ("win.copy-image", "<Control><Shift><Alt>c"), ("win.select-all", "<Control><Alt>a"),
        ("win.invert-selection", "<Control><Shift>i"),
        ("win.palette", "<Control>k"), ("win.fit", "<Control>0"),
        ("win.hydrogens", "<Control><Alt>h"),
        ("win.show-library", "<Control><Alt>l"), ("win.show-inspector", "<Control><Alt>i"),
        ("win.show-console", "<Control><Shift>c"), ("win.show-results", "<Control><Alt>r"),
        ("win.add-layer", "<Control><Shift>a"), ("win.show-layers", "<Control><Alt>y"),
        ("win.show-zmatrix", "<Control><Alt>z"), ("win.show-drawing", "<Control><Alt>d"),
        ("win.add-hydrogens", "<Control><Shift>h"), ("win.remove-hydrogens", "<Control><Shift><Alt>h"),
        ("win.optimize-xtb", "<Control><Alt>k"), ("win.clean-up", "<Control><Shift>k"),
        ("win.new-calculation", "<Control><Alt>c"), ("win.xtb-settings", "<Control><Alt>x"), ("win.job-queue", "<Control><Alt>j"),
    ]

    func installAccelerators(_ app: UnsafeMutablePointer<GtkApplication>) {
        for (a, k) in Self.accelerators { vv_set_accel(app, a, k) }
        for t in EditorTool.allCases { vv_set_accel(app, "win.tool::\(t.rawValue)", "<Control>\(t.shortcutDigit)") }
        for s in RenderStyle.allCases { vv_set_accel(app, "win.style::\(s.rawValue)", "<Control><Alt>\(s.shortcut)") }
    }

    /// Human-readable accelerator for the palette and the shortcuts window ("Ctrl+Shift+S").
    static func label(for action: String) -> String? {
        var accel: String? = accelerators.first { $0.0 == action }?.1
        if accel == nil, action.hasPrefix("win.tool::"), let t = EditorTool(rawValue: String(action.dropFirst(10))) { accel = "<Control>\(t.shortcutDigit)" }
        guard let a = accel else { return nil }
        var key: UInt32 = 0
        var mods = GdkModifierType(rawValue: 0)
        guard gtk_accelerator_parse(a, &key, &mods) != 0 else { return nil }
        guard let l = gtk_accelerator_get_label(key, mods) else { return nil }
        defer { g_free(l) }
        return String(cString: l)
    }
}

extension RenderLook {
    var title: String {
        switch self { case .studio: "Studio"; case .whitePaper: "White Paper"; case .darkStage: "Dark Stage"; case .illustration: "Illustration" }
    }
}

// MARK: - Keyboard shortcuts window

@MainActor enum ShortcutsWindow {
    static func present(parent: Ptr?) {
        let s = SheetWindow(parent: parent, title: "Keyboard Shortcuts", width: 560, height: 640, modal: false)
        let grid = Gtk.grid(rowSpacing: 4, columnSpacing: 24)
        var row: Int32 = 0
        func header(_ t: String) {
            let l = Gtk.markup("<b>\(esc(t))</b>")
            W(l).margins(top: row == 0 ? 0 : 10)
            Gtk.attach(grid, l, 0, row, 2); row += 1
        }
        func line(_ title: String, _ keys: String?) {
            guard let keys else { return }
            Gtk.attach(grid, Gtk.label(title), 0, row)
            let k = Gtk.label(keys, css: "dim-label")
            Gtk.attach(grid, k, 1, row); row += 1
        }
        let L = AppMenus.label
        header("Files")
        line("New window", L("app.new")); line("Open", L("app.open")); line("Find molecule by name", L("win.find-by-name")); line("Identify structure", L("win.identify"))
        line("Save", L("win.save")); line("Save as", L("win.save-as")); line("Save session", L("win.save-session"))
        line("Open session", L("app.open-session")); line("Export image", L("win.export-image"))
        line("Close window", L("win.close")); line("Quit", L("app.quit")); line("Preferences", L("app.preferences"))
        header("Editing")
        line("Undo", L("win.undo")); line("Redo", L("win.redo")); line("Select all atoms", L("win.select-all"))
        line("Invert selection", L("win.invert-selection")); line("Delete selection", "Delete / Backspace (in the 3-D view)")
        line("Add hydrogens", L("win.add-hydrogens")); line("Remove hydrogens", L("win.remove-hydrogens"))
        line("Clean up geometry (force field)", L("win.clean-up")); line("Optimize with xtb", L("win.optimize-xtb"))
        header("Tools")
        for t in EditorTool.allCases { line(t.title, L("win.tool::\(t.rawValue)")) }
        header("View")
        line("Command palette", L("win.palette")); line("Fit to window", L("win.fit"))
        line("Styles", "Ctrl+Alt+1 … 5"); line("Show hydrogens", L("win.hydrogens"))
        line("Library", L("win.show-library")); line("Inspector", L("win.show-inspector"))
        line("Command line", L("win.show-console")); line("Results", L("win.show-results"))
        line("Layers", L("win.show-layers")); line("Add layer", L("win.add-layer"))
        line("2D drawing & SMILES", L("win.show-drawing"))
        header("Calculate")
        line("New calculation", L("win.new-calculation")); line("xtb settings", L("win.xtb-settings")); line("Job queue", L("win.job-queue"))
        header("3-D view")
        line("Orbit / zoom / pan", "Drag · scroll · right- or middle-drag")
        line("Deselect", "Escape")
        Gtk.append(s.content, Gtk.scrolled(grid))
        W(grid).vexpand()
        s.addButton("Close", suggested: true) { s.close() }
        s.present()
    }
}

// MARK: - Theme

extension AppTheme {
    nonisolated(unsafe) private static var settings: UnsafeMutablePointer<GSettings>?

    /// GNOME's color-scheme (when the schema exists), else GTK's prefer-dark setting / GTK_THEME.
    @MainActor static func detect() {
        let src = g_settings_schema_source_get_default()
        if let schema = g_settings_schema_source_lookup(src, "org.gnome.desktop.interface", 1) {
            let hasKey = g_settings_schema_has_key(schema, "color-scheme") != 0
            g_settings_schema_unref(schema)
            if hasKey, let s = g_settings_new("org.gnome.desktop.interface") {
                settings = s
                readGSettings()
                Signal.pointer(raw(s)!, "changed::color-scheme") { _ in
                    MainActor.assumeIsolated { readGSettings(); applyToEditors() }
                }
                return
            }
        }
        if let t = ProcessInfo.processInfo.environment["GTK_THEME"], t.lowercased().contains("dark") { systemDark = true; applyInterfaceStyle(); return }
        if let gs = gtk_settings_get_default() {
            var v = GValue()
            g_value_init(&v, GType(5 << 2))   // G_TYPE_BOOLEAN
            g_object_get_property(cast(raw(gs)), "gtk-application-prefer-dark-theme", &v)
            systemDark = g_value_get_boolean(&v) != 0
            g_value_unset(&v)
        }
        applyInterfaceStyle()
    }

    nonisolated(unsafe) private static var systemDark = false

    /// Preferences ▸ General ▸ Interface: Graphite keeps the dark theme whatever the system says; Classic follows it.
    @MainActor static func applyInterfaceStyle() {
        prefersDark = systemDark || InterfaceStyle.current == .graphite
        if let gs = gtk_settings_get_default() {
            var v = GValue()
            g_value_init(&v, GType(5 << 2))
            g_value_set_boolean(&v, prefersDark ? 1 : 0)
            g_object_set_property(cast(raw(gs)), "gtk-application-prefer-dark-theme", &v)
            g_value_unset(&v)
        }
    }

    @MainActor private static func readGSettings() {
        guard let s = settings, let c = g_settings_get_string(s, "color-scheme") else { return }
        systemDark = String(cString: c) == "prefer-dark"
        g_free(c)
        applyInterfaceStyle()
    }

    /// Follow a light/dark switch in every open viewport (custom black/white backgrounds stay).
    @MainActor static func applyToEditors() {
        let t: RenderTheme = prefersDark ? .dark : .light
        for e in EditorRegistry.live where e.renderOptions.theme != t && (e.renderOptions.theme == .light || e.renderOptions.theme == .dark) {
            e.renderOptions.theme = t
        }
        FragmentThumbnails.clear()
    }
}

// MARK: - CSS

@MainActor enum AppStyle {
    static func load() {
        var css = """
        .element-button { font-weight: bold; min-width: 34px; }
        .vv-tile { padding: 0; min-height: 30px; border-radius: 7px; font-weight: 600; border: 1px solid alpha(currentColor, 0.18); }
        .vv-tile.selected { border: 2px solid @accent_color; }
        .vv-notif-badge { background: #3584e4; color: #ffffff; border-radius: 8px; font-size: 9px;
            font-weight: 700; min-width: 14px; min-height: 14px; padding: 0 3px; margin: 2px; }
        .vv-notif-badge.error { background: #e01b24; color: #ffffff; }
        .vv-notif-row { padding: 6px 4px; border-radius: 6px; }
        .vv-notif-row.unread { background: alpha(#3584e4, 0.10); }
        .vv-notif-row.ok .vv-notif-icon { color: #2ec27e; }
        .vv-notif-row.warn .vv-notif-icon { color: #e5a50a; }
        .vv-notif-row.error .vv-notif-icon { color: #e01b24; }
        .vv-ptable-cell { padding: 0; min-width: 32px; min-height: 32px; border-radius: 4px; border: 2px solid transparent; }
        .vv-ptable-cell.selected { border-color: @accent_color; }
        .vv-ptable-cell label.z { font-size: 7px; }
        .vv-ptable-cell label.sym { font-size: 12px; font-weight: 600; }
        .vv-ptable-cell.light-bg label { color: #121212; }
        .vv-ptable-cell.light-bg label.z { color: rgba(0,0,0,0.7); }
        .vv-ptable-cell.light-bg { box-shadow: inset 0 0 0 1px rgba(0,0,0,0.22); }
        .vv-ptable-cell.dark-bg label { color: #fff; }
        .vv-layer-row { background-color: alpha(currentColor, 0.04); border-radius: 8px; padding: 4px 6px; }
        .vv-card { background-color: alpha(@theme_bg_color, 0.92); color: @theme_fg_color; border-radius: 10px; padding: 6px 10px;
                   border: 1px solid alpha(currentColor, 0.12); box-shadow: 0 2px 8px alpha(black, 0.18); }
        .vv-card.vv-layers-card { background-color: alpha(@theme_bg_color, 0.94); }
        .vv-pill { background-color: alpha(@theme_bg_color, 0.92); color: @theme_fg_color; border-radius: 999px; padding: 4px 12px;
                   border: 1px solid alpha(currentColor, 0.12); }
        .vv-hint { background-color: alpha(@theme_bg_color, 0.94); color: @theme_fg_color; border-radius: 14px; padding: 24px;
                   border: 1px solid alpha(currentColor, 0.12); box-shadow: 0 4px 18px alpha(black, 0.18); }
        .vv-statusbar { padding: 3px 10px; font-size: 0.85em; }
        .vv-statusbar label { color: alpha(currentColor, 0.72); }
        .vv-statusbar label.accent { color: @accent_color; }
        .vv-sidebar { background-color: @sidebar_bg_color; }
        .vv-section-title { font-weight: bold; font-size: 0.85em; color: alpha(currentColor, 0.6); margin-top: 6px; }
        .vv-heading { font-weight: bold; font-size: 1.05em; }
        .vv-caption { font-size: 0.85em; color: alpha(currentColor, 0.65); }
        .vv-fragment-row { padding: 2px 6px; border-radius: 6px; }
        .vv-fragment-row.selected label { color: @accent_color; font-weight: 600; }
        .vv-group-tile { padding: 2px; border-radius: 6px; background-color: alpha(currentColor, 0.06); border: 1.5px solid transparent; }
        .vv-group-tile.selected { background-color: alpha(@accent_color, 0.18); border-color: @accent_color; }
        .vv-group-tile label.title { font-size: 10px; font-weight: 600; }
        .vv-group-tile label.sub { font-size: 8px; color: alpha(currentColor, 0.6); }
        .vv-console { font-family: monospace; font-size: 11.5px; }
        .vv-console-entry { font-family: monospace; font-size: 12px; }
        .vv-palette-row { padding: 4px 8px; border-radius: 8px; }
        .vv-palette-row .sub { font-size: 0.85em; color: alpha(currentColor, 0.6); }
        .vv-palette-row .meta { font-size: 0.85em; color: alpha(currentColor, 0.6); }
        .vv-palette-row.disabled { opacity: 0.45; }
        .vv-palette-entry { font-size: 1.2em; padding: 6px; }
        .vv-hint-section { padding: 8px 10px; border-top: 1px solid alpha(currentColor, 0.12); }

        """
        for cat in ElementInfo.Category.allCases {
            css += ".vv-cat-\(cat.rawValue) { background-image: none; background-color: \(cat.hex); }\n"
            css += ".vv-cat-\(cat.rawValue):hover { background-color: shade(\(cat.hex), 1.08); }\n"
        }
        for z in 1...118 {
            let c = ElementInfo.rgb(z)
            let r = Int(c.r * 255), g = Int(c.g * 255), b = Int(c.b * 255)
            css += ".vv-el-\(z) { background-image: none; background-color: rgba(\(r),\(g),\(b),0.30); }\n"
            css += ".vv-elfull-\(z) { background-image: none; background-color: rgba(\(r),\(g),\(b),0.92); }\n"
        }
        vv_load_css(css)
    }
}

// MARK: - Entry point

let cliArgs = CommandLine.arguments
if cliArgs.contains("--version") || cliArgs.contains("-v") {
    print("\(AppInfo.name) \(AppInfo.version)")
    exit(0)
}
if cliArgs.contains("--help") || cliArgs.contains("-h") {
    print("""
    Usage: VibeView [FILE…]

    Molecular viewer and editor for structures and quantum-chemistry outputs
    (Gaussian, ORCA, Q-Chem, xtb, XYZ, PDB, MOL/SDF, CML, cube, fchk, Molden, .vibeview sessions).

    Options:
      -h, --help       Show this help and exit
      -v, --version    Print the version and exit

    Environment: VIBEVIEW_DEBUG_IO=1 logs file loading, VIBEVIEW_PERF=1 logs timings.
    """)
    exit(0)
}
// GLib would reject unknown options: pass only the program name and the files.
var gtkArgs = [cliArgs.first ?? "VibeView"]
for a in cliArgs.dropFirst() where !a.hasPrefix("-") || FileManager.default.fileExists(atPath: a) { gtkArgs.append(a) }
let status = MainActor.assumeIsolated { App.shared.run(gtkArgs) }
exit(status)
