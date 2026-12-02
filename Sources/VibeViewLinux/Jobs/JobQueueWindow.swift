import Foundation
import CGtk
import CGtkShim
import CCairo
import MolBuild

// Linux port of VibeViewApp/Jobs/JobQueueView.swift: job list | detail (header, energy sparkline, live log),
// a footer with program discovery. Non-modal; one instance.

enum JobFormat {
    static func elapsed(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func icon(_ s: JobStatus) -> String {
        switch s {
        case .queued: "alarm-symbolic"
        case .running: "media-playback-start-symbolic"
        case .finished(let n): n ? "emblem-ok-symbolic" : "dialog-warning-symbolic"
        case .failed: "process-stop-symbolic"
        case .cancelled: "media-playback-stop-symbolic"
        }
    }

    static func color(_ s: JobStatus) -> String {
        switch s {
        case .queued, .cancelled: "#8a8a8a"
        case .running: "#3584e4"
        case .finished(let n): n ? "#2ec27e" : "#e66100"
        case .failed: "#e01b24"
        }
    }
}

@MainActor
final class JobQueueWindow {
    static let shared = JobQueueWindow()

    private var window: Ptr?
    private var list: Ptr!
    private var rowIDs: [UUID] = []
    private var selection: UUID?
    private var detailStack: Ptr!
    private var emptyDetail: Ptr!
    private var detailBox: Ptr!
    private var emptyList: Ptr!
    private var listScroll: Ptr!
    private var clearButton: Ptr!
    private var footer: Ptr!
    private var observer: Int?
    private var rebuilding = false
    private var lastSignature = ""

    // Detail widgets
    private var dIcon: Ptr!, dTitle: Ptr!, dElapsed: Ptr!, dSubtitle: Ptr!, dEnergy: Ptr!, dInfo: Ptr!
    private var dFailure: Ptr!
    private var dEdited: Ptr!, dCommand: Ptr!, dPost: Ptr!, dSteps: Ptr!, dFiles: Ptr!, dDir: Ptr!
    private var chart: Ptr!
    private var logView: Ptr!
    private var logScroll: Ptr!
    private var bCancel: Ptr!, bRemove: Ptr!, bOutput: Ptr!, bOpen: Ptr!
    private var shownLog = ""
    private var chartEnergies: [Double] = []
    private var timerRunning = false

    private let queue = JobQueue.shared

    func present() {
        if window == nil { build() }
        queue.refreshAvailability()
        if selection == nil { selection = queue.jobs.last?.id }
        refresh(force: true)
        gtk_window_present(cast(window))
        startTimer()
    }

    // MARK: Build

    private func build() {
        let w = raw(gtk_window_new())!
        window = w
        gtk_window_set_title(cast(w), "Job Queue")
        gtk_window_set_default_size(cast(w), 980, 620)
        gtk_window_set_hide_on_close(cast(w), 1)

        let header = raw(gtk_header_bar_new())!
        clearButton = Gtk.button("", icon: "edit-clear-all-symbolic") { [weak self] in self?.queue.clearFinished() }
        W(clearButton).tooltip("Remove all finished jobs from the list")
        gtk_header_bar_pack_start(cast(header), cast(clearButton))
        gtk_window_set_titlebar(cast(w), cast(header))

        // Sidebar
        list = Gtk.listBox()
        W(list).css("navigation-sidebar")
        Signal.pointer(list, "row-selected") { [weak self] row in
            guard let self, !self.rebuilding else { return }
            let i = Gtk.listRowIndex(row)
            self.selection = self.rowIDs.indices.contains(i) ? self.rowIDs[i] : nil
            self.shownLog = "\u{0}"
            self.refreshDetail()
        }
        Signal.pointer(list, "row-activated") { [weak self] row in
            guard let self else { return }
            let i = Gtk.listRowIndex(row)
            if self.rowIDs.indices.contains(i), let j = self.queue.job(self.rowIDs[i]) { LogWindow.show(job: j) }
        }
        // Right-click menu
        let click = raw(gtk_gesture_click_new())!
        gtk_gesture_single_set_button(cast(click), 3)
        Signal.press(click, "pressed") { [weak self] _, x, y in self?.contextMenu(x: x, y: y) }
        W(list).addController(click)
        listScroll = Gtk.scrolled(list, hpolicy: GTK_POLICY_NEVER)
        W(listScroll).vexpand()
        emptyList = Gtk.vbox(8, [Gtk.image("mail-inbox-symbolic", pixelSize: 48),
                                 Gtk.markup("<b>No Jobs</b>", xalign: 0.5),
                                 Gtk.label("Calculations you run from Calculation Setup appear here.", xalign: 0.5, wrap: true, css: "dim-label")])
        W(emptyList).valign(GTK_ALIGN_CENTER).margin(20).vexpand()
        let side = Gtk.vbox(0, [listScroll, emptyList])
        W(side).size(260, -1)

        // Detail
        dIcon = Gtk.image("alarm-symbolic", pixelSize: 20)
        dTitle = Gtk.label("", css: "title-2"); Gtk.ellipsize(dTitle); W(dTitle).hexpand()
        dElapsed = Gtk.label("", xalign: 1, css: "dim-label"); W(dElapsed).css("numeric")
        let titleRow = Gtk.hbox(8, [dIcon, dTitle, dElapsed])
        dSubtitle = Gtk.label("", css: "dim-label")
        dEnergy = Gtk.label("", selectable: true); W(dEnergy).css("monospace")
        dInfo = Gtk.label("", wrap: true, css: "dim-label")
        dFailure = Gtk.markup("", wrap: true)
        gtk_label_set_selectable(cast(dFailure), 1)
        dEdited = Gtk.markup("<span foreground='#e66100'>\u{270E} Input edited by hand in Calculation Setup</span>")
        dCommand = Gtk.label("", selectable: true, css: "dim-label"); W(dCommand).css("monospace").css("caption")
        Gtk.ellipsize(dCommand, PANGO_ELLIPSIZE_MIDDLE)
        dPost = Gtk.markup("<span foreground='#3584e4'>\u{2699} Post-processing\u{2026}</span>")
        dSteps = Gtk.vbox(2)
        dFiles = Gtk.hbox(10)
        dDir = Gtk.label("", selectable: true, css: "dim-label"); W(dDir).css("caption")
        Gtk.ellipsize(dDir, PANGO_ELLIPSIZE_MIDDLE)

        // Actions
        bCancel = Gtk.button("Cancel", icon: "process-stop-symbolic") { [weak self] in self?.withJob { self?.queue.cancel($0.id) } }
        let bLog = Gtk.button("Show Log", icon: "format-justify-left-symbolic") { [weak self] in self?.withJob { LogWindow.show(job: $0) } }
        W(bLog).tooltip("Open the streaming log viewer in its own window")
        let bInput = Gtk.button("Input", icon: "text-x-generic-symbolic") { [weak self] in self?.withJob { self?.queue.showInput($0.id) } }
        W(bInput).tooltip("View the input file (read-only, with search and line numbers)")
        bOutput = Gtk.button("Output", icon: "document-open-symbolic") { [weak self] in self?.withJob { self?.queue.showOutput($0.id) } }
        W(bOutput).tooltip("View the output file (read-only, with search and line numbers)")
        let bReveal = Gtk.button("", icon: "folder-open-symbolic") { [weak self] in self?.withJob { self?.queue.reveal($0.id) } }
        W(bReveal).tooltip("Show in the file manager")
        bOpen = Gtk.button("Open in VibeView", icon: "go-next-symbolic") { [weak self] in self?.withJob { self?.queue.openResult($0.id) } }
        W(bOpen).tooltip("Open the results as a VibeView document")
        bRemove = Gtk.button("", icon: "list-remove-symbolic") { [weak self] in self?.withJob { self?.queue.remove($0.id) } }
        W(bRemove).tooltip("Remove from the list")
        let actions = Gtk.hbox(6, [bCancel, bLog, bInput, bOutput, bReveal, bOpen, bRemove])

        chart = Gtk.drawingArea { [weak self] cr, w, h in self?.drawChart(cr, w, h) }
        W(chart).size(-1, 150).hexpand()

        logView = Gtk.textView(monospace: true, editable: false, wrap: false)
        gtk_text_view_set_cursor_visible(cast(logView), 0)
        logScroll = Gtk.scrolled(logView)
        W(logScroll).vexpand().hexpand()
        let logFrame = Gtk.frame(nil, logScroll)
        W(logFrame).vexpand()

        detailBox = Gtk.vbox(6, [titleRow, dSubtitle, dEnergy, dInfo, dFailure, dEdited, dCommand, dPost, dSteps, dFiles, dDir, actions, chart, logFrame])
        W(detailBox).margin(14)

        emptyDetail = Gtk.vbox(8, [Gtk.image("view-list-symbolic", pixelSize: 48),
                                   Gtk.markup("<b>No Job Selected</b>", xalign: 0.5),
                                   Gtk.label("Pick a job on the left to see its log and energies.", xalign: 0.5, css: "dim-label")])
        W(emptyDetail).valign(GTK_ALIGN_CENTER).halign(GTK_ALIGN_CENTER).vexpand().hexpand()
        detailStack = Gtk.vbox(0, [detailBox, emptyDetail])
        W(detailStack).hexpand().vexpand()

        let paned = Gtk.paned(false, side, detailStack, position: 270, resizeStart: false, resizeEnd: true)
        W(paned).vexpand()

        footer = Gtk.hbox(14)
        W(footer).margins(top: 6, bottom: 6, start: 12, end: 12)

        let rootBox = Gtk.vbox(0, [paned, Gtk.separator(), footer])
        gtk_window_set_child(cast(w), cast(rootBox))

        let key = raw(gtk_event_controller_key_new())!
        Signal.key(key, "key-pressed") { kv, _, state in
            if kv == UInt32(GDK_KEY_Escape) || ((state & GDK_CONTROL_MASK.rawValue) != 0 && kv == UInt32(GDK_KEY_w)) {
                gtk_window_close(cast(w)); return true
            }
            return false
        }
        gtk_widget_add_controller(cast(w), cast(key))

        observer = queue.observe { [weak self] in self?.refresh(force: false) }
    }

    private func withJob(_ f: (JobRun) -> Void) {
        if let id = selection, let j = queue.job(id) { f(j) }
    }

    /// Ticks the elapsed-time labels while the window is visible and something runs.
    private func startTimer() {
        guard !timerRunning else { return }
        timerRunning = true
        MainLoop.every(1) { [weak self] in
            guard let self, let w = self.window, W(w).isVisible else { self?.timerRunning = false; return false }
            if self.queue.jobs.contains(where: { $0.status == .running }) { self.refreshRowsText(); self.refreshElapsed() }
            return true
        }
    }

    // MARK: Refresh

    private func refresh(force: Bool) {
        guard window != nil else { return }
        let ids = queue.jobs.reversed().map(\.id)
        if selection == nil || !ids.contains(where: { $0 == selection }) { selection = queue.jobs.last?.id; shownLog = "\u{0}" }
        let signature = ids.map(\.uuidString).joined()
        if force || signature != lastSignature {
            lastSignature = signature
            rebuildList(ids)
        } else {
            refreshRowsText()
        }
        W(clearButton).sensitive(queue.jobs.contains { !$0.status.isActive })
        W(listScroll).visible(!ids.isEmpty)
        W(emptyList).visible(ids.isEmpty)
        refreshDetail()
        refreshFooter()
        if queue.hasActiveJobs { startTimer() }
    }

    private var rowLabels: [UUID: (icon: Ptr, title: Ptr, sub: Ptr)] = [:]

    private func rebuildList(_ ids: [UUID]) {
        rebuilding = true
        defer { rebuilding = false }
        Gtk.listClear(list)
        rowLabels.removeAll()
        rowIDs = ids
        for id in ids {
            guard let j = queue.job(id) else { continue }
            let icon = Gtk.image(JobFormat.icon(j.status), pixelSize: 16)
            let title = Gtk.label(j.name); Gtk.ellipsize(title)
            let sub = Gtk.label("", css: "dim-label"); W(sub).css("caption")
            let row = Gtk.hbox(8, [icon, Gtk.vbox(2, [title, sub])])
            W(row).margins(top: 4, bottom: 4, start: 6, end: 6)
            Gtk.listAppend(list, row)
            rowLabels[id] = (icon, title, sub)
        }
        refreshRowsText()
        if let s = selection, let i = rowIDs.firstIndex(of: s) { Gtk.listSelect(list, i) }
    }

    private func refreshRowsText() {
        for (id, l) in rowLabels {
            guard let j = queue.job(id) else { continue }
            gtk_image_set_from_icon_name(cast(l.icon), JobFormat.icon(j.status))
            let time = j.startDate != nil ? JobFormat.elapsed(j.elapsed()) : j.status.label
            Gtk.setLabel(l.sub, "\(j.program.title) \u{00B7} \(time)")
            W(l.icon).tooltip(j.status.label)
        }
    }

    private func refreshElapsed() {
        guard let id = selection, let j = queue.job(id) else { return }
        Gtk.setLabel(dElapsed, j.startDate != nil ? JobFormat.elapsed(j.elapsed()) : "")
    }

    private func refreshDetail() {
        guard let id = selection, let j = queue.job(id) else {
            W(detailBox).visible(false); W(emptyDetail).visible(true); return
        }
        W(detailBox).visible(true); W(emptyDetail).visible(false)
        gtk_image_set_from_icon_name(cast(dIcon), JobFormat.icon(j.status))
        Gtk.setLabel(dTitle, j.name)
        refreshElapsed()
        Gtk.setMarkup(dSubtitle, esc("\(j.program.title) \u{00B7} \(j.setup.jobType.title) \u{00B7} ") + "<span foreground='\(JobFormat.color(j.status))'>\(esc(j.status.label))</span>")
        if let e = j.lastEnergy {
            Gtk.setLabel(dEnergy, String(format: "Last energy: %.8f  (%d step%@)", e, j.stepCount, j.stepCount == 1 ? "" : "s"))
            W(dEnergy).visible(true)
        } else { W(dEnergy).visible(false) }
        Gtk.setLabel(dInfo, j.message.map { "\u{24D8} " + $0 } ?? ""); W(dInfo).visible(j.message != nil)
        W(dEdited).visible(j.inputEdited)
        Gtk.setMarkup(dFailure, j.failureReason.map { "<span foreground='#e01b24'>\u{26A0} Gaussian stopped: \(esc($0))</span>" } ?? "")
        W(dFailure).visible(j.failureReason != nil)
        Gtk.setLabel(dCommand, j.commandLine ?? ""); W(dCommand).visible(j.commandLine != nil)
        W(dPost).visible(j.isPostProcessing)
        Gtk.clear(dSteps)
        for step in j.postSteps {
            let bad = step.contains("failed") || step.contains("skipped")
            let l = Gtk.markup("<span foreground='\(bad ? "#e66100" : "#8a8a8a")'>\(bad ? "\u{26A0}" : "\u{2713}") \(esc(step))</span>", wrap: true)
            Gtk.append(dSteps, l)
        }
        Gtk.clear(dFiles)
        func link(_ title: String, _ url: URL, _ action: @escaping () -> Void) {
            let b = Gtk.button("\(title): \(url.lastPathComponent)", flat: true, action)
            W(b).tooltip(url.path).css("caption")
            Gtk.append(dFiles, b)
        }
        let jid = j.id
        link("Input", j.inputURL) { [weak self] in self?.queue.showInput(jid) }
        link("Output", j.outputURL) { [weak self] in self?.queue.showOutput(jid) }
        if let m = j.moldenURL { link("Orbitals", m) { Desktop.showInFileManager(m) } }
        Gtk.setLabel(dDir, j.directory.path)

        let outExists = FileManager.default.fileExists(atPath: j.outputURL.path)
        W(bCancel).visible(j.status.isActive)
        W(bRemove).sensitive(!j.status.isActive)
        W(bOutput).sensitive(outExists)
        W(bOpen).sensitive(outExists || j.finalGeometryURL != nil)

        chartEnergies = j.energies
        W(chart).visible(j.energies.count >= 2)
        W(chart).queueDraw()

        let log = j.liveLog.isEmpty ? "Waiting for output\u{2026}" : j.liveLog
        if log != shownLog {
            shownLog = log
            Gtk.setTextViewText(logView, log)
            let lv = logView!
            MainLoop.idle {
                guard let buf = Gtk.buffer(lv) else { return }
                var end = GtkTextIter()
                gtk_text_buffer_get_end_iter(buf, &end)
                let mark = gtk_text_buffer_get_insert(buf)
                gtk_text_buffer_place_cursor(buf, &end)
                gtk_text_view_scroll_to_mark(cast(lv), mark, 0, 0, 0, 1)
            }
        }
    }

    private func refreshFooter() {
        Gtk.clear(footer)
        for p in QCProgram.allCases {
            let url = queue.locations[p]
            let dot = Gtk.markup("<span foreground='\(url != nil ? "#2ec27e" : "#8a8a8a")'>\u{25CF}</span>")
            let name = Gtk.markup("<b>\(esc(p.title))</b>")
            W(name).css("caption")
            let path = Gtk.label(url?.path ?? "not found", css: "dim-label")
            W(path).css("caption")
            Gtk.ellipsize(path, PANGO_ELLIPSIZE_MIDDLE)
            gtk_label_set_max_width_chars(cast(path), 24)
            let item = Gtk.hbox(5, [dot, name, path])
            W(item).tooltip(url?.path ?? "\(p.title) was not found. Set its path in Preferences.")
            Gtk.append(footer, item)
        }
        let spacer = Gtk.label(""); W(spacer).hexpand()
        Gtk.append(footer, spacer)
        let again = Gtk.button("", icon: "view-refresh-symbolic", flat: true) { [weak self] in self?.queue.refreshAvailability() }
        W(again).tooltip("Look for programs again")
        Gtk.append(footer, again)
    }

    // MARK: Context menu

    private func contextMenu(x: Double, y: Double) {
        guard let row = gtk_list_box_get_row_at_y(cast(list), Int32(y)) else { return }
        let i = Int(gtk_list_box_row_get_index(row))
        guard rowIDs.indices.contains(i), let j = queue.job(rowIDs[i]) else { return }
        Gtk.listSelect(list, i)
        let id = j.id
        let box = Gtk.vbox(0)
        var pop: Ptr!
        func item(_ title: String, enabled: Bool = true, _ f: @escaping () -> Void) {
            let b = Gtk.button(title, flat: true) { Gtk.popdown(pop); f() }
            if let l = gtk_button_get_child(cast(b)) { gtk_label_set_xalign(cast(raw(l)), 0) }
            W(b).sensitive(enabled)
            Gtk.append(box, b)
        }
        let outExists = FileManager.default.fileExists(atPath: j.outputURL.path)
        item("Show Log") { if let j = JobQueue.shared.job(id) { LogWindow.show(job: j) } }
        item("Show Input") { JobQueue.shared.showInput(id) }
        item("Show Output", enabled: outExists) { JobQueue.shared.showOutput(id) }
        item("Open Output in VibeView", enabled: outExists || j.finalGeometryURL != nil) { JobQueue.shared.openResult(id) }
        Gtk.append(box, Gtk.separator())
        item("Show in File Manager") { JobQueue.shared.reveal(id) }
        if j.status.isActive { item("Cancel") { JobQueue.shared.cancel(id) } }
        else { item("Remove") { JobQueue.shared.remove(id) } }
        pop = Gtk.popover(box, parent: list)
        gtk_popover_set_has_arrow(cast(pop), 0)
        var r = GdkRectangle(x: Int32(x), y: Int32(y), width: 1, height: 1)
        gtk_popover_set_pointing_to(cast(pop), &r)
        Signal.void(pop, "closed") { let p = pop!; MainLoop.idle { gtk_widget_unparent(cast(p)) } }
        Gtk.popup(pop)
    }

    // MARK: Energy chart (cairo sparkline with axes)

    private func drawChart(_ cr: OpaquePointer, _ w: Int32, _ h: Int32) {
        let e = chartEnergies
        guard e.count >= 2 else { return }
        var fg = GdkRGBA()
        gtk_widget_get_color(cast(chart), &fg)
        let left = 86.0, right = 12.0, top = 10.0, bottom = 28.0
        let pw = Double(w) - left - right, ph = Double(h) - top - bottom
        guard pw > 20, ph > 20 else { return }
        var lo = e.min()!, hi = e.max()!
        if hi - lo < 1e-9 { lo -= 1e-4; hi += 1e-4 }
        let pad = (hi - lo) * 0.08
        lo -= pad; hi += pad
        func px(_ i: Int) -> Double { left + pw * Double(i) / Double(e.count - 1) }
        func py(_ v: Double) -> Double { top + ph * (1 - (v - lo) / (hi - lo)) }

        cairo_select_font_face(cr, "sans-serif", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
        cairo_set_font_size(cr, 10)
        // Grid + y labels
        cairo_set_line_width(cr, 1)
        for k in 0...3 {
            let v = lo + (hi - lo) * Double(k) / 3
            let y = py(v).rounded() + 0.5
            cairo_set_source_rgba(cr, Double(fg.red), Double(fg.green), Double(fg.blue), 0.12)
            cairo_move_to(cr, left, y); cairo_line_to(cr, left + pw, y); cairo_stroke(cr)
            cairo_set_source_rgba(cr, Double(fg.red), Double(fg.green), Double(fg.blue), 0.6)
            let s = String(format: "%.6f", v)
            var ext = cairo_text_extents_t(); cairo_text_extents(cr, s, &ext)
            cairo_move_to(cr, left - ext.x_advance - 6, y + ext.height / 2); cairo_show_text(cr, s)
        }
        // X labels
        let ticks = Set([1, (e.count + 1) / 2, e.count])
        for t in ticks.sorted() {
            let s = "\(t)"
            var ext = cairo_text_extents_t(); cairo_text_extents(cr, s, &ext)
            cairo_move_to(cr, px(t - 1) - ext.x_advance / 2, top + ph + 14); cairo_show_text(cr, s)
        }
        let xl = "Step", yl = "Energy (Eh)"
        var ext = cairo_text_extents_t(); cairo_text_extents(cr, xl, &ext)
        cairo_move_to(cr, left + pw / 2 - ext.x_advance / 2, Double(h) - 2); cairo_show_text(cr, xl)
        cairo_save(cr)
        cairo_text_extents(cr, yl, &ext)
        cairo_move_to(cr, 10, top + ph / 2 + ext.x_advance / 2)
        cairo_rotate(cr, -Double.pi / 2)
        cairo_show_text(cr, yl)
        cairo_restore(cr)
        // Line + points
        cairo_set_source_rgba(cr, 0.21, 0.52, 0.89, 1)
        cairo_set_line_width(cr, 1.8)
        cairo_move_to(cr, px(0), py(e[0]))
        for i in 1..<e.count { cairo_line_to(cr, px(i), py(e[i])) }
        cairo_stroke(cr)
        if e.count <= 200 {
            for i in e.indices { cairo_arc(cr, px(i), py(e[i]), 2.4, 0, 2 * Double.pi); cairo_fill(cr) }
        }
    }
}
