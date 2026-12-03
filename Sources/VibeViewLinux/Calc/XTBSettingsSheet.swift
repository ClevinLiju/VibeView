import Foundation
import CGtk
import CGtkShim
import MolCore
import MolBuild
import MolCompute

// Linux port of VibeViewApp/Calc/XTBSettingsSheet.swift: every xtb option in one sheet with a live command-line
// preview; runs through the job queue with a streaming log and loads the optimized geometry back (undoable).

// MARK: - Persistence and helpers

enum XTBSettingsStore {
    static let key = "vibeview.xtb.settings"

    static func load(_ defaults: UserDefaults = .standard) -> XTBSettings {
        guard let data = defaults.data(forKey: key), let s = try? JSONDecoder().decode(XTBSettings.self, from: data) else {
            return XTBSettings(threads: max(1, min(8, ProcessInfo.processInfo.activeProcessorCount / 2)))
        }
        return s
    }

    static func save(_ settings: XTBSettings, _ defaults: UserDefaults = .standard) {
        var s = settings
        s.charge = nil; s.uhf = nil
        if let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: key) }
    }
}

/// Shell-like word splitting: whitespace separates words; single and double quotes group; backslash escapes.
enum ShellWords {
    static func split(_ text: String) -> (words: [String], unbalanced: Bool) {
        var words: [String] = [], cur = "", inWord = false
        var quote: Character? = nil
        var escape = false
        for ch in text {
            if escape { cur.append(ch); escape = false; inWord = true; continue }
            if ch == "\\" && quote != "'" { escape = true; continue }
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch) }
                continue
            }
            if ch == "\"" || ch == "'" { quote = ch; inWord = true; continue }
            if ch == " " || ch == "\t" || ch == "\n" {
                if inWord { words.append(cur); cur = ""; inWord = false }
                continue
            }
            cur.append(ch); inWord = true
        }
        if inWord { words.append(cur) }
        return (words, quote != nil)
    }

    static func join(_ words: [String]) -> String {
        words.map { w in
            w.isEmpty || w.contains(where: { " \t\"'\\".contains($0) }) ? "\"" + w.replacingOccurrences(of: "\"", with: "\\\"") + "\"" : w
        }.joined(separator: " ")
    }
}

extension XTBTask {
    var sheetTitle: String {
        switch self { case .singlePoint: "Single point"; case .optimize: "Geometry optimization"; case .hessian: "Optimization + frequencies" }
    }
}

// MARK: - Running xtb through the job queue

@MainActor
enum XTBJobRunner {
    struct Outcome {
        var energy: Double
        var converged: Bool?
        var cycles: Int?
        var atoms: Int
        var logLines: Int
        var geometryReplaced: Bool
        var directory: URL
    }

    @discardableResult
    static func run(editor: EditorModel, settings: XTBSettings, showLog: Bool = true,
                    completion: ((Result<Outcome, Error>) -> Void)? = nil) -> UUID? {
        let molecule = editor.molecule
        let problems = settings.validationErrors(molecule: molecule)
        guard problems.isEmpty else { editor.statusMessage = "xtb: " + problems[0]; return nil }
        let queue = JobQueue.shared
        queue.refreshAvailability()
        guard let exe = queue.resolveExecutable(.xtb) ?? XTBRunner.locate() else {
            editor.statusMessage = ProgramLocator.notFoundMessage(.xtb); return nil
        }
        let baseName = editor.fileURL?.deletingPathExtension().lastPathComponent
            ?? (molecule.title.isEmpty ? "molecule" : molecule.title)
        let dir = XTBOutputOptions.jobDirectory(name: baseName, documentURL: editor.fileURL)
        let handle = XTBRunner(executable: exe).stream(molecule, settings: settings, runDirectory: dir)

        let log = LogModel(title: "\(JobQueue.safeName(baseName)) \u{2014} xtb", fileURL: dir.appendingPathComponent("xtb.out"))
        log.isPushed = true
        log.isLive = true
        var setup = CalcSetup(molecule: molecule, program: .xtb)
        setup.jobType = settings.task == .singlePoint ? .energy : (settings.task == .hessian ? .optFreq : .optimize)
        setup.method = settings.method.title
        let id = queue.registerExternal(program: .xtb, name: baseName, directory: dir, outputURL: dir.appendingPathComponent("xtb.out"),
                                        setup: setup, commandLine: settings.commandLine(molecule: molecule), cancel: { handle.cancel() })
        JobLogCenter.shared.register(log, for: id)
        editor.statusMessage = "Running xtb (\(settings.method.title))\u{2026}"
        if showLog { LogWindow.show(id: id, model: log) }

        let isOptimizing = settings.task != .singlePoint
        Task { @MainActor in
            var scanner = LogScanner(program: .xtb)
            var lastPush = Date.distantPast
            let eventsTask = Task { @MainActor in
                for await ev in handle.events {
                    switch ev {
                    case .started(_, let cmd): log.enqueue("$ " + cmd)
                    case .stdout(let l), .stderr(let l): log.enqueue(l); scanner.feed(l + "\n")
                    case .file(let name, let l): if name != "xtbopt.log" { log.enqueue("[\(name)] " + l) }
                    case .finished(let code): log.enqueue("[xtb finished with exit code \(code)]")
                    }
                    if Date().timeIntervalSince(lastPush) > 0.4 {
                        lastPush = Date()
                        queue.updateExternal(id, tail: scanner.tailText, energies: scanner.energies)
                    }
                }
            }
            do {
                let result = try await handle.value
                await eventsTask.value
                log.flushNow(); log.isLive = false
                queue.updateExternal(id, tail: scanner.tailText, energies: scanner.energies)
                var replaced = false
                if isOptimizing, editor.molecule.atoms.count == result.molecule.atoms.count {
                    editor.replaceMolecule(result.molecule, actionName: "xtb Optimization")
                    replaced = true
                }
                let e = String(format: "%.6f Eh", result.energy)
                let conv: String
                switch result.converged {
                case .some(true): conv = ", converged" + (result.optimizationCycles.map { " in \($0) cycles" } ?? "")
                case .some(false): conv = ", NOT converged" + (result.optimizationCycles.map { " after \($0) cycles" } ?? "")
                case .none: conv = ""
                }
                let verb = isOptimizing ? (replaced ? "optimized geometry loaded" : "geometry not loaded (molecule changed)") : "single point"
                let normal = result.exitCode == 0 && result.converged != false
                // Optional clean-up, only after a successful run (failed runs keep their logs for diagnosis).
                var cleaned = ""
                if normal && XTBOutputOptions.deleteLogs {
                    let gone = XTBOutputOptions.removeLogs(in: result.workingDirectory)
                    if !gone.isEmpty { cleaned = "; deleted " + gone.joined(separator: ", ") }
                }
                editor.statusMessage = "xtb \(settings.method.title): E = \(e)\(conv); \(verb)\(cleaned)"
                queue.finishExternal(id, status: .finished(normal: normal), message: normal ? nil : "The optimization stopped before converging.")
                completion?(.success(Outcome(energy: result.energy, converged: result.converged, cycles: result.optimizationCycles,
                                             atoms: result.molecule.atoms.count, logLines: log.totalLines, geometryReplaced: replaced,
                                             directory: result.workingDirectory)))
            } catch {
                await eventsTask.value
                log.flushNow(); log.isLive = false
                if Task.isCancelled || error is CancellationError {
                    log.enqueue("[cancelled]"); log.flushNow()
                    queue.finishExternal(id, status: .cancelled)
                    editor.statusMessage = "xtb run cancelled"
                } else {
                    let m = error.localizedDescription
                    log.enqueue("[error] " + m); log.flushNow()
                    queue.finishExternal(id, status: .failed(m))
                    editor.statusMessage = "xtb failed: " + String(m.prefix(160))
                }
                completion?(.failure(error))
            }
        }
        return id
    }
}

// MARK: - Sheet

@MainActor
final class XTBSettingsSheet {
    static func present(editor: EditorModel, parent: Ptr) {
        let s = XTBSettingsSheet(editor: editor, parent: parent)
        open.append(s)
        s.sheet.present()
    }
    private static var open: [XTBSettingsSheet] = []

    let editor: EditorModel
    let sheet: SheetWindow
    private var settings: XTBSettings
    private var extraText: String
    private let queue = JobQueue.shared

    private var formHolder: Ptr!
    private var commandLabel: Ptr!
    private var notices: Ptr!
    private var messageLabel: Ptr!
    private var runButton: Ptr!
    private var formSignature = ""
    private var rebuildPending = false
    private var queueObserver: Int?

    private init(editor: EditorModel, parent: Ptr, initial: XTBSettings? = nil) {
        self.editor = editor
        let s = initial ?? XTBSettingsStore.load()
        settings = s
        extraText = ShellWords.join(s.extraArguments)
        sheet = SheetWindow(parent: parent, title: "Run xtb", width: 580, height: 720)
        CalcUI.installCSS()
        build()
        queue.refreshAvailability()
        queueObserver = queue.observe { [weak self] in self?.refreshStatus() }
        sheet.onClose = { [weak self] in
            guard let self else { return }
            if let o = self.queueObserver { self.queue.removeObserver(o) }
            Self.open.removeAll { $0 === self }
        }
    }

    private var molecule: Molecule { editor.molecule }
    private var errors: [String] {
        var e = settings.validationErrors(molecule: molecule)
        if ShellWords.split(extraText).unbalanced { e.append("Extra arguments have an unclosed quote.") }
        return e
    }
    private var missing: Bool { !queue.isAvailable(.xtb) && XTBRunner.locate() == nil }

    private func build() {
        let m = molecule
        let head = Gtk.hbox(10, [Gtk.image("system-run-symbolic", pixelSize: 32),
                                 Gtk.vbox(1, [Gtk.markup("<big><b>Run xtb</b></big>"),
                                              Gtk.label("\(m.atoms.count) atoms \u{00B7} charge \(m.charge) \u{00B7} multiplicity \(m.multiplicity)", css: "dim-label")])])
        formHolder = Gtk.vbox(0)
        let scroll = Gtk.scrolled(formHolder, hpolicy: GTK_POLICY_NEVER)
        W(scroll).vexpand()
        commandLabel = Gtk.label("", wrap: true, selectable: true)
        W(commandLabel).css("monospace").margin(8)
        let cmdFrame = Gtk.frame(nil, commandLabel)
        notices = Gtk.vbox(3)
        let previewBox = Gtk.vbox(6, [Gtk.markup("<small><b>Command</b></small>"), cmdFrame, notices])
        Gtk.append(sheet.content, head)
        Gtk.append(sheet.content, Gtk.separator())
        Gtk.append(sheet.content, scroll)
        Gtk.append(sheet.content, previewBox)

        messageLabel = Gtk.label("", wrap: true, css: "dim-label")
        W(messageLabel).hexpand()
        W(sheet.buttons).halign(GTK_ALIGN_FILL)
        let reset = Gtk.button("Reset") { [weak self] in
            guard let self else { return }
            self.settings = XTBSettings(threads: self.settings.threads); self.extraText = ""
            self.rebuildForm(); self.changed()
        }
        W(reset).tooltip("Back to the defaults (GFN2, geometry optimization)")
        Gtk.append(sheet.buttons, reset)
        Gtk.append(sheet.buttons, messageLabel)
        sheet.addButton("Cancel") { [weak self] in self?.sheet.close() }
        runButton = sheet.addButton("Run", suggested: true) { [weak self] in self?.run() }
        sheet.setDefault(runButton)
        rebuildForm()
        refreshStatus()
    }

    private var structureSignature: String {
        "\(settings.task)|\(settings.solvationModel)|\(settings.maxCycles != nil)|\(settings.charge != nil)|\(settings.uhf != nil)|\(settings.electronicTemperature != nil)"
    }

    private func changed() {
        XTBSettingsStore.save(settings)
        if structureSignature != formSignature, !rebuildPending {
            rebuildPending = true
            MainLoop.idle { [weak self] in self?.rebuildPending = false; self?.rebuildForm() }
        }
        refreshStatus()
    }

    private func rebuildForm() {
        formSignature = structureSignature
        Gtk.clear(formHolder)
        let f = FormGrid()
        let m = molecule

        f.section("Method")
        f.add("GFN level", CalcUI.picker(MolCompute.XTBMethod.allCases, title: \.title, selected: settings.method) { [weak self] v in
            self?.settings.method = v; self?.changed()
        })
        f.add("Task", CalcUI.picker(XTBTask.allCases, title: \.sheetTitle, selected: settings.task) { [weak self] v in
            self?.settings.task = v; self?.changed()
        })
        if settings.task != .singlePoint {
            f.add("Convergence", CalcUI.picker(XTBOptLevel.allCases, title: \.title, selected: settings.optLevel) { [weak self] v in
                self?.settings.optLevel = v; self?.changed()
            })
            f.add(nil, optionalIntRow("Limit cycles", value: settings.maxCycles, defaultValue: 200, range: 1...10_000) { [weak self] v in
                self?.settings.maxCycles = v; self?.changed()
            })
        }

        f.section("Solvent")
        f.add("Model", CalcUI.picker(XTBSolvationModel.allCases, title: \.title, selected: settings.solvationModel) { [weak self] model in
            guard let self else { return }
            self.settings.solvationModel = model
            let names = XTBSolvents.names(for: model)
            if model == .none { self.settings.solvent = nil }
            else if self.settings.solvent == nil || !names.contains(self.settings.solvent!) { self.settings.solvent = names.contains("water") ? "water" : names.first }
            self.changed()
        })
        if settings.solvationModel != .none {
            let names = XTBSolvents.names(for: settings.solvationModel)
            f.add("Solvent", CalcUI.picker(names, title: { $0 }, selected: settings.solvent ?? "water") { [weak self] s in
                self?.settings.solvent = s; self?.changed()
            })
        }

        f.section("Electronic State")
        f.add(nil, optionalIntRow("Charge from molecule (\(m.charge))", inverted: true, value: settings.charge, defaultValue: m.charge, range: -10...10) { [weak self] v in
            self?.settings.charge = v; self?.changed()
        })
        f.add(nil, optionalIntRow("Unpaired e\u{207B} from molecule (\(max(0, m.multiplicity - 1)))", inverted: true, value: settings.uhf,
                                  defaultValue: max(0, m.multiplicity - 1), range: 0...20) { [weak self] v in
            self?.settings.uhf = v; self?.changed()
        })

        f.section("Output")
        f.add("Save runs in", XTBOutputUI.folderRow(documentURL: editor.fileURL, window: { [weak self] in self?.sheet.window }))
        f.add(nil, XTBOutputUI.deleteLogsCheck())

        f.section("Advanced")
        let tempOn = settings.electronicTemperature != nil
        let tempEntry = Gtk.entry(settings.electronicTemperature.map { String(format: "%g", $0) } ?? "300", placeholder: "Kelvin")
        gtk_editable_set_width_chars(cast(tempEntry), 8)
        W(tempEntry).visible(tempOn)
        Gtk.onChanged(tempEntry) { [weak self] t in
            guard let self, self.settings.electronicTemperature != nil, let d = Double(t.replacingOccurrences(of: ",", with: ".")) else { return }
            self.settings.electronicTemperature = d; self.changed()
        }
        let tempCheck = Gtk.check("Electronic temperature (K)", active: tempOn) { [weak self] on in
            self?.settings.electronicTemperature = on ? 300 : nil; self?.changed()
        }
        f.add(nil, Gtk.hbox(8, [tempCheck, tempEntry]))
        f.add("Threads", CalcUI.intSpin(settings.threads, 1, 64) { [weak self] v in self?.settings.threads = v; self?.changed() })
        let extra = Gtk.entry(extraText, placeholder: "e.g. --acc 0.5 --input extra.inp")
        W(extra).css("monospace")
        Gtk.onChanged(extra) { [weak self] t in
            guard let self else { return }
            self.extraText = t
            self.settings.extraArguments = ShellWords.split(t).words
            self.changed()
        }
        f.add("Extra arguments", extra)
        Gtk.append(formHolder, f.widget)
        W(f.widget).margin(4)
    }

    /// A check that enables an integer value (OptionalIntRow). `inverted`: checked = "use the molecule's value" (nil).
    private func optionalIntRow(_ title: String, inverted: Bool = false, value: Int?, defaultValue: Int, range: ClosedRange<Int>,
                                _ changed: @escaping (Int?) -> Void) -> Ptr {
        let spin = CalcUI.intSpin(value ?? defaultValue, range.lowerBound, range.upperBound,
                                  step: (value ?? defaultValue) >= 100 ? 10 : 1) { v in changed(v) }
        W(spin).visible(value != nil)
        let check = Gtk.check(title, active: inverted ? value == nil : value != nil) { on in
            let enabled = inverted ? !on : on
            W(spin).visible(enabled)
            changed(enabled ? Int(gtk_spin_button_get_value(cast(spin)).rounded()) : nil)
        }
        W(check).hexpand()
        return Gtk.hbox(8, [check, spin])
    }

    private func refreshStatus() {
        Gtk.setLabel(commandLabel, settings.commandLine(molecule: molecule))
        Gtk.clear(notices)
        for e in errors { Gtk.append(notices, CalcUI.notice(e, color: "#e01b24")) }
        if missing { Gtk.append(notices, CalcUI.notice(ProgramLocator.notFoundMessage(.xtb), color: "#e66100", symbol: "\u{2753}")) }
        W(runButton).sensitive(errors.isEmpty && !missing)
    }

    private func run() {
        settings.extraArguments = ShellWords.split(extraText).words
        XTBSettingsStore.save(settings)
        GeometryPreflightPrompt.confirm(molecule, program: "xtb", window: sheet.window) { [weak self] go in
            guard let self, go else { return }
            if XTBJobRunner.run(editor: self.editor, settings: self.settings) != nil { self.sheet.close() }
            else { Gtk.setLabel(self.messageLabel, self.editor.statusMessage) }
        }
    }
}

// MARK: - Output (shared by the sheet and Preferences ▸ xtb)

@MainActor
enum XTBOutputUI {
    /// Folder path, Choose… and Use Default, with a caption.
    static func folderRow(documentURL: URL?, window: @escaping () -> Ptr?) -> Ptr {
        let d = UserDefaults.standard
        let path = Gtk.label("", selectable: true)
        Gtk.ellipsize(path, PANGO_ELLIPSIZE_START)
        W(path).hexpand()
        let caption = Gtk.label("", wrap: true, css: "vv-caption")
        var useDefault: Ptr!
        func refresh() {
            let custom = XTBOutputOptions.customFolder != nil
            let p = XTBOutputOptions.folder(documentURL: documentURL).path
            Gtk.setLabel(path, p)
            W(path).tooltip(p)
            W(path).css("dim-label", !custom)
            W(useDefault).visible(custom)
            Gtk.setLabel(caption, XTBOutputOptions.folderCaption(custom: custom))
        }
        let choose = Gtk.button("Choose\u{2026}") {
            Dialogs.folder(window: window(), title: "Choose where xtb runs are saved") { u in
                if let u { d.set(u.path, forKey: XTBOutputOptions.folderKey); refresh() }
            }
        }
        useDefault = Gtk.button("Use Default") { d.set("", forKey: XTBOutputOptions.folderKey); refresh() }
        refresh()
        return Gtk.vbox(4, [Gtk.hbox(6, [path, choose, useDefault]), caption])
    }

    static func deleteLogsCheck() -> Ptr {
        let c = Gtk.check("Delete .log files after a successful run", active: XTBOutputOptions.deleteLogs) { on in
            UserDefaults.standard.set(on, forKey: XTBOutputOptions.deleteLogsKey)
        }
        W(c).tooltip("Removes xtbopt.log and other .log files once the run finishes normally. xtb.out and the optimized geometry are kept; failed runs keep everything.")
        return c
    }
}
