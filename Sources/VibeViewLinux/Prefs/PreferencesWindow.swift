import Foundation
import CGtk
import CGtkShim
import MolBuild

// Linux port of VibeViewApp/Shell/PreferencesView.swift (General / Calculation / Programs) and AboutPanel.swift.
// Same UserDefaults keys as AppSettings on macOS.

@MainActor
enum PreferencesWindow {
    private static var window: Ptr?

    /// Index of the Programs page (for "set its path in Preferences ▸ Programs" links).
    static let programsPage: Int32 = 2
    private static var notebook: Ptr?

    static func present(parent: Ptr?, page: Int32?) {
        present(parent: parent)
        if let page, let nb = notebook { gtk_notebook_set_current_page(cast(nb), page) }
    }

    static func present(parent: Ptr?) {
        if let w = window { if let parent { gtk_window_set_transient_for(cast(w), cast(parent)) }; gtk_window_present(cast(w)); return }
        let w = raw(gtk_window_new())!
        window = w
        gtk_window_set_title(cast(w), "Preferences")
        gtk_window_set_default_size(cast(w), 720, 560)
        if let parent { gtk_window_set_transient_for(cast(w), cast(parent)) }
        let nb = Gtk.notebook()
        Gtk.addPage(nb, general(), "General")
        Gtk.addPage(nb, calculation(), "Calculation")
        Gtk.addPage(nb, programs(), "Programs")
        notebook = nb
        W(nb).margin(10)
        gtk_window_set_child(cast(w), cast(nb))
        Signal.bool(w, "close-request") { window = nil; notebook = nil; JobQueue.shared.refreshAvailability(); return false }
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
        W(child).margin(16)
        W(s).vexpand().hexpand()
        return s
    }

    // MARK: General

    private static func general() -> Ptr {
        let f = FormGrid()
        let styles: [(String, String)] = [("ballAndStick", "Ball and stick"), ("spaceFill", "Space filling"), ("sticks", "Sticks"), ("wireframe", "Wireframe")]
        let cur = d.string(forKey: AppSettings.renderStyleKey) ?? "ballAndStick"
        let style = Gtk.dropdown(styles.map(\.1), selected: styles.firstIndex { $0.0 == cur } ?? 0) { i in
            if styles.indices.contains(i) { d.set(styles[i].0, forKey: AppSettings.renderStyleKey) }
        }
        W(style).halign(GTK_ALIGN_START)
        f.add("Render style", style)

        // Empty = follow the light/dark theme (as on macOS and Windows).
        let hex = d.string(forKey: AppSettings.backgroundColorKey) ?? ""
        let dialog = gtk_color_dialog_new()
        gtk_color_dialog_set_with_alpha(dialog, 0)
        let colorButton = raw(gtk_color_dialog_button_new(dialog))!
        var rgba = rgbaFromHex(hex.isEmpty ? "#1E2126" : hex)
        gtk_color_dialog_button_set_rgba(cast(colorButton), &rgba)
        let hexEntry = Gtk.entry(hex, placeholder: "follows light/dark")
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
        f.add(nil, Gtk.check("Show atom labels", active: d.bool(forKey: AppSettings.showLabelsKey)) { on in d.set(on, forKey: AppSettings.showLabelsKey) })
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
        f.section("Defaults for new Gaussian calculations")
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
