import SwiftUI
import AppKit
import MolCore
import MolCompute

// Lead C: "Optimise with xtb" and "Open from PubChem…", built on Lead D's MolCompute.

enum XTBAvailability {
    static var executable: URL? { ProgramLocator.locate(.xtb) ?? XTBRunner.locate() }
    static var isInstalled: Bool { executable != nil }
    /// Hover text for anything that needs xtb when it is missing.
    static let notInstalled = "xtb not installed — VibeView finds it once it is (conda or Homebrew), or set its location in Settings ▸ Programs"
    /// `text` when xtb is there, otherwise the not-installed note.
    static func help(_ text: String) -> String { isInstalled ? text : notInstalled }
    static let condaCommand = "conda install -c conda-forge xtb"
    /// Shown wherever xtb is needed but missing. VibeView has no built-in geometry optimizer.
    static let installHint = "VibeView optimises geometries with the free xtb program (GFN2-xTB). Install it with “\(condaCommand)” or “brew install xtb”, then restart VibeView or set its location in Settings ▸ Programs."
}

extension EditorModel {
    /// Calculate ▸ Conformer Search (GOAT)…: Calculation Setup with ORCA's GOAT on SURFF (ORCA 7; the sheet switches to
    /// GFN2-xTB, which ORCA runs through its own otool_xtb, when ORCA is older). The run opens its final ensemble.
    func showConformerSearch() {
        guard !molecule.atoms.isEmpty else { return }
        CalcSetupSheet.nextPreset = { s in
            s.setProgram(.orca)
            s.jobType = .conformerSearch
            s.method = "SURFF"
            s.basis = ""
            s.solvation = .none
        }
        showCalcSetup = true
    }

    /// Fast semi-empirical optimization; degrades to an explanatory alert when xtb is missing.
    func optimizeWithXTB() {
        guard !molecule.atoms.isEmpty, busyMessage == nil else { return }
        guard XTBAvailability.executable != nil else {
            let a = NSAlert()
            a.messageText = "xtb is not installed"
            a.informativeText = XTBAvailability.installHint
            a.addButton(withTitle: "OK")
            a.addButton(withTitle: "Copy Install Command")
            if a.runModal() == .alertSecondButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(XTBAvailability.condaCommand, forType: .string)
            }
            return
        }
        guard GeometryPreflightPrompt.confirm(molecule, program: "xtb") else { return }
        // Same path as the xtb sheet (remembered method/solvent, output folder and log clean-up), as an optimization,
        // listed in the Job Queue without popping up the log.
        var settings = XTBSettingsStore.load()
        settings.task = .optimize
        busyMessage = "Optimising with \(settings.method.title)…"
        let id = XTBJobRunner.run(editor: self, settings: settings, showLog: false) { [weak self] _ in self?.busyMessage = nil }
        if id == nil { busyMessage = nil }   // couldn't start; statusMessage says why
    }
}

/// "Open from PubChem…": name, CID or SMILES → a new document window.
struct PubChemSheet: View {
    @ObservedObject var editor: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var kind: Kind = .auto
    @State private var busy = false
    @State private var error: String?
    @State private var replaceCurrent = false

    enum Kind: String, CaseIterable, Identifiable { case auto = "Automatic", name = "Name", cid = "CID", smiles = "SMILES"; var id: String { rawValue } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "globe").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open from PubChem").font(.headline)
                    Text("Download a 3-D structure by compound name, CID or SMILES.").font(.callout).foregroundStyle(.secondary)
                }
            }
            TextField("e.g. caffeine, 2519, or CC(=O)Oc1ccccc1C(=O)O", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit(fetch)
            Picker("Search by", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            if !editor.molecule.atoms.isEmpty {
                Toggle("Replace the structure in this window", isOn: $replaceCurrent)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout) }
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Contacting PubChem…").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open", action: fetch).keyboardShortcut(.defaultAction)
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || busy)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func resolvedKind(_ q: String) -> Kind {
        if kind != .auto { return kind }
        if Int(q) != nil { return .cid }
        let smilesChars = CharacterSet(charactersIn: "=#()[]@+\\/%")
        if q.rangeOfCharacter(from: smilesChars) != nil && !q.contains(" ") { return .smiles }
        return .name
    }

    private func fetch() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !busy else { return }
        busy = true; error = nil
        let k = resolvedKind(q)
        Task { @MainActor in
            defer { busy = false }
            do {
                let client = PubChemClient()
                let c: PubChemCompound
                switch k {
                case .cid: c = try await client.fetch(cid: Int(q) ?? 0)
                case .smiles: c = try await client.fetch(smiles: q)
                default: c = try await client.fetch(name: q)
                }
                var m = IOBridge.prepared(c.molecule)
                if m.title.isEmpty { m.title = c.title }
                if replaceCurrent || editor.molecule.atoms.isEmpty {
                    editor.replaceMolecule(m, actionName: "Open from PubChem")
                    editor.statusMessage = "Loaded \(c.title)" + (c.cid.map { " (CID \($0))" } ?? "") + (c.is3D ? "" : " — 2-D record, embedded locally")
                    editor.viewport.renderer.fitToView(animated: true)
                } else {
                    try openInNewWindow(m, name: c.title)
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func openInNewWindow(_ m: Molecule, name: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VibeView-PubChem", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "-").prefix(60)
        let url = dir.appendingPathComponent("\(safe).mol")
        try IOBridge.write(m, ext: "mol").write(to: url)
        DocumentOpener.open(url)
    }
}
