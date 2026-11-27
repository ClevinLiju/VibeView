import Foundation
import CGtk
import CGtkShim
import CCairo

// Linux port of VibeViewApp/Jobs/LogViewer.swift: a growing log model (pushed lines or a tailed file), one log per
// job, and a GTK viewer window with search, follow mode, line numbers, line count and file actions.

// MARK: - Model

@MainActor
final class LogModel {
    static let defaultMaxLines = 20_000
    let maxLines: Int
    private static let trimChunk = 2_000

    private(set) var lines: [String] = []
    private(set) var revision = 0
    /// Bumped whenever existing text was removed or replaced (the text view must reload everything).
    private(set) var generation = 0
    private(set) var totalLines = 0
    var isLive = false { didSet { if isLive != oldValue { notify() } } }
    var isPushed = false
    var title: String
    var fileURL: URL?
    var note: String?

    private var pending: [String] = []
    private var flushScheduled = false
    private var tailTimer: DispatchSourceTimer?
    private var tailBox: TailBox?

    private var observers: [(id: Int, f: () -> Void)] = []
    private var nextObserver = 0

    init(title: String = "Log", fileURL: URL? = nil, lines: [String] = [], maxLines: Int = 20_000) {
        self.maxLines = maxLines
        self.title = title
        self.fileURL = fileURL
        if !lines.isEmpty { append(lines: lines); flushNow() }
    }

    @discardableResult
    func observe(_ f: @escaping () -> Void) -> Int { nextObserver += 1; observers.append((nextObserver, f)); return nextObserver }
    func removeObserver(_ id: Int) { observers.removeAll { $0.id == id } }
    private func notify() { for o in observers { o.f() } }

    var droppedLines: Int { totalLines - lines.count }
    var joinedText: String { lines.joined(separator: "\n") }

    /// Queue lines; observers are told at most ~8 times a second.
    func enqueue(_ new: [String]) {
        guard !new.isEmpty else { return }
        pending.append(contentsOf: new)
        if !flushScheduled {
            flushScheduled = true
            MainLoop.after(0.12) { [weak self] in self?.flushNow() }
        }
    }

    func enqueue(_ line: String) { enqueue([line]) }

    func flushNow() {
        flushScheduled = false
        guard !pending.isEmpty else { return }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        append(lines: batch)
    }

    private func append(lines new: [String]) {
        lines.append(contentsOf: new)
        totalLines += new.count
        if lines.count > maxLines + Self.trimChunk {
            lines.removeFirst(lines.count - maxLines)
            generation += 1
        }
        revision += 1
        notify()
    }

    func clear() {
        pending.removeAll(); lines.removeAll(); totalLines = 0
        generation += 1; revision += 1
        notify()
    }

    // MARK: File tailing

    func startTailing(_ url: URL, interval: TimeInterval = 0.5) {
        stopTailing(flushPartial: false)
        fileURL = url
        clear()
        isLive = true
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "vibeview.logtail", qos: .utility))
        let box = TailBox(url: url)
        timer.schedule(deadline: .now(), repeating: interval)
        timer.setEventHandler { [weak self, box] in
            let (newLines, reset) = box.poll()
            guard !newLines.isEmpty || reset else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.applyTail(newLines, reset: reset) } }
        }
        tailBox = box
        tailTimer = timer
        timer.resume()
    }

    private func applyTail(_ new: [String], reset: Bool) {
        if reset { clear() }
        enqueue(new)
    }

    func stopTailing(flushPartial: Bool = true) {
        tailTimer?.cancel(); tailTimer = nil
        if flushPartial, let box = tailBox {
            let (l, _) = box.poll(final: true)
            enqueue(l)
        }
        tailBox = nil
        isLive = false
        flushNow()
    }

    /// Replaces the contents with the lines of `url` (missing file: one explanatory line).
    func loadFile(_ url: URL) {
        clear()
        guard let data = FileManager.default.contents(atPath: url.path) else {
            enqueue("(\(url.lastPathComponent) does not exist yet)"); flushNow(); return
        }
        var text = String(decoding: data, as: UTF8.self)
        if text.hasSuffix("\n") { text.removeLast() }
        enqueue(text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 })
        flushNow()
    }
}

/// Reads appended bytes of a file; used on a background queue only.
private final class TailBox: @unchecked Sendable {
    let url: URL
    private var offset: UInt64 = 0
    private var partial = Data()
    private let lock = NSLock()
    init(url: URL) { self.url = url }

    func poll(final: Bool = false) -> ([String], Bool) {
        lock.lock(); defer { lock.unlock() }
        guard let h = try? FileHandle(forReadingFrom: url) else { return ([], false) }
        defer { try? h.close() }
        var reset = false
        let size = (try? h.seekToEnd()) ?? 0
        if size < offset { offset = 0; partial.removeAll(); reset = true }
        guard size > offset || final else { return ([], reset) }
        try? h.seek(toOffset: offset)
        var out: [String] = []
        while let d = try? h.read(upToCount: 1 << 20), !d.isEmpty {
            offset += UInt64(d.count)
            partial.append(d)
            out.append(contentsOf: takeLines())
        }
        if final, !partial.isEmpty {
            out.append(String(decoding: partial, as: UTF8.self)); partial.removeAll()
        }
        return (out, reset)
    }

    private func takeLines() -> [String] {
        var out: [String] = []
        var start = partial.startIndex
        var i = start
        while i < partial.endIndex {
            if partial[i] == 0x0A {
                var end = i
                if end > start, partial[end - 1] == 0x0D { end -= 1 }
                out.append(String(decoding: partial[start..<end], as: UTF8.self))
                start = partial.index(after: i)
            }
            i = partial.index(after: i)
        }
        if start > partial.startIndex { partial = Data(partial[start...]) }
        return out
    }
}

// MARK: - Registry (one log per job)

@MainActor
final class JobLogCenter {
    static let shared = JobLogCenter()
    private var models: [UUID: LogModel] = [:]

    func model(for job: JobRun) -> LogModel {
        if let m = models[job.id] { return m }
        let m = LogModel(title: job.name + " \u{2014} " + job.program.title, fileURL: job.outputURL)
        models[job.id] = m
        return m
    }

    func register(_ model: LogModel, for id: UUID) { models[id] = model }
    func existing(for id: UUID) -> LogModel? { models[id] }
    func forget(_ id: UUID) { models[id] = nil }
}

// MARK: - Windows

@MainActor
enum LogWindow {
    private static var windows: [UUID: Ptr] = [:]

    static func show(job: JobRun) {
        let model = JobLogCenter.shared.model(for: job)
        show(id: job.id, model: model, tail: model.isPushed ? nil : job.outputURL)
    }

    static func show(id: UUID, model: LogModel, tail: URL? = nil) {
        if let w = windows[id] { gtk_window_present(cast(w)); return }
        let viewer = LogViewerView(model: model, tailFile: tail, jobID: JobQueue.shared.job(id) != nil ? id : nil)
        let w = viewer.makeWindow(title: model.title, width: 820, height: 540)
        windows[id] = w
        Signal.bool(w, "close-request") { windows[id] = nil; return false }
        gtk_window_present(cast(w))
    }
}

@MainActor
enum FileViewerWindow {
    private static var windows: [String: Ptr] = [:]
    static let maxLines = 2_000_000

    static func show(url: URL, title: String, note: String? = nil, live: Bool, jobID: UUID? = nil) {
        let key = url.standardizedFileURL.path
        if let w = windows[key] { gtk_window_present(cast(w)); return }
        let model = LogModel(title: title, fileURL: url, maxLines: maxLines)
        model.note = note
        if !live { model.loadFile(url) }
        let viewer = LogViewerView(model: model, tailFile: live ? url : nil, showLineNumbers: true, followByDefault: live, jobID: jobID)
        let w = viewer.makeWindow(title: title, width: 860, height: 600)
        windows[key] = w
        Signal.bool(w, "close-request") { windows[key] = nil; return false }
        gtk_window_present(cast(w))
    }
}

// MARK: - GTK helpers (text tags need GValue-based property setting: the C setters are variadic)

@MainActor enum TextTags {
    static func make(_ buffer: UnsafeMutablePointer<GtkTextBuffer>?, name: String, background: String?, foreground: String? = nil, bold: Bool = false) -> UnsafeMutablePointer<GtkTextTag>? {
        let tag = gtk_text_tag_new(name)
        func setString(_ prop: String, _ s: String) {
            var v = GValue()
            g_value_init(&v, GType(16 << 2))   // G_TYPE_STRING
            g_value_set_string(&v, s)
            g_object_set_property(UnsafeMutablePointer<GObject>(OpaquePointer(tag)), prop, &v)
            g_value_unset(&v)
        }
        if let background { setString("background", background) }
        if let foreground { setString("foreground", foreground) }
        if bold {
            var v = GValue()
            g_value_init(&v, GType(6 << 2))    // G_TYPE_INT
            g_value_set_int(&v, 700)
            g_object_set_property(UnsafeMutablePointer<GObject>(OpaquePointer(tag)), "weight", &v)
            g_value_unset(&v)
        }
        gtk_text_tag_table_add(gtk_text_buffer_get_tag_table(buffer), tag)
        g_object_unref(tag)
        return tag
    }
}

// MARK: - Viewer

/// Streaming log viewer: monospaced text that follows the end, with search, line count and file actions.
@MainActor
final class LogViewerView {
    let model: LogModel
    let tailFile: URL?
    let showLineNumbers: Bool
    let jobID: UUID?
    private(set) var root: Ptr!

    private var textView: Ptr!
    private var buffer: UnsafeMutablePointer<GtkTextBuffer>?
    private var gutter: Ptr?
    private var endMark: UnsafeMutablePointer<GtkTextMark>?
    private var navMark: UnsafeMutablePointer<GtkTextMark>?
    private var matchTag: UnsafeMutablePointer<GtkTextTag>?
    private var currentTag: UnsafeMutablePointer<GtkTextTag>?
    private var followToggle: Ptr!
    private var copyButton: Ptr!
    private var matchLabel: Ptr!
    private var prevButton: Ptr!
    private var nextButton: Ptr!
    private var liveLabel: Ptr!
    private var countLabel: Ptr!
    private var droppedLabel: Ptr!
    private var revealButton: Ptr!
    private var editorButton: Ptr!
    private var inputButton: Ptr?
    private var outputButton: Ptr?
    private var openButton: Ptr?

    private var autoScroll: Bool
    private var query = ""
    private var matches: [(Int32, Int32)] = []   // char offsets
    private var matchIndex = 0
    private var appliedLines = 0
    private var appliedGeneration = -1
    private var observer: Int?
    private var queueObserver: Int?
    private var lineCount = 1

    init(model: LogModel, tailFile: URL? = nil, initialSearch: String = "", showLineNumbers: Bool = false,
         followByDefault: Bool = true, jobID: UUID? = nil) {
        self.model = model
        self.tailFile = tailFile
        self.showLineNumbers = showLineNumbers
        self.jobID = jobID
        self.autoScroll = followByDefault
        self.query = initialSearch
        build()
    }

    /// A top-level window holding this viewer; starts tailing while it is open.
    func makeWindow(title: String, width: Int32, height: Int32) -> Ptr {
        let w = raw(gtk_window_new())!
        gtk_window_set_title(cast(w), title)
        gtk_window_set_default_size(cast(w), width, height)
        gtk_window_set_child(cast(w), cast(root))
        if let t = tailFile { model.startTailing(t) }
        let retained = self
        Signal.bool(w, "close-request") {
            if retained.tailFile != nil { retained.model.stopTailing() }
            retained.detach()
            return false
        }
        // Keep the viewer alive as long as the window.
        let key = raw(gtk_event_controller_key_new())!
        Signal.key(key, "key-pressed") { kv, _, state in
            if kv == UInt32(GDK_KEY_Escape) { gtk_window_close(cast(w)); return true }
            if (state & GDK_CONTROL_MASK.rawValue) != 0 && (kv == UInt32(GDK_KEY_f) || kv == UInt32(GDK_KEY_F)) { retained.focusSearch(); return true }
            _ = retained
            return false
        }
        gtk_widget_add_controller(cast(w), cast(key))
        return w
    }

    private var searchEntry: Ptr!
    func focusSearch() { W(searchEntry).grabFocus() }

    func detach() {
        if let o = observer { model.removeObserver(o); observer = nil }
        if let o = queueObserver { JobQueue.shared.removeObserver(o); queueObserver = nil }
    }

    private func build() {
        // Toolbar
        searchEntry = Gtk.searchEntry(placeholder: showLineNumbers ? "Search" : "Search log") { [weak self] q in self?.setQuery(q) }
        W(searchEntry).size(240, -1)
        Signal.void(searchEntry, "activate") { [weak self] in self?.step(1) }
        Signal.void(searchEntry, "next-match") { [weak self] in self?.step(1) }
        Signal.void(searchEntry, "previous-match") { [weak self] in self?.step(-1) }
        matchLabel = Gtk.label("", css: "dim-label")
        prevButton = Gtk.button("", icon: "go-up-symbolic") { [weak self] in self?.step(-1) }
        W(prevButton).tooltip("Previous match")
        nextButton = Gtk.button("", icon: "go-down-symbolic") { [weak self] in self?.step(1) }
        W(nextButton).tooltip("Next match")
        let spacer = Gtk.label(""); W(spacer).hexpand()
        let bar = Gtk.hbox(6, [searchEntry, matchLabel, prevButton, nextButton, spacer])
        if let id = jobID {
            let ib = Gtk.button("Input", icon: "text-x-generic-symbolic") { JobQueue.shared.showInput(id) }
            let ob = Gtk.button("Output", icon: "document-open-symbolic") { JobQueue.shared.showOutput(id) }
            let vb = Gtk.button("Open in VibeView", icon: "go-next-symbolic") { JobQueue.shared.openResult(id) }
            W(vb).tooltip("Open the output (with its orbitals, modes and trajectory) as a VibeView document")
            inputButton = ib; outputButton = ob; openButton = vb
            for b in [ib, ob, vb] { Gtk.append(bar, b) }
            queueObserver = JobQueue.shared.observe { [weak self] in self?.refreshJobButtons() }
        }
        followToggle = Gtk.toggle("Follow", icon: nil, active: autoScroll) { [weak self] on in
            guard let self else { return }
            self.autoScroll = on
            if on { self.scrollToEnd() }
        }
        W(followToggle).tooltip("Keep the newest output in view")
        copyButton = Gtk.button("Copy All", icon: "edit-copy-symbolic") { [weak self] in self?.copyAll() }
        W(copyButton).tooltip("Copy the whole visible log")
        revealButton = Gtk.button("", icon: "folder-open-symbolic") { [weak self] in self?.reveal() }
        W(revealButton).tooltip("Show the file in the file manager")
        editorButton = Gtk.button("Open in Text Editor", icon: "accessories-text-editor-symbolic") { [weak self] in self?.openInEditor() }
        W(editorButton).tooltip("Open the file with the default text editor")
        for b in [followToggle!, copyButton!, revealButton!, editorButton!] { Gtk.append(bar, b) }
        W(bar).margins(top: 6, bottom: 6, start: 10, end: 10)

        // Text
        textView = Gtk.textView(monospace: true, editable: false, wrap: false)
        gtk_text_view_set_cursor_visible(cast(textView), 0)
        gtk_text_view_set_bottom_margin(cast(textView), 6)
        gtk_text_view_set_right_margin(cast(textView), 6)
        buffer = Gtk.buffer(textView)
        var end = GtkTextIter()
        gtk_text_buffer_get_end_iter(buffer, &end)
        endMark = gtk_text_buffer_create_mark(buffer, "vv-end", &end, 0)
        navMark = gtk_text_buffer_create_mark(buffer, "vv-nav", &end, 1)
        matchTag = TextTags.make(buffer, name: "vv-match", background: "rgba(246,211,45,0.45)")
        currentTag = TextTags.make(buffer, name: "vv-current", background: "#ff9f0a", foreground: "#000000")
        if showLineNumbers {
            let g = Gtk.drawingArea { [weak self] cr, w, h in self?.drawGutter(cr, w, h) }
            W(g).size(40, -1)
            gtk_text_view_set_gutter(cast(textView), GTK_TEXT_WINDOW_LEFT, cast(g))
            gutter = g
            if let adj = gtk_scrollable_get_vadjustment(cast(textView)) {
                Signal.void(raw(adj)!, "value-changed") { [weak self] in if let g = self?.gutter { W(g).queueDraw() } }
            }
        }
        let scroll = Gtk.scrolled(textView)
        W(scroll).vexpand().hexpand()
        // Scrolling up by hand stops following (like the macOS viewer's manual scroll).
        let sc = raw(gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_VERTICAL))!
        Signal.xyBool(sc, "scroll") { [weak self] _, dy in
            if dy < 0, let self, self.autoScroll { self.autoScroll = false; Gtk.setToggle(self.followToggle, false) }
            return false
        }
        W(textView).addController(sc)

        // Status bar
        liveLabel = Gtk.markup("<span foreground='#2ec27e'>\u{25CF} Live</span>")
        countLabel = Gtk.label("")
        droppedLabel = Gtk.markup("")
        let noteLabel = Gtk.label(model.note ?? "", selectable: true)
        Gtk.ellipsize(noteLabel, PANGO_ELLIPSIZE_MIDDLE)
        W(noteLabel).visible(model.note != nil).hexpand()
        let pathLabel = Gtk.label(model.fileURL?.path ?? "", xalign: 1, css: "dim-label")
        Gtk.ellipsize(pathLabel, PANGO_ELLIPSIZE_MIDDLE)
        W(pathLabel).hexpand()
        let status = Gtk.hbox(10, [liveLabel, countLabel, droppedLabel, noteLabel, pathLabel])
        W(status).margins(top: 4, bottom: 5, start: 10, end: 10).css("caption")

        root = Gtk.vbox(0, [bar, Gtk.separator(), scroll, Gtk.separator(), status])
        W(root).size(560, 300)

        observer = model.observe { [weak self] in self?.sync() }
        if !query.isEmpty { Gtk.setText(searchEntry, query) }
        sync()
        refreshJobButtons()
    }

    // MARK: Sync with the model

    private func sync() {
        var textChanged = false
        if appliedGeneration != model.generation || appliedLines > model.lines.count {
            appliedGeneration = model.generation
            gtk_text_buffer_set_text(buffer, model.lines.joined(separator: "\n"), -1)
            appliedLines = model.lines.count
            lineCount = max(1, model.lines.count)
            textChanged = true
        } else if appliedLines < model.lines.count {
            let new = model.lines[appliedLines...]
            let text = (appliedLines > 0 ? "\n" : "") + new.joined(separator: "\n")
            var end = GtkTextIter()
            gtk_text_buffer_get_end_iter(buffer, &end)
            gtk_text_buffer_insert(buffer, &end, text, -1)
            appliedLines = model.lines.count
            lineCount = max(1, model.lines.count)
            textChanged = true
        }
        if textChanged {
            recomputeMatches()
            if autoScroll { scrollToEnd() }
            if let g = gutter {
                let digits = max(3, String(lineCount).count)
                W(g).size(Int32(digits * 7 + 14), -1)
                W(g).queueDraw()
            }
        }
        W(liveLabel).visible(model.isLive)
        Gtk.setLabel(countLabel, "\(model.totalLines) line\(model.totalLines == 1 ? "" : "s")")
        if model.droppedLines > 0 {
            Gtk.setMarkup(droppedLabel, "<span foreground='#e66100'>showing the last \(model.lines.count)</span>")
            W(droppedLabel).visible(true)
        } else { W(droppedLabel).visible(false) }
        let hasFile = model.fileURL != nil
        W(revealButton).sensitive(hasFile)
        W(editorButton).sensitive(hasFile)
    }

    private func refreshJobButtons() {
        guard let id = jobID else { return }
        let job = JobQueue.shared.job(id)
        let fm = FileManager.default
        if let b = inputButton { W(b).sensitive(job.map { fm.fileExists(atPath: $0.inputURL.path) } ?? false) }
        if let b = outputButton { W(b).sensitive(job.map { fm.fileExists(atPath: $0.outputURL.path) } ?? false) }
        if let b = openButton { W(b).sensitive(job.map { fm.fileExists(atPath: $0.outputURL.path) || $0.finalGeometryURL != nil } ?? false) }
    }

    private func scrollToEnd() {
        MainLoop.idle { [weak self] in
            guard let self else { return }
            var end = GtkTextIter()
            gtk_text_buffer_get_end_iter(self.buffer, &end)
            gtk_text_buffer_move_mark(self.buffer, self.endMark, &end)
            gtk_text_view_scroll_to_mark(cast(self.textView), self.endMark, 0, 0, 0, 1)
        }
    }

    // MARK: Search

    private func setQuery(_ q: String) {
        query = q
        matchIndex = 0
        recomputeMatches()
        if !matches.isEmpty { showCurrent() }
    }

    private func recomputeMatches() {
        var s = GtkTextIter(), e = GtkTextIter()
        gtk_text_buffer_get_bounds(buffer, &s, &e)
        gtk_text_buffer_remove_tag(buffer, matchTag, &s, &e)
        gtk_text_buffer_remove_tag(buffer, currentTag, &s, &e)
        matches.removeAll(keepingCapacity: true)
        if !query.isEmpty {
            var it = s
            var ms = GtkTextIter(), me = GtkTextIter()
            let flags = GtkTextSearchFlags(GTK_TEXT_SEARCH_CASE_INSENSITIVE.rawValue | GTK_TEXT_SEARCH_TEXT_ONLY.rawValue)
            while matches.count < 5000, gtk_text_iter_forward_search(&it, query, flags, &ms, &me, nil) != 0 {
                matches.append((gtk_text_iter_get_offset(&ms), gtk_text_iter_get_offset(&me)))
                gtk_text_buffer_apply_tag(buffer, matchTag, &ms, &me)
                it = me
                if gtk_text_iter_equal(&ms, &me) != 0 { if gtk_text_iter_forward_char(&it) == 0 { break } }
            }
        }
        if matchIndex >= matches.count { matchIndex = max(0, matches.count - 1) }
        paintCurrent()
        updateMatchLabel()
    }

    private func paintCurrent() {
        var s = GtkTextIter(), e = GtkTextIter()
        gtk_text_buffer_get_bounds(buffer, &s, &e)
        gtk_text_buffer_remove_tag(buffer, currentTag, &s, &e)
        guard matches.indices.contains(matchIndex) else { return }
        let (a, b) = matches[matchIndex]
        var ms = GtkTextIter(), me = GtkTextIter()
        gtk_text_buffer_get_iter_at_offset(buffer, &ms, a)
        gtk_text_buffer_get_iter_at_offset(buffer, &me, b)
        gtk_text_buffer_apply_tag(buffer, currentTag, &ms, &me)
    }

    private func updateMatchLabel() {
        let has = !query.isEmpty
        W(matchLabel).visible(has); W(prevButton).visible(has); W(nextButton).visible(has)
        W(prevButton).sensitive(!matches.isEmpty); W(nextButton).sensitive(!matches.isEmpty)
        if matches.isEmpty {
            Gtk.setMarkup(matchLabel, "<span foreground='#e01b24'>No matches</span>")
        } else {
            Gtk.setLabel(matchLabel, "\(matchIndex + 1) of \(matches.count)\(matches.count >= 5000 ? "+" : "")")
        }
    }

    private func step(_ d: Int) {
        guard !matches.isEmpty else { return }
        if autoScroll { autoScroll = false; Gtk.setToggle(followToggle, false) }
        matchIndex = (matchIndex + d + matches.count) % matches.count
        paintCurrent()
        updateMatchLabel()
        showCurrent()
    }

    private func showCurrent() {
        guard matches.indices.contains(matchIndex) else { return }
        if autoScroll { autoScroll = false; Gtk.setToggle(followToggle, false) }
        var it = GtkTextIter()
        gtk_text_buffer_get_iter_at_offset(buffer, &it, matches[matchIndex].0)
        gtk_text_buffer_move_mark(buffer, navMark, &it)
        gtk_text_view_scroll_to_mark(cast(textView), navMark, 0.1, 1, 0.1, 0.4)
    }

    // MARK: Actions

    private func copyAll() {
        Clipboard.setText(root, model.joinedText)
        Gtk.setButtonLabel(copyButton, "Copied")
        MainLoop.after(1.5) { [weak self] in
            guard let self else { return }
            // Restore the icon+label child (set_label replaced it with a plain label).
            let content = Gtk.hbox(6, [Gtk.image("edit-copy-symbolic"), Gtk.label("Copy All")])
            gtk_button_set_child(cast(self.copyButton), cast(content))
        }
    }

    private func reveal() {
        guard let u = model.fileURL else { return }
        let target = FileManager.default.fileExists(atPath: u.path) ? u : u.deletingLastPathComponent()
        Desktop.showInFileManager(target)
    }

    private func openInEditor() {
        guard let u = model.fileURL, FileManager.default.fileExists(atPath: u.path) else { return }
        Desktop.open(u, window: W(root).root)
    }

    // MARK: Line numbers

    private func drawGutter(_ cr: OpaquePointer, _ w: Int32, _ h: Int32) {
        guard let tv: UnsafeMutablePointer<GtkTextView> = cast(textView) else { return }
        var rect = GdkRectangle()
        gtk_text_view_get_visible_rect(tv, &rect)
        var color = GdkRGBA()
        gtk_widget_get_color(cast(gutter), &color)
        cairo_set_source_rgba(cr, Double(color.red), Double(color.green), Double(color.blue), 0.55)
        cairo_select_font_face(cr, "monospace", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
        cairo_set_font_size(cr, 10)
        var iter = GtkTextIter()
        var top: Int32 = 0
        gtk_text_view_get_line_at_y(tv, &iter, rect.y, &top)
        var guardCount = 0
        while guardCount < 2000 {
            guardCount += 1
            var y: Int32 = 0, lh: Int32 = 0
            gtk_text_view_get_line_yrange(tv, &iter, &y, &lh)
            if y > rect.y + rect.height { break }
            var wy: Int32 = 0
            gtk_text_view_buffer_to_window_coords(tv, GTK_TEXT_WINDOW_LEFT, 0, y, nil, &wy)
            let label = "\(gtk_text_iter_get_line(&iter) + 1)"
            var ext = cairo_text_extents_t()
            cairo_text_extents(cr, label, &ext)
            cairo_move_to(cr, Double(w) - ext.x_advance - 6, Double(wy) + Double(lh) * 0.5 + ext.height * 0.5)
            cairo_show_text(cr, label)
            if gtk_text_iter_forward_line(&iter) == 0 { break }
        }
        cairo_set_source_rgba(cr, Double(color.red), Double(color.green), Double(color.blue), 0.15)
        cairo_rectangle(cr, Double(w) - 1, 0, 1, Double(h))
        cairo_fill(cr)
    }
}
