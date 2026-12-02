import Foundation
import CGtk
import CGtkShim
import MolCore
import MolBuild
import MolIO

// Linux port of VibeViewApp/Calc/CalcSetupSheet.swift: one sheet for Gaussian, ORCA, Q-Chem and xtb with a live,
// editable input preview; save, copy or run. Same UserDefaults keys as macOS.

@MainActor
final class CalcSetupSheet {
    /// `source`: the geometry typed, pasted or imported when there was no molecule; a whole input file fills in the
    /// setup from it (Windows 0.5.1 applyHints) and can be used verbatim.
    /// `program`: preselected program (otherwise the last one used).
    static func present(editor: EditorModel, parent: Ptr, from source: CalcGeometryText? = nil, program: QCProgram? = nil) {
        let s = CalcSetupSheet(editor: editor, parent: parent, source: source?.program != nil ? source : nil, program: program)
        s.sheet.present()
        open.append(s)
    }
    /// Sheets kept alive while their window is open.
    private static var open: [CalcSetupSheet] = []

    /// Self-test hook: the next sheet opens with its preview edited by this function (used once).
    static var nextInitialEdit: ((String) -> String)?

    let editor: EditorModel
    let sheet: SheetWindow
    private var setup: CalcSetup
    private var iterations = CalcIterations()
    private var draft: CalcInputDraft
    private let queue = JobQueue.shared

    // Widgets
    private var programSwitch: [QCProgram: Ptr] = [:]
    private var formHolder: Ptr!
    private var previewTitle: Ptr!
    private var editedBadge: Ptr!
    private var revertButton: Ptr!
    private var editableHint: Ptr!
    private var previewView: Ptr!
    private var previewFrame: Ptr!
    private var previewHandler: UInt = 0
    private var notices: Ptr!
    private var messageLabel: Ptr!
    private var runButton: Ptr!
    private var formSignature = ""
    private var rebuildPending = false
    private var queueObserver: Int?
    /// The input file the setup was filled in from (dismissable).
    private var source: CalcGeometryText?
    private var sourceBar: Ptr!

    private init(editor: EditorModel, parent: Ptr, source: CalcGeometryText? = nil, program preset: QCProgram? = nil) {
        self.editor = editor
        let initialEdit = Self.nextInitialEdit
        Self.nextInitialEdit = nil
        let d = UserDefaults.standard
        let program = source?.program.flatMap(QCProgram.init(rawValue:)) ?? preset
            ?? d.string(forKey: AppSettings.lastProgramKey).flatMap(QCProgram.init(rawValue:)) ?? .gaussian
        var s = CalcSetup(molecule: editor.molecule, program: program)
        Self.applyStored(&s, defaults: d)
        s.checkpoint = Self.baseName(editor) + ".chk"
        s.title = editor.molecule.title
        if let g = source { Self.applyHints(&s, g) }
        self.source = source
        setup = s
        var dr = CalcInputDraft(generated: Self.previewText(s, molecule: editor.molecule, iterations: CalcIterations()))
        if let f = initialEdit { dr.setText(f(dr.generated)) }
        draft = dr
        sheet = SheetWindow(parent: parent, title: "Calculation Setup", width: 1040, height: 720)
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

    // MARK: Stored defaults

    private static func baseName(_ editor: EditorModel) -> String {
        editor.fileURL?.deletingPathExtension().lastPathComponent ?? "molecule"
    }
    private static func methodKey(_ p: QCProgram) -> String { "vibeview.calc.method.\(p.rawValue)" }
    private static func basisKey(_ p: QCProgram) -> String { "vibeview.calc.basis.\(p.rawValue)" }

    private static func applyStored(_ s: inout CalcSetup, defaults d: UserDefaults) {
        let p = s.program
        if let m = d.string(forKey: methodKey(p)), !m.isEmpty { s.method = m }
        else if p == .gaussian, let m = d.string(forKey: AppSettings.defaultMethodKey), !m.isEmpty { s.method = m }
        if p != .xtb {
            if let b = d.string(forKey: basisKey(p)), !b.isEmpty { s.basis = b }
            else if p == .gaussian, let b = d.string(forKey: AppSettings.defaultBasisKey), !b.isEmpty { s.basis = b }
        }
        if p == .xtb, let x = XTBMethod.allCases.first(where: { $0.title == s.method }) { s.xtbMethod = x }
        let np = d.integer(forKey: AppSettings.processorsKey)
        if np > 0 { s.nprocs = np }
        if let mem = d.string(forKey: AppSettings.memoryKey), let mb = CalcSetup.parseMemoryMB(mem) { s.memoryMB = mb }
    }

    /// Task, method, basis, dispersion and solvent from an input file's route / keywords (Windows applyHints).
    static func applyHints(_ s: inout CalcSetup, _ g: CalcGeometryText) {
        let p = s.program
        let tasks: [String: JobType] = ["energy": .energy, "optimize": .optimize, "frequencies": .frequency,
                                        "optimizeAndFrequencies": .optFreq, "transitionState": .transitionState,
                                        "irc": .irc, "scan": .scan]
        if let t = g.task.flatMap({ tasks[$0] }), s.supportedJobTypes.contains(t) { s.jobType = t }
        let bare = { (x: String) in x.replacingOccurrences(of: #"^(RO|R|U)(?=[A-Za-z])"#, with: "", options: [.regularExpression, .caseInsensitive]) }
        let me = g.method.flatMap { CalcCatalog.method(matching: $0, program: p) ?? CalcCatalog.method(matching: bare($0), program: p) }
            ?? g.keywords.lazy.compactMap { CalcCatalog.method(matching: $0, program: p) }.first
        let be = g.basis.flatMap { CalcCatalog.basis(matching: $0, program: p) }
            ?? g.keywords.lazy.compactMap { CalcCatalog.basis(matching: $0, program: p) }.first
        if p != .xtb {
            if let kw = me?.keyword(for: p) { s.method = kw } else if let m = g.method, !m.isEmpty { s.method = m }
            if let kw = be?.keyword(for: p) { s.basis = kw } else if let b = g.basis, !b.isEmpty { s.basis = b }
        }
        let route = ([g.route ?? ""] + g.keywords).joined(separator: " ")
        func has(_ pattern: String) -> Bool { route.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if has(#"\b(GD3BJ|D3BJ|D3_BJ)\b"#) { s.dispersion = .d3bj }
        else if has(#"\b(GD3|D3ZERO|D3_ZERO|D3)\b"#) { s.dispersion = .d3zero }
        else if has(#"\bD4\b"#) { s.dispersion = .d4 }
        else if me != nil || g.method != nil { s.dispersion = nil }
        if s.dispersionIsBuiltin { s.dispersion = nil }   // "wB97X-D3" names its own dispersion
        if let model = g.solvationModel, let name = g.solvent {
            let n = name.lowercased()
            let title = CalcSetup.solventTable.first { r in
                [r.title, r.gaussian, r.orca, r.qchem, r.xtb].contains { $0?.lowercased() == n }
            }?.title ?? name
            s.solvation = model == "SMD" && p != .xtb ? .smd(title) : .pcm(title)
        }
    }

    /// The multiplicity nearest to the current one that fits the electron count (nil when it already fits).
    private var multiplicityFix: Int? {
        guard !molecule.atoms.isEmpty, setup.multiplicity >= 1 else { return nil }
        let e = molecule.atoms.reduce(0) { $0 + $1.atomicNumber } - setup.charge
        guard e >= 0, (e + setup.multiplicity - 1) % 2 != 0 else { return nil }
        return setup.multiplicity > 1 ? setup.multiplicity - 1 : 2
    }

    // MARK: Derived

    private var molecule: Molecule { editor.molecule }
    private var problems: [String] { setup.validate(molecule: molecule) }
    private static func inputName(_ p: QCProgram) -> String { "job." + p.inputExtension }
    private var inputName: String { Self.inputName(setup.program) }

    private static func previewText(_ s: CalcSetup, molecule: Molecule, iterations: CalcIterations) -> String {
        let input = iterations.apply(to: s.inputText(molecule: molecule), program: s.program, jobType: s.jobType)
        guard s.program == .xtb else { return input }
        let name = inputName(.xtb)
        return XTBInputPreview.compose(arguments: s.commandArguments(inputFileName: name), inputFileName: name, xyz: input)
    }
    private var preview: String { Self.previewText(setup, molecule: molecule, iterations: iterations) }

    private struct EffectiveInput { var fileText: String; var xtbArguments: [String]? }
    private var effectiveInput: Result<EffectiveInput, Error> {
        let text = draft.isEdited ? draft.text : preview
        guard setup.program == .xtb else { return .success(EffectiveInput(fileText: text, xtbArguments: nil)) }
        do {
            let p = try XTBInputPreview.parse(text, inputFileName: inputName)
            return .success(EffectiveInput(fileText: p.xyz, xtbArguments: p.arguments))
        } catch { return .failure(error) }
    }
    private var editProblem: String? {
        if case .failure(let e) = effectiveInput { return e.localizedDescription }
        if draft.isEdited, draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "The input is empty." }
        return nil
    }
    private var blockingProblems: [String] { draft.isEdited ? (editProblem.map { [$0] } ?? []) : problems + (editProblem.map { [$0] } ?? []) }
    private var programMissing: Bool { !queue.isAvailable(setup.program) }

    // MARK: Build

    private func build() {
        // Program switcher (linked toggle buttons)
        let switcher = Gtk.hbox(0)
        W(switcher).css("linked").halign(GTK_ALIGN_CENTER)
        var first: Ptr?
        for p in QCProgram.allCases {
            let b = raw(gtk_toggle_button_new_with_label(p.title))!
            if let f = first { gtk_toggle_button_set_group(cast(b), cast(f)) } else { first = b }
            gtk_toggle_button_set_active(cast(b), p == setup.program ? 1 : 0)
            W(b).size(110, -1)
            Signal.void(b, "toggled") { [weak self] in
                guard let self, gtk_toggle_button_get_active(cast(b)) != 0, p != self.setup.program else { return }
                self.switchProgram(p)
            }
            programSwitch[p] = b
            Gtk.append(switcher, b)
        }

        // Left: form
        formHolder = Gtk.vbox(0)
        W(formHolder).margin(4)
        let formScroll = Gtk.scrolled(formHolder, hpolicy: GTK_POLICY_NEVER)
        W(formScroll).size(440, -1).vexpand()

        // Right: preview
        previewTitle = Gtk.markup("")
        W(previewTitle).hexpand()
        editedBadge = Gtk.markup("<span foreground='#e66100'><b>\u{270E} Edited</b></span>")
        revertButton = Gtk.button("Revert to Generated") { [weak self] in self?.revert() }
        W(revertButton).tooltip("Discard your edits; the preview follows the form again")
        editableHint = Gtk.label("Editable", css: "dim-label")
        W(editableHint).css("caption").tooltip("Type in the preview to change the input by hand. Save and Run use exactly what is shown.")
        let head = Gtk.hbox(8, [previewTitle, editedBadge, revertButton, editableHint])
        previewView = Gtk.textView(monospace: true, editable: true, wrap: false)
        gtk_text_view_set_bottom_margin(cast(previewView), 6)
        gtk_text_view_set_right_margin(cast(previewView), 6)
        Gtk.setTextViewText(previewView, draft.text)
        previewHandler = Signal.void(raw(Gtk.buffer(previewView))!, "changed") { [weak self] in self?.previewEdited() }
        let pscroll = Gtk.scrolled(previewView)
        W(pscroll).vexpand().hexpand()
        previewFrame = Gtk.frame(nil, pscroll)
        W(previewFrame).vexpand()
        notices = Gtk.vbox(3)
        let right = Gtk.vbox(6, [head, previewFrame, notices])
        W(right).margins(top: 0, bottom: 0, start: 12, end: 0).hexpand().vexpand()
        W(right).size(400, -1)

        let paned = Gtk.paned(false, formScroll, right, position: 460, resizeStart: false, resizeEnd: true)
        W(paned).vexpand()

        Gtk.append(sheet.content, switcher)
        sourceBar = Gtk.hbox(8)
        Gtk.append(sheet.content, sourceBar)
        showSource()
        Gtk.append(sheet.content, Gtk.separator())
        Gtk.append(sheet.content, paned)

        // Footer
        messageLabel = Gtk.label("", wrap: true, css: "dim-label")
        W(messageLabel).hexpand()
        gtk_label_set_lines(cast(messageLabel), 2)
        W(sheet.buttons).halign(GTK_ALIGN_FILL)
        Gtk.append(sheet.buttons, messageLabel)
        sheet.addButton("Cancel") { [weak self] in self?.sheet.close() }
        sheet.addButton("Copy Input") { [weak self] in
            guard let self else { return }
            Clipboard.setText(self.sheet.window, self.draft.isEdited ? self.draft.text : self.preview)
            self.setMessage("Input copied")
        }
        sheet.addButton("Save Input\u{2026}") { [weak self] in self?.save() }
        runButton = sheet.addButton("Run", suggested: true) { [weak self] in self?.run() }
        sheet.setDefault(runButton)

        rebuildForm()
        refreshPreview()
    }

    private func setMessage(_ m: String) { Gtk.setLabel(messageLabel, m) }

    // MARK: Form

    /// What decides the form's shape; value edits that keep it do not rebuild (so typing keeps focus).
    private var structureSignature: String {
        let s = setup
        return [s.program.rawValue, s.jobType.rawValue, "\(s.methodIsBasisFree)", "\(s.dispersionIsBuiltin)",
                s.dispersionChoices.map(\.rawValue).joined(separator: ","), s.solvation.model,
                s.scanCoordinates.map { "\($0.id)\($0.kind.rawValue)" }.joined(), "\(s.catalogMethod?.kind == .composite)",
                "\(editor.measurePicks)"].joined(separator: "|")
    }

    /// Call after every form change.
    private func changed() {
        if structureSignature != formSignature, !rebuildPending {
            rebuildPending = true
            MainLoop.idle { [weak self] in self?.rebuildPending = false; self?.rebuildForm() }
        }
        refreshPreview()
    }

    private func rebuildForm() {
        formSignature = structureSignature
        Gtk.clear(formHolder)
        let f = FormGrid()
        jobSection(f)
        theorySection(f)
        stateSection(f)
        solventSection(f)
        resourcesSection(f)
        extrasSection(f)
        Gtk.append(formHolder, f.widget)
    }

    private func jobSection(_ f: FormGrid) {
        f.section("Job Kind")
        f.add("Task", CalcUI.picker(setup.supportedJobTypes, title: \.title, selected: setup.jobType) { [weak self] t in
            self?.setup.jobType = t; self?.changed()
        })
        switch setup.jobType {
        case .scan:
            f.add(nil, scanEditor())
        case .irc:
            f.add("Direction", CalcUI.picker(IRCDirection.allCases, title: \.title, selected: setup.ircDirection) { [weak self] d in
                self?.setup.ircDirection = d; self?.changed()
            })
            f.add("Max points", CalcUI.intSpin(setup.ircMaxPoints, 1, 500) { [weak self] v in self?.setup.ircMaxPoints = v; self?.changed() })
            f.add(nil, Gtk.check("Compute force constants first", active: setup.ircCalcFC) { [weak self] on in self?.setup.ircCalcFC = on; self?.changed() })
        case .transitionState:
            f.add(nil, Gtk.check("Compute force constants first", active: setup.tsCalcFC) { [weak self] on in self?.setup.tsCalcFC = on; self?.changed() })
            if setup.program == .gaussian {
                f.add(nil, Gtk.check("Skip Hessian eigenvalue test", active: setup.tsNoEigenTest) { [weak self] on in self?.setup.tsNoEigenTest = on; self?.changed() })
            }
        case .excitedStates:
            f.add("States", CalcUI.intSpin(setup.tdStates, 1, 200) { [weak self] v in self?.setup.tdStates = v; self?.changed() })
            let spins = TDSpinKind.allCases.filter { setup.program != .orca || $0 == .unspecified || $0 == .triplets }
            f.add("Spin", CalcUI.picker(spins, title: \.title, selected: setup.tdSpin) { [weak self] k in self?.setup.tdSpin = k; self?.changed() })
        default: break
        }
    }

    private func theorySection(_ f: FormGrid) {
        f.section("Level of Theory")
        let p = setup.program
        if p == .xtb {
            f.add("Method", CalcUI.picker(XTBMethod.allCases, title: \.title, selected: setup.xtbMethod) { [weak self] x in
                guard let self else { return }
                self.setup.xtbMethod = x; self.setup.method = x.title
                UserDefaults.standard.set(x.title, forKey: Self.methodKey(.xtb))
                self.changed()
            })
            return
        }
        let methods = GroupedPicker(title: "Method", groups: GroupedPicker.grouped(CalcCatalog.methods(for: p), group: \.group) { e in
            e.keyword(for: p).map { .init(value: $0, label: e.label) }
        }, value: setup.method) { [weak self] v in
            guard let self else { return }
            self.setup.method = v
            UserDefaults.standard.set(v, forKey: Self.methodKey(self.setup.program))
            self.changed()
        }
        f.add("Method", methods.widget)
        if setup.methodIsBasisFree {
            f.info("Basis set", setup.catalogMethod?.kind == .composite ? "built into the method" : "none (semi-empirical)")
        } else {
            let bases = GroupedPicker(title: "Basis set", groups: GroupedPicker.grouped(CalcCatalog.bases(for: p), group: \.group) { b in
                b.keyword(for: p).map { .init(value: $0, label: b.label) }
            }, value: setup.basis) { [weak self] v in
                guard let self else { return }
                self.setup.basis = v
                UserDefaults.standard.set(v, forKey: Self.basisKey(self.setup.program))
                self.changed()
            }
            f.add("Basis set", bases.widget)
        }
        if setup.dispersionIsBuiltin || setup.methodIsBasisFree {
            f.info("Dispersion", setup.dispersionIsBuiltin ? "built in" : "none")
        } else if setup.dispersionChoices.isEmpty {
            f.info("Dispersion", "no parameters for this method")
        } else {
            let choices: [CalcDispersion?] = [nil] + setup.dispersionChoices.map { Optional($0) }
            f.add("Dispersion", CalcUI.picker(choices, title: { $0?.title ?? "None" }, selected: setup.effectiveDispersion) { [weak self] d in
                self?.setup.dispersion = d; self?.changed()
            })
        }
        if p == .orca && !setup.methodIsBasisFree {
            f.add("RI / auxiliary basis", CalcUI.picker(OrcaAuxiliary.allCases, title: \.title, selected: setup.orcaAuxiliary ?? .automatic) { [weak self] a in
                self?.setup.orcaAuxiliary = a; self?.changed()
            }, tooltip: "Automatic: ORCA's default for Coulomb/exchange; RI-MP2, DLPNO and double hybrids get the matching /C basis")
        }
    }

    private func stateSection(_ f: FormGrid) {
        f.section("Electronic State")
        let charge = CalcUI.intSpin(setup.charge, -10, 10) { [weak self] v in self?.setup.charge = v; self?.changed() }
        let mult = CalcUI.intSpin(setup.multiplicity, 1, 12) { [weak self] v in self?.setup.multiplicity = v; self?.changed() }
        f.add("Charge", charge)
        f.add("Multiplicity", mult)
        let m = molecule
        f.add(nil, CalcUI.link("Use molecule's values (\(m.charge), \(m.multiplicity))") { [weak self] in
            guard let self else { return }
            self.setup.charge = self.molecule.charge; self.setup.multiplicity = self.molecule.multiplicity
            Gtk.setSpin(charge, Double(self.setup.charge)); Gtk.setSpin(mult, Double(self.setup.multiplicity))
            self.changed()
        })
    }

    private var implicitModelName: String {
        switch setup.program { case .orca: "CPCM"; case .xtb: "ALPB"; default: "PCM" }
    }

    private func solventSection(_ f: FormGrid) {
        f.section("Environment")
        var kinds: [(String, String)] = [("None", "Gas phase"), ("PCM", implicitModelName)]
        if setup.program != .xtb { kinds.append(("SMD", "SMD")) }
        let current = kinds.firstIndex { $0.0 == setup.solvation.model } ?? 0
        let d = Gtk.dropdown(kinds.map(\.1), selected: current) { [weak self] i in
            guard let self, kinds.indices.contains(i) else { return }
            let s = self.setup.solvation.solvent ?? "Water"
            switch kinds[i].0 { case "PCM": self.setup.solvation = .pcm(s); case "SMD": self.setup.solvation = .smd(s); default: self.setup.solvation = .none }
            self.changed()
        }
        W(d).halign(GTK_ALIGN_START)
        f.add("Solvent model", d)
        if !setup.solvation.isNone {
            let solvent = GroupedPicker(title: "Solvent", options: CalcSetup.solvents, value: setup.solvation.solvent ?? "Water") { [weak self] s in
                guard let self else { return }
                switch self.setup.solvation { case .pcm: self.setup.solvation = .pcm(s); case .smd: self.setup.solvation = .smd(s); case .none: break }
                self.changed()
            }
            f.add("Solvent", solvent.widget)
        }
    }

    private func memoryLabel(_ mb: Int) -> String { mb % 1024 == 0 ? "\(mb / 1024) GB" : "\(mb) MB" }

    private func resourcesSection(_ f: FormGrid) {
        f.section("Resources")
        f.add("Cores", CalcUI.intSpin(setup.nprocs, 1, 256) { [weak self] v in self?.setup.nprocs = v; self?.changed() })
        let memLabel = Gtk.label(memoryLabel(setup.memoryMB), css: "dim-label")
        let mem = CalcUI.intSpin(setup.memoryMB, 512, 1_048_576, step: 512) { [weak self] v in
            guard let self else { return }
            self.setup.memoryMB = v
            Gtk.setLabel(memLabel, self.memoryLabel(v))
            self.changed()
        }
        gtk_editable_set_width_chars(cast(mem), 8)
        f.add("Memory (MB)", Gtk.hbox(8, [mem, memLabel]))
        if setup.program == .gaussian {
            let e = Gtk.entry(setup.checkpoint ?? "", placeholder: "none")
            Gtk.onChanged(e) { [weak self] t in
                let v = t.trimmingCharacters(in: .whitespaces)
                self?.setup.checkpoint = v.isEmpty ? nil : v
                self?.changed()
            }
            f.add("Checkpoint file", e)
        }
    }

    private var extraPrompt: String {
        switch setup.program {
        case .gaussian: "e.g. Int=UltraFine"
        case .orca: "e.g. TightSCF D3BJ"
        case .qchem: "e.g. SCF_CONVERGENCE 8"
        case .xtb: "e.g. --acc 0.1"
        }
    }

    private func extrasSection(_ f: FormGrid) {
        f.section("Extras")
        if setup.program == .gaussian {
            f.add("Output detail", CalcUI.picker(PrintLevel.allCases, title: \.title, selected: setup.printLevel) { [weak self] l in
                self?.setup.printLevel = l; self?.changed()
            })
        }
        if CalcIterations.supports(setup.program) {
            f.add("SCF max iterations", CalcUI.optionalCount(iterations.scfMaxIter) { [weak self] v in self?.iterations.scfMaxIter = v; self?.changed() })
            if setup.jobType != .energy && setup.jobType != .frequency && setup.jobType != .nmr && setup.jobType != .excitedStates {
                f.add("Optimization max steps", CalcUI.optionalCount(iterations.optMaxIter) { [weak self] v in self?.iterations.optMaxIter = v; self?.changed() })
            }
        }
        let extra = Gtk.entry(setup.extraKeywords, placeholder: extraPrompt)
        W(extra).css("monospace")
        Gtk.onChanged(extra) { [weak self] t in self?.setup.extraKeywords = t; self?.changed() }
        f.add(setup.program == .qchem ? "Extra $rem lines" : "Extra keywords", extra)
        let title = Gtk.entry(setup.title, placeholder: molecule.title.isEmpty ? "VibeView calculation" : molecule.title)
        Gtk.onChanged(title) { [weak self] t in self?.setup.title = t; self?.changed() }
        f.add("Title", title)
    }

    // MARK: Scan coordinates (ScanCoordinateEditor)

    private static func atoms(from picks: [Int], kind: ScanKind) -> [Int]? {
        picks.count == kind.atomCount ? picks.map { $0 + 1 } : nil
    }

    private func scanEditor() -> Ptr {
        let box = Gtk.vbox(8)
        let picks = editor.measurePicks
        for c in setup.scanCoordinates {
            let id = c.id
            func update(_ f: (inout ScanCoordinate) -> Void) {
                guard let i = setup.scanCoordinates.firstIndex(where: { $0.id == id }) else { return }
                f(&setup.scanCoordinates[i])
                changed()
            }
            let kind = CalcUI.picker(ScanKind.allCases, title: \.title, selected: c.kind) { [weak self] k in
                guard let self, let i = self.setup.scanCoordinates.firstIndex(where: { $0.id == id }) else { return }
                var sc = self.setup.scanCoordinates[i]
                sc.kind = k
                sc.atoms = Array((sc.atoms + [1, 2, 3, 4]).prefix(k.atomCount))
                sc.stepSize = k == .bond ? 0.1 : 10
                // A new id rebuilds the row with the new atom count.
                self.setup.scanCoordinates[i] = ScanCoordinate(kind: sc.kind, atoms: sc.atoms, steps: sc.steps, stepSize: sc.stepSize)
                self.changed()
            }
            let line1 = Gtk.hbox(6, [kind])
            for i in 0..<c.kind.atomCount {
                let v = i < c.atoms.count ? c.atoms[i] : 1
                let s = Gtk.spin(Double(v), 1, Double(max(1, molecule.atoms.count)), step: 1) { [weak self] x in
                    _ = self
                    update { sc in while sc.atoms.count <= i { sc.atoms.append(1) }; sc.atoms[i] = Int(x.rounded()) }
                }
                W(s).tooltip("Atom \(i + 1) (1-based)")
                Gtk.append(line1, s)
            }
            let spacer = Gtk.label(""); W(spacer).hexpand()
            Gtk.append(line1, spacer)
            let remove = Gtk.button("", icon: "list-remove-symbolic", flat: true) { [weak self] in
                self?.setup.scanCoordinates.removeAll { $0.id == id }; self?.changed()
            }
            W(remove).tooltip("Remove this coordinate")
            Gtk.append(line1, remove)
            let steps = CalcUI.intSpin(c.steps, 1, 500) { v in update { $0.steps = v } }
            let inc = Gtk.entry(String(c.stepSize))
            gtk_editable_set_width_chars(cast(inc), 7)
            Gtk.onChanged(inc) { t in if let d = Double(t.replacingOccurrences(of: ",", with: ".")) { update { $0.stepSize = d } } }
            let line2 = Gtk.hbox(6, [Gtk.label("Steps"), steps, Gtk.label("Increment"), inc, Gtk.label(c.kind == .bond ? "\u{00C5}" : "\u{00B0}", css: "dim-label")])
            let usePicked = CalcUI.link("Use picked atoms") { [weak self] in
                guard let self, let i = self.setup.scanCoordinates.firstIndex(where: { $0.id == id }),
                      let a = Self.atoms(from: self.editor.measurePicks, kind: self.setup.scanCoordinates[i].kind) else { return }
                let sc = self.setup.scanCoordinates[i]
                self.setup.scanCoordinates[i] = ScanCoordinate(kind: sc.kind, atoms: a, steps: sc.steps, stepSize: sc.stepSize)
                self.changed()
            }
            W(usePicked).sensitive(Self.atoms(from: picks, kind: c.kind) != nil)
            if let cur = c.currentValue(in: molecule) {
                Gtk.append(line2, Gtk.label(String(format: c.kind == .bond ? "now %.3f \u{00C5}" : "now %.1f\u{00B0}", cur), css: "dim-label"))
            }
            let card = Gtk.vbox(4, [line1, line2, usePicked])
            W(card).margin(8)
            Gtk.append(box, Gtk.frame(nil, card))
        }
        let add = Gtk.button("Add Coordinate", icon: "list-add-symbolic") { [weak self] in
            guard let self else { return }
            let picks = self.editor.measurePicks
            let kind: ScanKind = [2: .bond, 3: .angle, 4: .dihedral][picks.count] ?? .bond
            let atoms = Self.atoms(from: picks, kind: kind) ?? Array([1, 2, 3, 4].prefix(kind.atomCount))
            self.setup.scanCoordinates.append(ScanCoordinate(kind: kind, atoms: atoms, steps: 10, stepSize: kind == .bond ? 0.1 : 10))
            self.changed()
        }
        W(add).halign(GTK_ALIGN_START).tooltip("Pick 2, 3 or 4 atoms with the Gauge tool first to scan that coordinate")
        Gtk.append(box, add)
        return box
    }

    // MARK: Program switch

    private func applyProgram(_ p: QCProgram) {
        draft.revert()
        var s = setup
        let oldJob = s.jobType
        s.setProgram(p)
        Self.applyStored(&s, defaults: .standard)
        if s.jobType != oldJob, !s.supportedJobTypes.contains(s.jobType) { s.jobType = .optimize }
        if !s.supportedJobTypes.contains(s.jobType) { s.jobType = .optimize }
        setup = s
        UserDefaults.standard.set(p.rawValue, forKey: AppSettings.lastProgramKey)
        changed()
    }

    private func switchProgram(_ p: QCProgram) {
        let apply = { [weak self] in self?.applyProgram(p) }
        if draft.isEdited {
            let old = setup.program
            Dialogs.alert(window: sheet.window, "Discard your edits to the input?",
                          detail: "Switching to \(p.title) generates a new \(p.title) input from the form. Your hand edits to the \(old.title) input are lost.",
                          buttons: ["Cancel", "Switch and Discard Edits"], cancel: 0, defaultButton: 1) { [weak self] i in
                guard let self else { return }
                if i == 1 { apply() } else if let b = self.programSwitch[old] { Gtk.setToggle(b, true) }
            }
        } else {
            apply()
        }
    }

    // MARK: Source input file

    private func showSource() {
        Gtk.clear(sourceBar)
        guard let g = source, let p = g.program.flatMap(QCProgram.init(rawValue:)) else { W(sourceBar).visible(false); return }
        W(sourceBar).visible(true)
        let name = g.sourceName.map { "<b>\(esc($0))</b> (\(esc(g.formatLabel)))" } ?? "<b>Pasted \(esc(g.formatLabel))</b>"
        let route = (g.route?.isEmpty == false) ? " \u{00B7} " + esc(g.route!) : ""
        let l = Gtk.markup(name + route + " \u{00B7} the setup was filled in from it.", wrap: true)
        W(l).hexpand()
        let use = Gtk.button("Edit This File as the Input") { [weak self] in self?.useSourceAsInput() }
        W(use).tooltip("Put this \(p.title) input into the preview as it is, to edit and run or save it")
        let dismiss = Gtk.button("", icon: "window-close-symbolic", flat: true) { [weak self] in self?.source = nil; self?.showSource() }
        W(dismiss).tooltip("Dismiss")
        for w in [l, use, dismiss] { Gtk.append(sourceBar, w) }
    }

    /// Self-test hook: "Edit This File as the Input" on the newest sheet.
    static func testUseSource() { open.last?.useSourceAsInput() }

    /// The pasted or imported input file goes into the preview verbatim, as hand edits.
    private func useSourceAsInput() {
        guard let g = source, let text = g.sourceText, let p = g.program.flatMap(QCProgram.init(rawValue:)) else { return }
        let apply = { [weak self] in
            guard let self else { return }
            if p != self.setup.program {
                self.applyProgram(p)
                if let b = self.programSwitch[p] { Gtk.setToggle(b, true) }
            }
            self.draft.updateGenerated(self.preview)
            self.draft.setText(text)
            let buf = raw(Gtk.buffer(self.previewView))!
            Signal.block(buf, self.previewHandler)
            Gtk.setTextViewText(self.previewView, self.draft.text)
            Signal.unblock(buf, self.previewHandler)
            self.refreshStatus()
            self.setMessage("The input is the \(g.sourceName ?? "pasted") file as it is")
        }
        if draft.isEdited, draft.text != text {
            Dialogs.alert(window: sheet.window, "Replace your edits to the input with this file?",
                          buttons: ["Cancel", "Replace"], cancel: 0, defaultButton: 1) { i in if i == 1 { apply() } }
        } else {
            apply()
        }
    }

    // MARK: Preview

    private func refreshPreview() {
        let gen = preview
        draft.updateGenerated(gen)
        if !draft.isEdited, Gtk.textViewText(previewView) != gen {
            let buf = raw(Gtk.buffer(previewView))!
            Signal.block(buf, previewHandler)
            Gtk.setTextViewText(previewView, gen)
            Signal.unblock(buf, previewHandler)
        }
        refreshStatus()
    }

    private func previewEdited() {
        draft.updateGenerated(preview)
        draft.setText(Gtk.textViewText(previewView))
        refreshStatus()
    }

    private func revert() {
        draft.revert()
        let buf = raw(Gtk.buffer(previewView))!
        Signal.block(buf, previewHandler)
        Gtk.setTextViewText(previewView, preview)
        Signal.unblock(buf, previewHandler)
        refreshStatus()
    }

    /// Live Gaussian input check (MolIO `GaussianInputCheck`): blank-line structure, route, charge/multiplicity,
    /// %mem; fixable problems get a Repair button that edits the input.
    private func addGaussianIssues() {
        let text = draft.isEdited ? draft.text : preview
        let issues = GaussianInputCheck.check(text)
        guard !issues.isEmpty else { return }
        for i in issues {
            Gtk.append(notices, CalcUI.notice((i.line.map { "Line \($0): " } ?? "") + i.message,
                                              color: i.severity == .error ? "#e01b24" : "#e66100",
                                              symbol: i.severity == .error ? "\u{26D4}" : "\u{26A0}"))
        }
        if issues.contains(where: \.fixable) {
            let b = Gtk.button("Repair Input") { [weak self] in
                guard let self else { return }
                let r = GaussianInputCheck.repair(text)
                self.draft.updateGenerated(self.preview)
                self.draft.setText(r.text)
                let buf = raw(Gtk.buffer(self.previewView))!
                Signal.block(buf, self.previewHandler)
                Gtk.setTextViewText(self.previewView, r.text)
                Signal.unblock(buf, self.previewHandler)
                self.editor.statusMessage = r.fixes.joined(separator: "; ")
                self.refreshStatus()
            }
            W(b).halign(GTK_ALIGN_START).tooltip("Fix the problems marked as repairable; the input becomes edited by hand")
            Gtk.append(notices, b)
        }
    }

    private func refreshStatus() {
        Gtk.setMarkup(previewTitle, "<b>" + esc(setup.program == .xtb ? "Command Line + \(inputName)" : "Input: \(inputName)") + "</b>")
        W(editedBadge).visible(draft.isEdited)
        W(revertButton).visible(draft.isEdited)
        W(editableHint).visible(!draft.isEdited)
        if draft.isEdited { W(previewFrame).css("vv-edited-frame") } else { W(previewFrame).uncss("vv-edited-frame") }
        Gtk.clear(notices)
        if draft.isEdited {
            let text = draft.formChangedSinceEdit
                ? "The form changed after you edited the input. Those changes are NOT in this input; Revert to Generated applies them (and discards your edits)."
                : "Edited by hand: form changes no longer update this input. Save and Run use it exactly as shown."
            Gtk.append(notices, CalcUI.notice(text, color: draft.formChangedSinceEdit ? "#e66100" : "#8a8a8a",
                                              symbol: draft.formChangedSinceEdit ? "\u{26A0}" : "\u{24D8}"))
        }
        if let e = editProblem { Gtk.append(notices, CalcUI.notice(e, color: "#e01b24")) }
        if setup.program == .gaussian { addGaussianIssues() }
        for a in setup.catalogAdvisories(molecule: molecule) { Gtk.append(notices, CalcUI.notice(a, color: "#e66100", symbol: "\u{24D8}")) }
        for p in problems { Gtk.append(notices, CalcUI.notice(p, color: draft.isEdited ? "#e66100" : "#e01b24")) }
        if !draft.isEdited, let fit = multiplicityFix {
            let b = Gtk.button("Use multiplicity \(fit)") { [weak self] in
                guard let self else { return }
                self.setup.multiplicity = fit
                self.formSignature = ""   // rebuild the form so the spin button shows it
                self.changed()
            }
            W(b).halign(GTK_ALIGN_START).tooltip("The nearest multiplicity that fits the electron count")
            Gtk.append(notices, b)
        }
        if programMissing {
            Gtk.append(notices, CalcUI.notice(ProgramLocator.notFoundMessage(setup.program) + " (Preferences \u{25B8} Programs)", color: "#e66100", symbol: "\u{2753}"))
        }
        W(runButton).sensitive(!programMissing && blockingProblems.isEmpty)
        W(runButton).tooltip(runHelp)
    }

    private var runHelp: String {
        if programMissing { return "\(setup.program.title) not found \u{2014} set its path in Preferences" }
        if !blockingProblems.isEmpty { return "Fix the problems listed below the preview first" }
        if draft.isEdited { return "Run \(setup.program.title) with the edited input" }
        return "Run \(setup.program.title) on this molecule"
    }

    // MARK: Actions

    private func run() {
        guard !programMissing, blockingProblems.isEmpty else { return }
        GeometryPreflightPrompt.confirm(molecule, program: setup.program.title, window: sheet.window) { [weak self] go in
            guard let self else { return }
            guard go else { self.setMessage("Run cancelled"); return }
            do {
                let eff = try self.effectiveInput.get()
                try self.queue.submit(setup: self.setup, molecule: self.molecule, name: Self.baseName(self.editor), documentURL: self.editor.fileURL,
                                      iterations: self.iterations,
                                      inputOverride: self.draft.isEdited ? eff.fileText : nil,
                                      xtbArguments: self.draft.isEdited ? eff.xtbArguments : nil)
                self.editor.statusMessage = "Queued \(self.setup.program.title) job"
                JobQueueWindow.shared.present()
                self.sheet.close()
            } catch {
                self.setMessage(error.localizedDescription)
            }
        }
    }

    private func save() {
        let eff: EffectiveInput
        do { eff = try effectiveInput.get() } catch { setMessage(error.localizedDescription); return }
        let ext = setup.program.inputExtension
        let inputName = self.inputName
        Dialogs.save(window: sheet.window, title: "Save \(setup.program.title) Input", folder: editor.fileURL?.deletingLastPathComponent(),
                     name: Self.baseName(editor) + "." + ext) { [weak self] url in
            guard let self, let url else { return }
            do {
                try eff.fileText.write(to: url, atomically: true, encoding: .utf8)
                if let a = eff.xtbArguments {
                    let args = a.map { $0 == inputName ? url.lastPathComponent : $0 }
                    self.setMessage("Saved \(url.lastPathComponent). Run it with: " + XTBInputPreview.shellJoin(["xtb"] + args))
                } else {
                    self.setMessage("Saved \(url.lastPathComponent)")
                }
            } catch {
                self.setMessage("Could not save: \(error.localizedDescription)")
            }
        }
    }
}
