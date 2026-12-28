import SwiftUI
import AppKit
import MolCore
import MolBuild
import MolCompute

/// Find a structure by name, CAS number, SMILES or database ID in PubChem, the RCSB PDB, ChEMBL, DrugBank (through
/// PubChem) or NCI CACTUS (MolCompute `StructureLookup`), pick a candidate, then sketch with it, insert it, or open
/// it in a new window. PDB entries open as their own PDB / mmCIF document (cartoon, chains, assemblies).
@MainActor
final class NameLookupModel: ObservableObject {
    @Published var query = ""
    @Published var source: LookupSource = LookupSource(rawValue: UserDefaults.standard.string(forKey: "vibeview.lookup.source") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(source.rawValue, forKey: "vibeview.lookup.source") }
    }
    @Published var candidates: [LookupCandidate] = []
    @Published var selected: LookupCandidate.ID?
    @Published var busy = false
    @Published var message: String?
    @Published var notice: String?
    let lookup = StructureLookup()
    private var searchTask: Task<Void, Never>?

    var selectedCandidate: LookupCandidate? { candidates.first { $0.id == selected } }

    func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searchTask?.cancel()
        busy = true; message = nil; notice = nil
        let src = source
        searchTask = Task { [lookup] in
            let r = await lookup.suggest(q, source: src, limit: 8)
            guard !Task.isCancelled else { return }
            self.candidates = r.candidates
            self.selected = r.candidates.first?.id
            self.busy = false
            self.notice = r.notice
            if r.candidates.isEmpty {
                self.message = r.error?.localizedDescription ?? "Nothing found for “\(q)”. Check the spelling, or try another database."
            } else if let f = r.candidates.first, f.matchKind == .spellingSuggestion {
                self.message = "Showing results for “\(f.matchedQuery)”."
            } else if r.resolvedSource != src, src == .auto {
                self.message = "Searched \(r.resolvedSource.displayName)."
            }
        }
    }

    func structure(for c: LookupCandidate) async throws -> Molecule { try await lookup.structure(id: c.id) }

    static func placeholder(_ s: LookupSource) -> String {
        switch s {
        case .auto: "caffeine, 50-78-2, 1CRN, CHEMBL25, DB00945…"
        case .pubchem: "caffeine, 50-78-2, c1ccccc1, 2244…"
        case .alphafold: "P69905, or a protein name…"
        case .pdb: "1CRN, 4HHB, hemoglobin, lysozyme…"
        case .chembl: "CHEMBL25, imatinib…"
        case .drugbank: "DB00945, ibuprofen…"
        case .cactus: "name, CAS number or SMILES…"
        }
    }

    static func footer(_ s: LookupSource) -> String {
        switch s {
        case .auto: "Auto picks the database from what you type: PDB IDs go to the RCSB, CHEMBL… IDs to ChEMBL, DB… IDs to DrugBank; names search PubChem and the PDB. SciFinder has no public interface, so it isn't searched."
        case .pubchem: "Structures come from PubChem (NIH) 3D conformers."
        case .pdb: "Entries come from the RCSB Protein Data Bank and open as PDB / mmCIF documents."
        case .alphafold: "Predicted models from the AlphaFold Protein Structure Database (Google DeepMind and EMBL-EBI, CC BY 4.0). The cartoon shows the confidence (pLDDT)."
        case .chembl: "Records come from ChEMBL (EMBL-EBI); 3D coordinates from PubChem by InChIKey, or built from the ChEMBL 2D structure."
        case .drugbank: StructureLookup.drugBankNote
        case .cactus: StructureLookup.cactusNote
        }
    }
}

struct NameLookupSheet: View {
    @ObservedObject var editor: EditorModel
    @StateObject private var model = NameLookupModel()
    /// Search to run when the sheet appears (screenshots and scripted demos).
    var initialQuery: String? = nil
    var initialSource: LookupSource? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "text.magnifyingglass").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Find a Structure").font(.headline)
                    Text("Search PubChem, the RCSB PDB, the AlphaFold Database, ChEMBL, DrugBank or NCI CACTUS by name, CAS number, SMILES or ID.").font(.callout).foregroundStyle(.secondary)
                }
            }
            Picker("Database", selection: $model.source) {
                ForEach(LookupSource.allCases, id: \.self) { Text($0 == .drugbank ? "DrugBank" : $0 == .alphafold ? "AlphaFold" : $0.displayName).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: model.source) { if !model.query.isEmpty { model.search() } }
            HStack {
                TextField(NameLookupModel.placeholder(model.source), text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.search() }
                Button("Search") { model.search() }
                    .disabled(model.query.trimmingCharacters(in: .whitespaces).isEmpty || model.busy)
            }
            HStack(alignment: .top, spacing: 12) {
                List(model.candidates, selection: $model.selected) { c in
                    CandidateRow(candidate: c).tag(c.id)
                }
                .frame(width: 300)
                .overlay {
                    if model.busy { ProgressView("Searching \(model.source == .auto ? "" : model.source.displayName + "")…") }
                    else if model.candidates.isEmpty {
                        Text(model.message ?? "Results appear here.").foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                    }
                }
                CandidateDetail(candidate: model.selectedCandidate)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(height: 320)
            if let m = model.message, !model.candidates.isEmpty { Text(m).font(.caption).foregroundStyle(.secondary) }
            if let n = model.notice { Text(n).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout) }
            HStack {
                Text(NameLookupModel.footer(model.source))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if model.selectedCandidate?.isMacromolecule == true {
                    // Proteins and nucleic acids open as their own document (cartoon, chains, assemblies).
                    Button("Insert Into This Window") { use(.insert) }
                        .disabled(working)
                    Button("Open Entry") { use(.openPDB) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(working)
                        .help("Download the PDB / mmCIF file and open it in a new window")
                } else {
                    Menu("Insert") {
                        Button("Into This Window") { use(.insert) }
                        Button("Open in New Window") { use(.newWindow) }
                    }
                    .fixedSize()
                    .disabled(model.selectedCandidate == nil || working)
                    Button("Sketch With It") { use(.fragment) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.selectedCandidate == nil || working)
                    .help("Make it the current fragment: click a hydrogen to attach it, an atom to replace it, or empty space to place it")
                }
            }
        }
        .padding(18)
        .frame(width: 760)
        .onAppear {
            if let src = initialSource { model.source = src }
            if let q = initialQuery { model.query = q; model.search() }
        }
    }

    private enum Use { case fragment, insert, newWindow, openPDB }

    private func use(_ how: Use) {
        guard let c = model.selectedCandidate else { return }
        working = true; error = nil
        Task {
            defer { working = false }
            do {
                if how == .openPDB {
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VibeView-Lookup", isDirectory: true)
                    let f = try await model.lookup.downloadPDB(id: c.id, directory: dir)
                    DocumentOpener.open(f.url)
                    dismiss()
                    return
                }
                var m = try await model.structure(for: c)
                m = IOBridge.prepared(m)
                if m.title.isEmpty { m.title = c.title }
                switch how {
                case .fragment:
                    let id = "lookup:\(c.id)"
                    if let f = FragmentLibrary.makeFragment(id: id, name: c.title, molecule: m) {
                        FragmentLibrary.register(f)
                        editor.payload = .fragment(id)
                        editor.tool = .build
                        editor.statusMessage = "Sketching with \(c.title): click a hydrogen to attach, an atom to replace, or empty space to place."
                    } else if editor.molecule.atoms.isEmpty {
                        editor.replaceMolecule(m, actionName: "Insert \(c.title)")
                    } else {
                        throw CommandFailure("\(c.title) has no hydrogen to attach through; use Insert instead.")
                    }
                case .insert:
                    if editor.molecule.atoms.isEmpty {
                        editor.replaceMolecule(m, actionName: "Insert \(c.title)")
                    } else {
                        let off = (editor.molecule.atoms.map(\.position).map { $0.x }.max() ?? 0) + 4
                        let c0 = m.centroid
                        var moved = m
                        for i in moved.atoms.indices { moved.atoms[i].position += Vec3(off, 0, 0) - c0 }
                        editor.apply("Insert \(c.title)") { $0.buildAppend(moved) }
                    }
                    editor.viewport.renderer.fitToView(animated: true)
                case .newWindow:
                    try openInNewWindow(m, name: c.title)
                case .openPDB:
                    break
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func openInNewWindow(_ m: Molecule, name: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VibeView-Lookup", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "-").prefix(60)
        let url = dir.appendingPathComponent("\(safe).mol")
        try IOBridge.write(m, ext: "mol").write(to: url)
        DocumentOpener.open(url)
    }
}

struct CommandFailure: LocalizedError { let message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }

private struct CandidateRow: View {
    let candidate: LookupCandidate
    var body: some View {
        HStack(spacing: 8) {
            Thumb(data: candidate.thumbnail, side: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(candidate.title).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
    private var subtitle: String {
        let c = candidate
        let parts: [String?] = c.source == .pubchem || c.source == .auto
            ? [c.formula, c.casNumber.map { "CAS \($0)" }]
            : [LookupBadge.name(c.source) + " " + c.identifier, c.formula]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

enum LookupBadge {
    static func name(_ s: LookupSource) -> String {
        switch s { case .pdb: "PDB"; case .alphafold: "AlphaFold"; case .chembl: "ChEMBL"; case .drugbank: "DrugBank"; case .cactus: "CACTUS"; case .pubchem, .auto: "PubChem" }
    }
}

private struct CandidateDetail: View {
    let candidate: LookupCandidate?
    var body: some View {
        if let c = candidate {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Thumb(data: c.thumbnail, side: 160)
                    Text(c.title).font(.title3.weight(.semibold))
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                        if let f = c.formula { row("Formula", f) }
                        if let w = c.molecularWeight { row("Mol. weight", String(format: "%.2f g/mol", w)) }
                        if let cas = c.casNumber { row("CAS", cas) }
                        if c.source != .pubchem && c.source != .auto { row(LookupBadge.name(c.source), c.identifier) }
                        if c.cid > 0 { row("PubChem CID", "\(c.cid)") }
                        ForEach(Array(c.details.enumerated()), id: \.offset) { _, d in GridRow { Text(""); Text(d).foregroundStyle(.secondary).lineLimit(3) } }
                        if let n = c.iupacName, c.source != .pdb { row("IUPAC", n) }
                        if let s = c.canonicalSMILES { row("SMILES", s) }
                    }
                    .font(.callout)
                    if let note = c.sourceNote { Text(note).font(.caption).foregroundStyle(.secondary) }
                    if let url = c.webURL { Link("Open the \(LookupBadge.name(c.source)) page", destination: url).font(.caption) }
                    if !c.synonyms.isEmpty {
                        Text("Also known as").font(.caption.weight(.semibold)).padding(.top, 4)
                        Text(c.synonyms.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .textSelection(.enabled)
            }
        } else {
            Text("Select a result to see its details.").foregroundStyle(.secondary)
        }
    }
    private func row(_ k: String, _ v: String) -> some View {
        GridRow { Text(k).foregroundStyle(.secondary); Text(v).lineLimit(3) }
    }
}

private struct Thumb: View {
    let data: Data?
    let side: CGFloat
    var body: some View {
        Group {
            if let d = data, let img = NSImage(data: d) {
                Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: "hexagon").font(.system(size: side * 0.4)).foregroundStyle(.tertiary)
            }
        }
        .frame(width: side, height: side)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 6))   // PubChem depictions are drawn on white
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
