import Foundation
import MolCore
import MolIO
import MolBuild
import MolAnalysis
import MolCompute
import CGtk
import simd

// "Compute Wavefunction": orbitals for a structure that has none (xyz, pdb, mol, a sketch), by running an external
// program on the current geometry and reading its orbital file back (like Avogadro / IQmol).
// - xtb: GFN2-xTB single point with --molden (seconds), loaded into this window.
// - ORCA: a single point through the job queue (default B3LYP/def2-SVP); orca_2mkl converts the .gbw to Molden and
//   the result is loaded into this window when the job finishes.

@MainActor
enum ProgramMissingPrompt {
    /// "<program> is not installed" with a button to Preferences ▸ Programs; also recorded as a notification.
    static func show(_ program: QCProgram, window: Ptr?, purpose: String, hint: String? = nil, copyCommand: String? = nil) {
        let detail = (hint.map { $0 + "\n\n" } ?? "")
            + "VibeView looks in PATH and the usual install folders. If \(program.title) is installed elsewhere, set its location in Preferences ▸ Programs."
        AppNotifications.shared.record("\(purpose): \(program.title) not found \u{2014} set its path in Preferences \u{25B8} Programs", kind: .error,
                                       action: ("Preferences\u{2026}", { PreferencesWindow.present(parent: window, page: PreferencesWindow.programsPage) }))
        var buttons = ["Cancel", "Open Preferences \u{25B8} Programs"]
        if copyCommand != nil { buttons.append("Copy Install Command") }
        Dialogs.alert(window: window, "\(program.title) is not installed", detail: detail, buttons: buttons, cancel: 0, defaultButton: 1) { i in
            if i == 1 { PreferencesWindow.present(parent: window, page: PreferencesWindow.programsPage) }
            if i == 2, let c = copyCommand, let w = window { Clipboard.setText(w, c) }
        }
    }
}

extension EditorModel {
    var hasWavefunctionTarget: Bool { !molecule.atoms.isEmpty }

    // MARK: xtb

    /// GFN2-xTB single point with --molden on the current geometry; the orbitals become this window's wavefunction.
    func computeWavefunctionXTB() {
        guard !molecule.atoms.isEmpty else { statusMessage = "Compute Wavefunction: the structure has no atoms"; return }
        guard busyMessage == nil else { return }
        let queue = JobQueue.shared
        queue.refreshAvailability()
        guard queue.resolveExecutable(.xtb) ?? XTBRunner.locate() != nil else {
            ProgramMissingPrompt.show(.xtb, window: actionsWindow, purpose: "Compute Wavefunction (xtb)",
                                      hint: "VibeView computes a quick wavefunction with the free xtb program (GFN2-xTB). Install it with \u{201C}sudo apt install xtb\u{201D} (Ubuntu) or \u{201C}\(XTBAvailability.condaCommand)\u{201D}.", copyCommand: XTBAvailability.condaCommand)
            return
        }
        let threads = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
        let settings = WavefunctionCompute.xtbSettings(molecule: molecule, threads: threads)
        if let p = settings.validationErrors(molecule: molecule).first {
            Dialogs.alert(window: actionsWindow, "Cannot compute the wavefunction", detail: p + "\n\nSet the charge and multiplicity in the Inspector.")
            return
        }
        GeometryPreflightPrompt.confirm(molecule, program: "xtb", window: actionsWindow) { [weak self] go in
            guard go, let self else { return }
            let start = self.molecule
            self.busyMessage = "Computing the GFN2-xTB wavefunction\u{2026}"
            XTBJobRunner.run(editor: self, settings: settings, showLog: false) { [weak self] outcome in
                guard let self else { return }
                switch outcome {
                case .success(let o): self.adoptXTBWavefunction(directory: o.directory, energy: o.energy, start: start)
                case .failure(let error):
                    self.busyMessage = nil
                    let m = "Compute Wavefunction (xtb) failed: \(error.localizedDescription)"
                    AppNotifications.shared.record(m, kind: .error)
                    self.statusMessage = m
                }
            }
        }
    }

    private func adoptXTBWavefunction(directory: URL, energy: Double, start: Molecule) {
        let molden = directory.appendingPathComponent(WavefunctionCompute.xtbMoldenFileName)
        let out = directory.appendingPathComponent("xtb.out")
        Task.detached(priority: .userInitiated) {
            let log = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
            let gap = XTBRunner.parseGap(log)
            let loaded = Result { try XTBMoldenWavefunction.load(url: molden, gapEV: gap) }
            let parsed = try? MolecularFileLoader.load(url: out).result
            await MainActor.run {
                self.busyMessage = nil
                switch loaded {
                case .failure(let e):
                    let why = FileManager.default.fileExists(atPath: molden.path) ? e.localizedDescription : "xtb wrote no \(molden.lastPathComponent)"
                    let m = "Compute Wavefunction (xtb): \(why)"
                    AppNotifications.shared.record(m, kind: .error, action: ("Show Folder", { Desktop.showInFileManager(directory) }))
                    self.statusMessage = m
                case .success(let x):
                    guard self.molecule.atoms.count == start.atoms.count,
                          zip(self.molecule.atoms, start.atoms).allSatisfy({ simd_distance($0.position, $1.position) < 1e-4 && $0.atomicNumber == $1.atomicNumber }) else {
                        self.statusMessage = "xtb wavefunction discarded: the structure changed while xtb was running"
                        return
                    }
                    self.applyXTBWavefunction(x, energy: energy, gapEV: gap, parsed: parsed, directory: directory)
                }
            }
        }
    }

    private func applyXTBWavefunction(_ x: XTBMoldenWavefunction.Loaded, energy: Double, gapEV: Double?, parsed: CalculationResult?, directory: URL) {
        let label = WavefunctionCompute.xtbDescription
        var notes = [WavefunctionCompute.xtbCaveat]
        if let n = x.integratedElectrons {
            notes.append(String(format: "Integrated valence density %.3f e (file occupations %.2f e; core electrons are not part of GFN2-xTB).", n, x.fileElectrons))
        }
        notes += x.warnings
        var r: CalculationResult
        if var existing = result {
            // Keep the open calculation's data; only the orbitals (levels + shapes) come from xtb.
            existing.orbitals = x.orbitals
            var ex = existing.extras ?? CalculationExtras()
            ex.messages.append("Orbitals: \(label), computed by VibeView on this geometry; the other results are from the original file.")
            ex.messages += notes
            existing.extras = ex
            r = existing
        } else {
            r = parsed ?? CalculationResult()
            r.steps = [molecule]
            r.energies = [energy]
            r.orbitals = x.orbitals
            r.normalTermination = true
            r.routeSection = "xtb --gfn 2 --molden   (\(label))"
            var ex = r.extras ?? CalculationExtras()
            ex.program = "xtb"
            ex.finalEnergy = energy
            if let g = gapEV { ex.homoLumoGapEV = g }
            var info = ex.info ?? CalculationInfo()
            info.method = WavefunctionCompute.xtbMethodLabel
            info.methodFamily = "Semiempirical"
            info.basisSet = WavefunctionCompute.xtbBasisLabel
            info.charge = molecule.charge
            info.multiplicity = molecule.multiplicity
            if info.jobTypes.isEmpty { info.jobTypes = ["Single point"] }
            ex.info = info
            ex.messages += notes
            r.extras = ex
        }
        OrbitalSurfaceCache.shared.forget(ObjectIdentifier(self))
        wavefunction = x.wavefunction
        result = r
        showResults = true
        resultsTab = .orbitals
        let gapText = gapEV.map { String(format: ", gap %.2f eV", $0) } ?? ""
        let m = String(format: "Wavefunction computed: %@ \u{2014} E = %.6f Eh%@", label, energy, gapText)
        AppNotifications.shared.record(m, kind: x.warnings.isEmpty ? .ok : .warn,
                                       action: ("Show Files", { Desktop.showInFileManager(directory) }))
        statusMessage = m
    }

    // MARK: ORCA

    func computeWavefunctionORCA() {
        guard !molecule.atoms.isEmpty else { statusMessage = "Compute Wavefunction: the structure has no atoms"; return }
        let queue = JobQueue.shared
        queue.refreshAvailability()
        guard queue.resolveExecutable(.orca) != nil else {
            ProgramMissingPrompt.show(.orca, window: actionsWindow, purpose: "Compute Wavefunction (ORCA)",
                                      hint: "ORCA is free for academic use (orcaforum.kofo.mpg.de); unpack it and point VibeView to the orca binary.")
            return
        }
        guard let w = actionsWindow else { return }
        OrcaWavefunctionSheet.present(editor: self, parent: w)
    }

    /// Queues the ORCA single point; when it finishes the output and its Molden orbitals are loaded into this window.
    @discardableResult
    func submitOrcaWavefunction(_ preset: OrcaWavefunctionPreset) throws -> UUID {
        let start = molecule
        let base = fileURL?.deletingPathExtension().lastPathComponent ?? (molecule.title.isEmpty ? "molecule" : molecule.title)
        let setup = preset.setup(molecule: start)
        let label = "\(setup.method)/\(setup.basis)"
        let id = try JobQueue.shared.submit(setup: setup, molecule: start, name: base + "-wfn", documentURL: fileURL, autoOpen: false) { [weak self] r in
            self?.adoptOrcaWavefunction(r, label: label, start: start)
        }
        statusMessage = "ORCA \(label) single point queued (Calculate \u{25B8} Show Job Queue)"
        return id
    }

    private func adoptOrcaWavefunction(_ r: JobRunResult, label: String, start: Molecule) {
        guard case .finished = r.status else {
            if case .failed(let m) = r.status {
                AppNotifications.shared.record("Compute Wavefunction (ORCA \(label)) failed: \(m)", kind: .error)
            }
            return
        }
        let out = r.outputURL
        let molden = r.directory.appendingPathComponent(out.deletingPathExtension().lastPathComponent + ".molden.input")
        Task.detached(priority: .userInitiated) {
            let file = try? IOBridge.read(url: out)
            let wf = file?.wavefunction ?? (try? MoldenFile.read(url: molden))?.wavefunction
            await MainActor.run {
                guard let wf else {
                    let m = "ORCA \(label) finished, but no orbitals were found (orca_2mkl missing or failed?) \u{2014} open the output to see the results"
                    AppNotifications.shared.record(m, kind: .warn, action: ("Open Result", { DocumentOpener.open(out) }))
                    self.statusMessage = m
                    return
                }
                let same = self.molecule.atoms.count == start.atoms.count
                    && zip(self.molecule.atoms, start.atoms).allSatisfy { simd_distance($0.position, $1.position) < 1e-4 && $0.atomicNumber == $1.atomicNumber }
                guard same else {
                    // The structure was edited meanwhile: show the result in its own window instead.
                    DocumentOpener.open(out)
                    return
                }
                if var res = file?.result {
                    if res.steps.isEmpty { res.steps = [self.molecule] }
                    self.result = res
                }
                OrbitalSurfaceCache.shared.forget(ObjectIdentifier(self))
                self.wavefunction = wf
                self.showResults = true
                self.resultsTab = .orbitals
                let m = "Wavefunction computed: ORCA \(label) (orbitals from \(molden.lastPathComponent))"
                AppNotifications.shared.record(m, kind: .ok, action: ("Open Output", { DocumentOpener.open(out) }))
                self.statusMessage = m
            }
        }
    }
}

// MARK: - ORCA preset dialog

@MainActor
final class OrcaWavefunctionSheet {
    private static var open: [OrcaWavefunctionSheet] = []
    static let presetKey = "vibeview.wavefunction.orcaPreset"
    /// Test hook: submit as soon as the sheet is shown.
    static var autoSubmit = false

    static func present(editor: EditorModel, parent: Ptr) {
        let s = OrcaWavefunctionSheet(editor: editor, parent: parent)
        open.append(s)
        s.sheet.present()
        if autoSubmit { autoSubmit = false; MainLoop.after(0.8) { s.submit() } }
    }

    let editor: EditorModel
    let sheet: SheetWindow
    private var preset: OrcaWavefunctionPreset
    private var message: Ptr!
    private var preview: Ptr!

    private init(editor: EditorModel, parent: Ptr) {
        self.editor = editor
        var p = OrcaWavefunctionPreset(molecule: editor.molecule, cores: min(4, max(1, ProcessInfo.processInfo.activeProcessorCount)))
        if let d = UserDefaults.standard.data(forKey: Self.presetKey), let saved = try? JSONDecoder().decode(OrcaWavefunctionPreset.self, from: d) {
            p.method = saved.method; p.basis = saved.basis; p.cores = saved.cores
        }
        preset = p
        sheet = SheetWindow(parent: parent, title: "Compute Wavefunction (ORCA)", width: 480, height: 380)
        build()
        sheet.onClose = { [weak self] in Self.open.removeAll { $0 === self } }
    }

    private func build() {
        let intro = Gtk.label("Runs an ORCA single point on the current geometry and loads its orbitals (orca_2mkl \u{2192} Molden) into this window when the job finishes.", wrap: true)
        W(intro).css("dim-label")
        Gtk.append(sheet.content, intro)
        let g = Gtk.grid(rowSpacing: 8, columnSpacing: 12)
        func row(_ r: Int32, _ title: String, _ w: Ptr) { Gtk.attach(g, Gtk.label(title), 0, r); W(w).hexpand(); Gtk.attach(g, w, 1, r) }
        let methods = OrcaWavefunctionPreset.methods, bases = OrcaWavefunctionPreset.bases
        row(0, "Method", Gtk.dropdown(methods, selected: methods.firstIndex(of: preset.method) ?? 0) { [weak self] i in
            self?.preset.method = methods[i]; self?.refresh() })
        row(1, "Basis set", Gtk.dropdown(bases, selected: bases.firstIndex(of: preset.basis) ?? 0) { [weak self] i in
            self?.preset.basis = bases[i]; self?.refresh() })
        row(2, "Charge", Gtk.spin(Double(preset.charge), -20, 20) { [weak self] v in self?.preset.charge = Int(v); self?.refresh() })
        row(3, "Multiplicity", Gtk.spin(Double(preset.multiplicity), 1, 11) { [weak self] v in self?.preset.multiplicity = Int(v); self?.refresh() })
        row(4, "Cores", Gtk.spin(Double(preset.cores), 1, 64) { [weak self] v in self?.preset.cores = Int(v); self?.refresh() })
        Gtk.append(sheet.content, g)
        preview = Gtk.label("", selectable: true, css: "monospace")
        W(preview).css("dim-label")
        Gtk.append(sheet.content, preview)
        message = Gtk.label("", wrap: true)
        W(message).css("error")
        Gtk.append(sheet.content, message)
        sheet.addButton("Cancel") { [weak self] in self?.sheet.close() }
        let go = sheet.addButton("Compute", suggested: true) { [weak self] in self?.submit() }
        sheet.setDefault(go)
        refresh()
    }

    private func refresh() {
        let text = preset.inputText(molecule: editor.molecule)
        let head = text.split(separator: "\n").filter { $0.hasPrefix("!") || $0.hasPrefix("%") || $0.hasPrefix("* xyz") }
        Gtk.setLabel(preview, head.joined(separator: "\n"))
        Gtk.setLabel(message, preset.validationErrors(molecule: editor.molecule).first ?? "")
    }

    private func submit() {
        if let p = preset.validationErrors(molecule: editor.molecule).first { Gtk.setLabel(message, p); return }
        if let d = try? JSONEncoder().encode(preset) { UserDefaults.standard.set(d, forKey: Self.presetKey) }
        do {
            try editor.submitOrcaWavefunction(preset)
            sheet.close()
        } catch {
            if case JobSubmitError.programMissing = error {
                sheet.close()
                ProgramMissingPrompt.show(.orca, window: editor.actionsWindow, purpose: "Compute Wavefunction (ORCA)")
            } else {
                Gtk.setLabel(message, error.localizedDescription)
            }
        }
    }
}
