// Command console: coloured scrollback, completion strip and a prompt line; commands act on the window's editor.
// Linux port of VibeViewApp/Console/{ConsoleView,AppCommandContext}.swift.
import Foundation
import CGtk
import MolCore
import MolIO
import MolRender
import MolCommand
import MolAnalysis

/// `CommandContext` for one document window: commands act on its editor, renderer and file location (0-based atoms).
@MainActor
final class AppCommandContext: @preconcurrency CommandContext {
    private weak var editor: EditorModel?
    var currentDirectory: URL
    /// The window's editor (app commands such as `smiles` and `draw` act on it).
    var editorRef: EditorModel? { editor }

    init(editor: EditorModel) {
        self.editor = editor
        currentDirectory = editor.fileURL?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private var ed: EditorModel {
        get throws {
            guard let e = editor else { throw CommandError("the window is closed") }
            return e
        }
    }

    /// The window's editor (nil once the window is closed); used by the 0.5.2 `focus`/`symmetry` commands.
    var windowEditor: EditorModel? { editor }

    var molecule: Molecule { editor?.molecule ?? Molecule() }
    var selection: Set<Int> {
        get { editor?.selection ?? [] }
        set { editor?.selection = newValue.filter { $0 < molecule.atoms.count } }
    }

    func open(urls: [URL]) throws {
        for u in urls {
            guard FileManager.default.fileExists(atPath: u.path) else { throw CommandError("no such file: \(u.path)") }
            DocumentOpener.openOrSession(u)
        }
    }

    func save(to url: URL, format: MoleculeFileFormat?) throws {
        let e = try ed
        let ext = format?.fileExtensions.first ?? url.pathExtension
        guard !ext.isEmpty else { throw CommandError("give the file an extension (.xyz, .pdb, .mol, .sdf, .cml, .gjf)") }
        do { try IOBridge.write(e.molecule, ext: ext).write(to: url) }
        catch { throw CommandError("could not save \(url.lastPathComponent): \(error.localizedDescription)") }
    }

    func close() {
        guard let w = editor?.actionsWindow else { return }
        MainLoop.idle { gtk_window_close(cast(w)) }
    }

    func setMolecule(_ m: Molecule, actionName: String) { editor?.replaceMolecule(m, actionName: actionName) }
    func setHydrogensVisible(_ visible: Bool) { editor?.renderOptions.showHydrogens = visible }

    func setStyle(_ style: DisplayStyleName) {
        let s: RenderStyle = switch style { case .ball: .ballAndStick; case .stick: .tube; case .spacefill: .spaceFilling; case .wire: .wireframe; case .cartoon: .cartoon }
        editor?.setStyle(s)
    }

    func setLabels(_ kind: LabelKind?) {
        let l: LabelMode = switch kind { case .none: .none; case .atoms?: .elementIndex; case .charges?: .charge }
        editor?.setLabels(l)
    }

    func addMeasurement(atoms: [Int]) { editor?.addMonitor(for: atoms) }

    func rotate(axis: Axis, degrees: Double) {
        guard let cam = editor?.viewport.renderer.camera else { return }
        let rad = degrees * .pi / 180
        switch axis {
        case .z: cam.roll(radians: rad)
        case .y: cam.orbit(dx: rad / cam.orbitSensitivity, dy: 0)
        case .x: cam.orbit(dx: 0, dy: rad / cam.orbitSensitivity)
        }
    }

    func fitView() { editor?.fitView() }
    func viewAlong(_ axis: Axis) { editor?.standardView(axis == .x ? .alongX : axis == .y ? .alongY : .alongZ) }

    func addHydrogens() throws { try ed.addHydrogens() }
    func runXTBOptimization(options: [String]) throws {
        let e = try ed
        guard !e.molecule.atoms.isEmpty else { throw CommandError("nothing to optimize") }
        e.optimizeWithXTB()
    }

    func showOrbital(_ which: OrbitalSelector) throws {
        let e = try ed
        guard let orbs = e.result?.orbitals, !orbs.isEmpty else { throw CommandError("this document has no orbitals") }
        let alpha = orbs.filter { $0.spin != .beta }
        guard let homo = alpha.filter(\.occupied).map(\.index).max() else { throw CommandError("no occupied orbitals") }
        let idx: Int = switch which { case .homo(let k): homo + k; case .lumo(let k): homo + 1 + k; case .index(let n): n }
        guard alpha.contains(where: { $0.index == idx }) else { throw CommandError("no orbital \(idx)") }
        e.activeOrbitalIndex = idx
        e.showResults = true
    }

    func showVibration(_ mode: Int?) throws {
        let e = try ed
        guard let m = mode, m > 0 else { e.activeModeIndex = nil; return }
        guard let modes = e.result?.normalModes, modes.indices.contains(m - 1) else {
            throw CommandError("no vibrational mode \(m)\(e.result?.normalModes.isEmpty == false ? " (1–\(e.result!.normalModes.count))" : "")")
        }
        e.activeModeIndex = m - 1
        e.showResults = true
    }

    func exportImage(to url: URL, width: Int?, height: Int?) throws {
        var r = ImageExportRequest()
        r.width = width; r.height = height
        try exportImage(r, to: url)
    }

    func exportImage(_ request: ImageExportRequest, to url: URL) throws {
        do { try ed.exportImage(request, to: url) } catch let e as CommandError { throw e }
        catch { throw CommandError("image export failed: \((error as? LocalizedError)?.errorDescription ?? "\(error)")") }
    }

    func exportAnimation(_ request: AnimationExportRequest, to url: URL) throws -> String {
        do { return try ed.runAnimationExport(request, to: url) } catch let e as CommandError { throw e }
        catch { throw CommandError((error as? LocalizedError)?.errorDescription ?? "\(error)") }
    }

    func exportTable(_ table: CSVTableName, to url: URL) throws {
        let t: ResultTables.Table = switch table {
        case .frequencies: .frequencies; case .orbitals: .orbitals; case .states: .states; case .energies: .energies; case .charges: .charges
        }
        do { try ed.writeTable(t, to: url) } catch let e as CommandError { throw e }
        catch { throw CommandError((error as? LocalizedError)?.errorDescription ?? "\(error)") }
    }

    func exportStructure(to url: URL, allFrames: Bool, selectedOnly: Bool) throws -> String {
        do { return try ed.writeStructure(to: url, allFrames: allFrames, selectedOnly: selectedOnly) } catch let e as CommandError { throw e }
        catch { throw CommandError((error as? LocalizedError)?.errorDescription ?? "\(error)") }
    }

    func undo() -> Bool { guard let e = editor, e.canUndo else { return false }; e.undo(); return true }
    func redo() -> Bool { guard let e = editor, e.canRedo else { return false }; e.redo(); return true }
}

/// Bottom console panel.
@MainActor
final class ConsolePanel {
    enum Kind { case input, info, warning, error }

    let root: Ptr
    let context: AppCommandContext
    private(set) lazy var executor = CommandExecutor(context: context, registry: .app())
    private var history = CommandHistory(maxCount: 1000)
    private let view: Ptr
    private let entry: Ptr
    private let completionLabel: Ptr
    private let scroller: Ptr
    private var lineCount = 0
    private var tags: [Kind: UnsafeMutablePointer<GtkTextTag>] = [:]

    static var historyURL: URL {
        let base = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share")
        let dir = base.appendingPathComponent(AppInfo.name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("command-history.txt")
    }

    init(editor: EditorModel) {
        context = AppCommandContext(editor: editor)
        view = Gtk.textView(monospace: true, editable: false, wrap: true)
        gtk_text_view_set_cursor_visible(cast(view), 0)
        W(view).css("vv-console")
        gtk_text_view_set_bottom_margin(cast(view), 4)
        scroller = Gtk.scrolled(view)
        W(scroller).vexpand()
        completionLabel = Gtk.label("", css: "vv-caption")
        W(completionLabel).margins(start: 8, end: 8).visible(false)
        Gtk.ellipsize(completionLabel)
        let prompt = Gtk.markup("<span weight='bold' foreground='#3584e4'>›</span>")
        entry = Gtk.entry("", placeholder: "command (help, open, cd, ls, select, style, measure, xtb opt…)")
        gtk_entry_set_has_frame(cast(entry), 0)
        W(entry).hexpand().css("vv-console-entry")
        let line = Gtk.hbox(6, [prompt, entry])
        W(line).margins(top: 3, bottom: 3, start: 8, end: 8)
        root = Gtk.vbox(0, [Gtk.separator(), scroller, completionLabel, Gtk.separator(), line])
        W(root).size(-1, 180)
        makeTags()

        try? history.load(from: Self.historyURL)
        append(.info, "\(AppInfo.name) command line. Type “help” for the list of commands; Tab completes, ↑/↓ recall history.")
        append(.info, "Working folder: \(context.currentDirectory.path)")

        Signal.void(entry, "activate") { [weak self] in self?.submit() }
        let keys = raw(gtk_event_controller_key_new())!
        gtk_event_controller_set_propagation_phase(cast(keys), GTK_PHASE_CAPTURE)
        Signal.key(keys, "key-pressed") { [weak self] kv, _, _ in
            guard let self else { return false }
            switch Int32(kv) {
            case GDK_KEY_Up: self.recall(previous: true); return true
            case GDK_KEY_Down: self.recall(previous: false); return true
            case GDK_KEY_Tab, GDK_KEY_ISO_Left_Tab: self.complete(); return true
            default: return false
            }
        }
        W(entry).addController(keys)
        Signal.void(root, "map") { [weak self] in
            guard let self else { return }
            MainLoop.idle { W(self.entry).grabFocus() }
        }
    }

    func focus() { W(entry).grabFocus() }

    private func makeTags() {
        let table = gtk_text_buffer_get_tag_table(Gtk.buffer(view))
        func tag(_ k: Kind, color: String?, bold: Bool) {
            let t = gtk_text_tag_new(nil)!
            if let color {
                var v = GValue()
                g_value_init(&v, GType(16 << 2))   // G_TYPE_STRING
                g_value_set_string(&v, color)
                g_object_set_property(UnsafeMutablePointer(OpaquePointer(t)), "foreground", &v)
                g_value_unset(&v)
            }
            if bold {
                var v = GValue()
                g_value_init(&v, GType(6 << 2))    // G_TYPE_INT
                g_value_set_int(&v, 700)
                g_object_set_property(UnsafeMutablePointer(OpaquePointer(t)), "weight", &v)
                g_value_unset(&v)
            }
            gtk_text_tag_table_add(table, t)
            tags[k] = t
        }
        tag(.input, color: nil, bold: true)
        tag(.info, color: "#8a8a8f", bold: false)
        tag(.warning, color: "#e5a50a", bold: false)
        tag(.error, color: "#e01b24", bold: false)
    }

    func append(_ kind: Kind, _ text: String) {
        let buf = Gtk.buffer(view)
        for l in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var end = GtkTextIter()
            gtk_text_buffer_get_end_iter(buf, &end)
            let start = gtk_text_iter_get_offset(&end)
            let s = (lineCount == 0 ? "" : "\n") + String(l)
            gtk_text_buffer_insert(buf, &end, s, -1)
            var a = GtkTextIter(), b = GtkTextIter()
            gtk_text_buffer_get_iter_at_offset(buf, &a, start)
            gtk_text_buffer_get_end_iter(buf, &b)
            if let t = tags[kind] { gtk_text_buffer_apply_tag(buf, t, &a, &b) }
            lineCount += 1
        }
        if lineCount > 5000 {
            var a = GtkTextIter(), b = GtkTextIter()
            gtk_text_buffer_get_start_iter(buf, &a)
            gtk_text_buffer_get_iter_at_line(buf, &b, Int32(lineCount - 5000))
            gtk_text_buffer_delete(buf, &a, &b)
            lineCount = 5000
        }
        MainLoop.idle { [weak self] in
            guard let self else { return }
            var end = GtkTextIter()
            gtk_text_buffer_get_end_iter(Gtk.buffer(self.view), &end)
            let mark = gtk_text_buffer_create_mark(Gtk.buffer(self.view), nil, &end, 0)
            gtk_text_view_scroll_to_mark(cast(self.view), mark, 0, 0, 0, 1)
            gtk_text_buffer_delete_mark(Gtk.buffer(self.view), mark)
        }
    }

    private func setCompletions(_ c: [String]) {
        Gtk.setLabel(completionLabel, c.joined(separator: "   "))
        W(completionLabel).visible(!c.isEmpty)
    }

    func submit() {
        let line = Gtk.text(entry).trimmingCharacters(in: .whitespaces)
        Gtk.setText(entry, "")
        setCompletions([])
        guard !line.isEmpty else { return }
        append(.input, "› " + line)
        history.add(line)
        try? history.save(to: Self.historyURL)
        if line == "clear" { Gtk.setTextViewText(view, ""); lineCount = 0; return }
        for r in executor.execute(line) {
            for m in r.messages {
                append(m.level == .error ? .error : m.level == .warning ? .warning : .info, m.text)
            }
        }
        focus()
    }

    private func setInput(_ s: String) {
        Gtk.setText(entry, s)
        gtk_editable_set_position(cast(entry), -1)
    }

    func recall(previous: Bool) {
        if let s = previous ? history.previous() : history.next() { setInput(s) }
        else if !previous { setInput("") }
    }

    /// Complete the last word; a unique candidate is inserted, several are listed.
    func complete() {
        let input = Gtk.text(entry)
        let cands = CommandCompleter.candidates(for: input, cwd: context.currentDirectory, molecule: context.molecule,
                                                registry: executor.registry)
        guard !cands.isEmpty else { setCompletions([]); Beep.play(); return }
        let words = input.split(separator: " ", omittingEmptySubsequences: false)
        let partial = input.last == " " ? "" : String(words.last ?? "")
        let common = cands.dropFirst().reduce(cands[0]) { a, b in String(zip(a, b).prefix { $0 == $1 }.map(\.0)) }
        let base = input.dropLast(partial.count)
        let pick = cands.count == 1 ? cands[0] : common
        let name = partial.contains("/") && !pick.contains("/") ? String(partial[...partial.lastIndex(of: "/")!]) + pick : pick
        if name.count >= partial.count { setInput(base + name + (cands.count == 1 && !name.hasSuffix("/") ? " " : "")) }
        setCompletions(cands.count > 1 ? Array(cands.prefix(40)) : [])
    }
}
