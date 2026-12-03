import Foundation
import CGtk
import CGtkShim
import MolBuild
import MolRender

// Linux port of VibeViewApp/Shell/PreferencesView.swift (General / Calculation / Programs) and AboutPanel.swift.
// Same UserDefaults keys as AppSettings on macOS.

@MainActor
enum PreferencesWindow {
    private static var window: Ptr?
    private static var stack: Ptr?

    /// Pages in sidebar order (0.5.2 Settings: General, Viewer, Proteins, Calculations, xtb, Programs, AI Agents).
    enum Page: String, CaseIterable {
        case general, viewer, proteins, calculations, xtb, programs, agents
        var title: String {
            switch self {
            case .general: "General"; case .viewer: "Viewer"; case .proteins: "Proteins"; case .calculations: "Calculations"
            case .xtb: "xtb"; case .programs: "Programs"; case .agents: "AI Agents"
            }
        }
        /// Words that find this page in the search box (as macOS SettingsSection.keywords).
        var keywords: [String] {
            switch self {
            case .general: ["interface", "graphite", "theme", "dark", "background", "colour", "color", "appearance"]
            case .viewer: ["style", "ball", "stick", "labels", "material", "ambient", "occlusion", "depth", "default", "auto"]
            case .proteins: ["protein", "cartoon", "chain", "water", "focus", "residue", "ligand", "contacts"]
            case .calculations: ["method", "basis", "processors", "memory", "gaussian", "orca"]
            case .xtb: ["xtb", "output", "folder", "log", "delete", "gfn"]
            case .programs: ["path", "executable", "gaussian", "orca", "qchem", "scratch", "molden", "formchk"]
            case .agents: ["mcp", "claude", "gemini", "codex", "ai", "agent", "socket"]
            }
        }
        func matches(_ q: String) -> Bool { title.lowercased().contains(q) || keywords.contains { $0.contains(q) } }
    }

    /// Index of the Programs page (for "set its path in Preferences ▸ Programs" links).
    static let programsPage: Int32 = Int32(Page.allCases.firstIndex(of: .programs)!)

    static func present(parent: Ptr?, page: Int32?) {
        present(parent: parent)
        if let page, Page.allCases.indices.contains(Int(page)) { show(Page.allCases[Int(page)]) }
    }

    /// Open on a page by name ("agents", "xtb"…); unknown names keep the current page.
    static func present(parent: Ptr?, pageName: String) {
        present(parent: parent)
        if let p = Page(rawValue: pageName.lowercased()) { show(p) }
    }

    private static func show(_ p: Page) {
        if let st = stack { gtk_stack_set_visible_child_name(cast(st), p.rawValue) }
    }

    static func present(parent: Ptr?) {
        if let w = window { if let parent { gtk_window_set_transient_for(cast(w), cast(parent)) }; gtk_window_present(cast(w)); return }
        let w = raw(gtk_window_new())!
        window = w
        gtk_window_set_title(cast(w), "Preferences")
        gtk_window_set_default_size(cast(w), 820, 580)
        if let parent { gtk_window_set_transient_for(cast(w), cast(parent)) }
        let st = raw(gtk_stack_new())!
        gtk_stack_set_transition_type(cast(st), GTK_STACK_TRANSITION_TYPE_CROSSFADE)
        var pages: [(Page, OpaquePointer?)] = []
        for p in Page.allCases {
            let child: Ptr = switch p {
            case .general: general()
            case .viewer: viewer()
            case .proteins: proteins()
            case .calculations: calculation()
            case .xtb: xtb()
            case .programs: programs()
            case .agents: AgentsPreferences.page(window: { window })
            }
            pages.append((p, gtk_stack_add_titled(cast(st), cast(child), p.rawValue, p.title)))
        }
        stack = st
        let sidebar = raw(gtk_stack_sidebar_new())!
        gtk_stack_sidebar_set_stack(cast(sidebar), cast(st))
        W(sidebar).vexpand()
        // Search: hide pages that don't match and show the first one that does.
        let search = raw(gtk_search_entry_new())!
        gtk_search_entry_set_placeholder_text(cast(search), "Search settings")
        W(search).margin(6)
        Signal.void(search, "search-changed") {
            let q = Gtk.text(search).trimmingCharacters(in: .whitespaces).lowercased()
            var first: Page?
            for (p, sp) in pages {
                let on = q.isEmpty || p.matches(q)
                gtk_stack_page_set_visible(sp, on ? 1 : 0)
                if on && first == nil { first = p }
            }
            let cur = gtk_stack_get_visible_child_name(cast(st)).map { String(cString: $0) }
            if let f = first, !(cur.flatMap(Page.init(rawValue:)).map { q.isEmpty || $0.matches(q) } ?? false) { show(f) }
        }
        let side = Gtk.vbox(0, [search, sidebar])
        W(side).size(190, -1)
        let body = Gtk.hbox(0, [side, Gtk.separator(true), st])
        W(st).hexpand().vexpand()
        gtk_window_set_child(cast(w), cast(body))
        Signal.bool(w, "close-request") { window = nil; stack = nil; JobQueue.shared.refreshAvailability(); return false }
        let key = raw(gtk_event_controller_key_new())!
        Signal.key(key, "key-pressed") { kv, _, _ in
            if kv == UInt32(GDK_KEY_Escape) { gtk_window_close(cast(w)); return true }
            return false
        }
        gtk_widget_add_controller(cast(w), cast(key))
        gtk_window_present(cast(w))
    }

    private static var d: UserDefaults { .standard }

    private static func page(_ child: Ptr) -> Ptr {
        let s = Gtk.scrolled(child, hpolicy: GTK_POLICY_NEVER)
        W(child).margin(18)
        W(s).vexpand().hexpand()
        return s
    }

    // MARK: General

    private static func general() -> Ptr {
        let f = FormGrid()
        f.section("Appearance")
        let styles = InterfaceStyle.allCases
        let iface = Gtk.dropdown(styles.map(\.title), selected: styles.firstIndex(of: InterfaceStyle.current) ?? 0) { i in
            guard styles.indices.contains(i) else { return }
            d.set(styles[i].rawValue, forKey: InterfaceStyle.key)
            InterfaceStyle.apply()
        }
        W(iface).halign(GTK_ALIGN_START)
        f.add("Interface", iface)
        f.add(nil, Gtk.label("Graphite: a flat dark workspace with a neutral accent and card panels.",
                             wrap: true, css: "vv-caption"))

        // Empty = follow the light/dark theme (as on macOS and Windows).
        let hex = d.string(forKey: AppSettings.backgroundColorKey) ?? ""
        let dialog = gtk_color_dialog_new()
        gtk_color_dialog_set_with_alpha(dialog, 0)
        let colorButton = raw(gtk_color_dialog_button_new(dialog))!
        var rgba = rgbaFromHex(hex.isEmpty ? "#1E2126" : hex)
        gtk_color_dialog_button_set_rgba(cast(colorButton), &rgba)
        let hexEntry = Gtk.entry(hex, placeholder: "follows the theme")
        gtk_editable_set_width_chars(cast(hexEntry), 14)
        var syncing = false
        var themeButton: Ptr!
        Signal.pointer(colorButton, "notify::rgba") { _ in
            guard !syncing, let c = gtk_color_dialog_button_get_rgba(cast(colorButton)) else { return }
            let h = String(format: "#%02X%02X%02X", Int((c.pointee.red * 255).rounded()), Int((c.pointee.green * 255).rounded()), Int((c.pointee.blue * 255).rounded()))
            d.set(h, forKey: AppSettings.backgroundColorKey)
            syncing = true; Gtk.setText(hexEntry, h); syncing = false
            W(themeButton).sensitive(true)
        }
        Gtk.onChanged(hexEntry) { t in
            guard !syncing else { return }
            let tt = t.trimmingCharacters(in: .whitespaces)
            if tt.isEmpty { d.set("", forKey: AppSettings.backgroundColorKey); W(themeButton).sensitive(false); return }
            guard parseHex(tt) != nil else { return }
            d.set(tt, forKey: AppSettings.backgroundColorKey)
            W(themeButton).sensitive(true)
            var c = rgbaFromHex(tt)
            syncing = true; gtk_color_dialog_button_set_rgba(cast(colorButton), &c); syncing = false
        }
        themeButton = Gtk.button("Use Theme Colour") { Gtk.setText(hexEntry, "") }
        W(themeButton).sensitive(!hex.isEmpty)
        f.add("Background for new windows", Gtk.hbox(8, [colorButton, hexEntry, themeButton]))
        f.add(nil, Gtk.label("Each window can also have its own background: Inspector ▸ Display ▸ Background.", xalign: 0, css: "vv-caption"))
        return page(f.widget)
    }

    // MARK: Viewer

    /// Defaults for new windows. These are the keys the editor reads (ViewKeys); before 0.5.2 the style and labels
    /// settings were written under keys nothing read, so they never applied (fixed here as on macOS).
    /// Settings ▸ Proteins (macOS PreferencesView.swift ProteinPrefs): defaults for new windows.
    private static func proteins() -> Ptr {
        let f = FormGrid()
        f.section("Cartoon")
        let colorings: [(CartoonColoring, String)] = [(.auto, "Auto (by chain for 2+ chains)"), (.chain, "By chain"),
                                                      (.secondaryStructure, "By secondary structure")]
        let cur = EditorModel.defaultRenderOptions().cartoonColoring
        let col = Gtk.dropdown(colorings.map(\.1), selected: colorings.firstIndex { $0.0 == cur } ?? 0) { i in
            if colorings.indices.contains(i) { d.set(colorings[i].0.rawValue, forKey: ViewKeys.cartoonColoring) }
        }
        W(col).halign(GTK_ALIGN_START)
        f.add("Colours", col)
        f.add(nil, Gtk.check("Show water as small spheres", active: !d.bool(forKey: ViewKeys.cartoonHidesWater)) { on in
            d.set(!on, forKey: ViewKeys.cartoonHidesWater)
        })
        f.section("Interaction")
        f.add(nil, Gtk.check("Click a residue, ligand or water to focus it",
                             active: d.object(forKey: ViewKeys.clickToFocus) as? Bool ?? true) { on in d.set(on, forKey: ViewKeys.clickToFocus) })
        f.add(nil, Gtk.label("Zooms in, shows the surrounding residues as atoms and draws polar contacts as dashed lines. Click empty space to leave.",
                             wrap: true, css: "vv-caption"))
        return page(f.widget)
    }

    private static func viewer() -> Ptr {
        let f = FormGrid()
        f.section("New windows")
        let styles = RenderStyle.allCases.filter { $0 != .cartoon }
        let cur = EditorModel.defaultRenderOptions().style
        let style = Gtk.dropdown(styles.map(\.title), selected: styles.firstIndex(of: cur) ?? 0) { i in
            if styles.indices.contains(i) { d.set(styles[i].rawValue, forKey: ViewKeys.style) }
        }
        W(style).halign(GTK_ALIGN_START)
        f.add("Style", style)
        f.add(nil, Gtk.label("Windows start in Style: Auto: cartoon for proteins, this style for everything else.", wrap: true, css: "vv-caption"))
        let mats = MaterialPreset.allCases
        let curMat = MaterialPreset(rawValue: d.string(forKey: ViewKeys.material) ?? "") ?? RenderOptions().material
        let mat = Gtk.dropdown(mats.map { $0.rawValue.capitalized }, selected: mats.firstIndex(of: curMat) ?? 0) { i in
            if mats.indices.contains(i) { d.set(mats[i].rawValue, forKey: ViewKeys.material) }
        }
        W(mat).halign(GTK_ALIGN_START)
        f.add("Material", mat)
        f.add(nil, Gtk.check("Atom labels", active: d.bool(forKey: AppSettings.showLabelsKey)) { on in d.set(on, forKey: AppSettings.showLabelsKey) })
        f.add(nil, Gtk.check("Ambient occlusion", active: EditorModel.defaultRenderOptions().ambientOcclusion) { on in d.set(on, forKey: ViewKeys.ambientOcclusion) })
        f.add(nil, Gtk.check("Axes in the corner", active: EditorModel.defaultRenderOptions().showAxes) { on in d.set(on, forKey: ViewKeys.showAxes) })
        f.add(nil, Gtk.check("Depth cueing", active: EditorModel.defaultRenderOptions().depthCueing) { on in d.set(on, forKey: ViewKeys.depthCue) })
        f.add(nil, Gtk.label("Changing the style, material or effects in a window also updates these defaults.", wrap: true, css: "vv-caption"))
        return page(f.widget)
    }

    // MARK: xtb

    private static func xtb() -> Ptr {
        let f = FormGrid()
        f.section("Output")
        f.add("Save runs in", XTBOutputUI.folderRow(documentURL: nil, window: { window }))
        f.add(nil, XTBOutputUI.deleteLogsCheck())
        f.add(nil, Gtk.label("xtb.out and the optimized geometry are kept; failed runs keep everything. The same options are in the Run xtb sheet.",
                             wrap: true, css: "vv-caption"))
        f.section("Program")
        f.add(nil, programRow(.xtb))
        return page(f.widget)
    }

    private static func parseHex(_ s: String) -> UInt32? {
        var h = s.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6 else { return nil }
        return UInt32(h, radix: 16)
    }

    private static func rgbaFromHex(_ s: String) -> GdkRGBA {
        guard let v = parseHex(s) else { return GdkRGBA(red: 0.12, green: 0.12, blue: 0.14, alpha: 1) }
        return GdkRGBA(red: Float((v >> 16) & 0xFF) / 255, green: Float((v >> 8) & 0xFF) / 255, blue: Float(v & 0xFF) / 255, alpha: 1)
    }

    // MARK: Calculation

    private static func calculation() -> Ptr {
        let f = FormGrid()
        f.section("Defaults for new calculations")
        let method = Gtk.entry(d.string(forKey: AppSettings.defaultMethodKey) ?? "B3LYP")
        Gtk.onChanged(method) { d.set($0, forKey: AppSettings.defaultMethodKey) }
        f.add("Method", method)
        let basis = Gtk.entry(d.string(forKey: AppSettings.defaultBasisKey) ?? "6-31G(d)")
        Gtk.onChanged(basis) { d.set($0, forKey: AppSettings.defaultBasisKey) }
        f.add("Basis set", basis)
        f.section("Resources (all programs)")
        let procs = d.integer(forKey: AppSettings.processorsKey)
        f.add("Processors", CalcUI.intSpin(procs > 0 ? procs : 4, 1, 256) { d.set($0, forKey: AppSettings.processorsKey) })
        let mem = Gtk.entry(d.string(forKey: AppSettings.memoryKey) ?? "4GB", placeholder: "e.g. 4GB or 2000MB")
        Gtk.onChanged(mem) { d.set($0, forKey: AppSettings.memoryKey) }
        f.add("Memory", mem)
        return page(f.widget)
    }

    // MARK: Programs

    private static func programs() -> Ptr {
        let box = Gtk.vbox(12)
        for p in QCProgram.allCases { Gtk.append(box, programRow(p)) }
        Gtk.append(box, Gtk.separator())

        let scratch = Gtk.entry(d.string(forKey: AppSettings.scratchDirKey) ?? "", placeholder: "Scratch directory (optional)")
        W(scratch).hexpand()
        Gtk.onChanged(scratch) { d.set($0, forKey: AppSettings.scratchDirKey) }
        let choose = Gtk.button("Choose\u{2026}") {
            Dialogs.folder(window: window, title: "Gaussian Scratch Directory") { u in if let u { Gtk.setText(scratch, u.path) } }
        }
        let sLabel = Gtk.label("Gaussian scratch"); W(sLabel).size(130, -1)
        Gtk.append(box, Gtk.hbox(8, [sLabel, scratch, choose]))

        let molden = Gtk.check("After ORCA jobs, convert orbitals to Molden (orca_2mkl) so they can be shown",
                               active: d.object(forKey: AppSettings.orcaAutoMoldenKey) as? Bool ?? true) { d.set($0, forKey: AppSettings.orcaAutoMoldenKey) }
        W(molden).tooltip("Runs \u{201C}orca_2mkl <job> -molden\u{201D} in the job folder when a .gbw was written; orca_2mkl is taken from the ORCA folder.")
        let formchk = Gtk.check("After Gaussian jobs and when opening a Gaussian log, convert the .chk with formchk so orbitals can be shown",
                                active: d.object(forKey: AppSettings.gaussianAutoFormchkKey) as? Bool ?? true) { d.set($0, forKey: AppSettings.gaussianAutoFormchkKey) }
        W(formchk).tooltip("Runs \u{201C}formchk <name>.chk <name>.fchk\u{201D} in the file's folder when no up-to-date .fchk exists; a newer .fchk is never overwritten.")
        for c in [molden, formchk] {
            if let l = gtk_check_button_get_child(cast(c)) { gtk_label_set_wrap(cast(raw(l)), 1) }
            Gtk.append(box, c)
        }
        Gtk.append(box, Gtk.label("Detect looks in your settings, environment variables, PATH, ~/.local/bin, conda environments and the usual install folders (/opt, /usr/local).",
                                  wrap: true, css: "dim-label"))
        return page(box)
    }

    private static func programRow(_ p: QCProgram) -> Ptr {
        let key = ProgramLocator.settingKey(p)
        let name = Gtk.markup("<b>\(esc(p.title))</b>"); W(name).size(80, -1)
        let path = Gtk.entry(d.string(forKey: key) ?? "", placeholder: "Executable path (blank = auto-detect)")
        W(path).hexpand()
        let dot = Gtk.markup("")
        let found = Gtk.label("", css: "dim-label"); W(found).css("caption")
        Gtk.ellipsize(found, PANGO_ELLIPSIZE_MIDDLE)
        W(found).hexpand()
        let candidates = Gtk.vbox(2)
        W(candidates).margins(top: 2, bottom: 0, start: 88, end: 0)
        let expander = raw(gtk_expander_new("Searched locations"))!
        gtk_expander_set_child(cast(expander), cast(candidates))
        W(expander).margins(top: 0, bottom: 0, start: 88, end: 0).css("caption")

        func refresh() {
            let setting = Gtk.text(path)
            let u = LinuxProgramLocations.locate(p, settingsPath: setting)
            Gtk.setMarkup(dot, "<span foreground='\(u != nil ? "#2ec27e" : "#8a8a8a")'>\u{25CF}</span>")
            Gtk.setLabel(found, u?.path ?? "Not found")
            Gtk.clear(candidates)
            let all = LinuxProgramLocations.allCandidates(p, settingsPath: setting)
            let shown = all.filter(\.found) + all.filter { !$0.found }.prefix(max(0, 14 - all.filter(\.found).count))
            for c in shown {
                let mark = c.found ? "<span foreground='#2ec27e'>\u{2713}</span>" : "<span foreground='#8a8a8a'>\u{2717}</span>"
                let l = Gtk.markup("\(mark) <tt>\(esc(c.path))</tt>")
                Gtk.ellipsize(l, PANGO_ELLIPSIZE_MIDDLE)
                if c.found {
                    let b = Gtk.button("Use", flat: true) { Gtk.setText(path, c.path) }
                    W(b).css("caption")
                    let r = Gtk.hbox(6, [l, b]); W(l).hexpand()
                    Gtk.append(candidates, r)
                } else {
                    W(l).css("dim-label")
                    Gtk.append(candidates, l)
                }
            }
            if all.count > shown.count {
                Gtk.append(candidates, Gtk.label("\u{2026} and \(all.count - shown.count) more", css: "dim-label"))
            }
            gtk_expander_set_label(cast(expander), "Searched locations (\(all.filter(\.found).count) found of \(all.count))")
        }
        Gtk.onChanged(path) { t in
            d.set(t, forKey: key)
            refresh()
            JobQueue.shared.refreshAvailability()
        }
        let choose = Gtk.button("Choose\u{2026}") {
            let cur = Gtk.text(path)
            let folder = cur.isEmpty ? nil : URL(fileURLWithPath: (cur as NSString).expandingTildeInPath).deletingLastPathComponent()
            Dialogs.open(window: window, title: "Choose the \(p.title) executable", folder: folder) { u in if let u { Gtk.setText(path, u.path) } }
        }
        let detect = Gtk.button("Detect") {
            if let u = LinuxProgramLocations.locate(p, settingsPath: "") { Gtk.setText(path, u.path) } else { Gtk.setText(path, "") }
        }
        W(detect).tooltip("Search the environment, PATH and the usual install folders")
        refresh()
        let top = Gtk.hbox(8, [name, path, choose, detect])
        let status = Gtk.hbox(6, [dot, found])
        W(status).margins(top: 0, bottom: 0, start: 88, end: 0)
        return Gtk.vbox(4, [top, status, expander])
    }
}

// MARK: - About

@MainActor
enum AboutDialog {
    static func present(parent: Ptr?) {
        let a = gtk_about_dialog_new()!
        let dlg: OpaquePointer? = cast(raw(a))
        gtk_about_dialog_set_program_name(dlg, AppInfo.name)
        gtk_about_dialog_set_version(dlg, AppInfo.version)
        gtk_about_dialog_set_comments(dlg, "Open-source molecular builder and viewer.\nBuild, measure, run xtb, ORCA, Q-Chem and Gaussian jobs, and explore orbitals and vibrations.")
        gtk_about_dialog_set_license_type(dlg, GTK_LICENSE_MIT_X11)
        gtk_about_dialog_set_website(dlg, "https://github.com/clevinliju/VibeView")
        gtk_about_dialog_set_website_label(dlg, "Project page")
        gtk_about_dialog_set_logo_icon_name(dlg, AppInfo.applicationID)
        gtk_about_dialog_set_copyright(dlg, "\u{00A9} VibeView contributors")
        withCStrings(["VibeView contributors"]) { gtk_about_dialog_set_authors(dlg, UnsafeMutablePointer(mutating: $0)) }
        withCStrings(["PubChem (NIH) \u{2014} structure lookup", "xtb (Grimme group) \u{2014} GFN-xTB", "GTK 4"]) {
            gtk_about_dialog_add_credit_section(dlg, "Built with", UnsafeMutablePointer(mutating: $0))
        }
        if let parent { gtk_window_set_transient_for(cast(raw(a)), cast(parent)) }
        gtk_window_set_modal(cast(raw(a)), 1)
        gtk_window_present(cast(raw(a)))
    }
}
