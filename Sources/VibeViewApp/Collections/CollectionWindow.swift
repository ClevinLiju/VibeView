import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolIO
import MolBuild

/// One molecule of a collection (SDF record, SMILES line or CSV row).
struct CollectionEntry: Identifiable {
    let id = UUID()
    let index: Int
    var name: String
    var smiles: String
    /// Parsed structure (explicit hydrogens; SDF records keep their coordinates).
    var molecule: Molecule?
    var properties: [(String, String)]
    /// Stereo as written in the SMILES (nil for SDF records: read from their coordinates when 3D).
    var stereo: StereoSpec? = nil
    var formula: String { molecule?.formula ?? "" }
    var weight: Double? { molecule.map(\.molecularWeight) }
    var searchText: String { ([name, smiles] + properties.map(\.1)).joined(separator: " ").lowercased() }
}

/// A collection window's state: entries, filters, selection and cached drawings.
@MainActor
final class CollectionModel: ObservableObject {
    enum Mode: String { case cards, table }
    @Published var url: URL?
    @Published var entries: [CollectionEntry] = []
    @Published var search = ""
    @Published var substructure = "" { didSet { refilter() } }
    @Published var substructureStatus = ""
    @Published var mode: Mode = .cards
    @Published var selection: CollectionEntry.ID?
    @Published private(set) var visible: [CollectionEntry] = []
    @Published var loadError: String?
    @Published var drawings: [UUID: StructureDrawing] = [:]
    private var matchIDs: Set<UUID>? = nil
    private var filterTask: Task<Void, Never>?

    nonisolated static let maxEntries = 20_000

    func load(_ url: URL) {
        self.url = url
        Task.detached(priority: .userInitiated) {
            do {
                let entries = try CollectionReader.read(url)
                await MainActor.run { self.entries = entries; self.loadError = nil; self.refilter() }
            } catch {
                await MainActor.run { self.loadError = error.localizedDescription }
            }
        }
    }

    /// Text filter runs immediately; the substructure filter in the background.
    func refilter() {
        filterTask?.cancel()
        let q = substructure.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { matchIDs = nil; substructureStatus = ""; applyText(); return }
        guard let query = SubstructureQuery(smiles: q) else { substructureStatus = "Not a valid SMILES"; matchIDs = []; applyText(); return }
        substructureStatus = "Searching…"
        let items = entries.map { ($0.id, $0.molecule) }
        filterTask = Task.detached(priority: .userInitiated) {
            var ids = Set<UUID>()
            for (id, m) in items {
                if Task.isCancelled { return }
                if let m, query.matches(m) { ids.insert(id) }
            }
            let found = ids
            await MainActor.run {
                self.matchIDs = found
                self.substructureStatus = "\(found.count) of \(items.count) contain it"
                self.applyText()
            }
        }
    }

    func applyText() {
        let t = search.lowercased().trimmingCharacters(in: .whitespaces)
        visible = entries.filter { e in (matchIDs?.contains(e.id) ?? true) && (t.isEmpty || e.searchText.contains(t)) }
        if let s = selection, !visible.contains(where: { $0.id == s }) { selection = visible.first?.id }
        if selection == nil { selection = visible.first?.id }
    }

    /// 2D drawing for an entry (computed once, off the main thread).
    func drawing(for e: CollectionEntry) -> StructureDrawing? {
        if let d = drawings[e.id] { return d }
        guard let m = e.molecule else { return nil }
        let id = e.id
        Task.detached(priority: .utility) {
            let d = StructureDrawing(Depictor.depict(m, stereo: e.stereo))
            await MainActor.run { self.drawings[id] = d }
        }
        return nil
    }

    var selected: CollectionEntry? { entries.first { $0.id == selection } }

    /// Open the selected molecule in its own 3D window (SDF coordinates if 3D, else built from SMILES).
    func openIn3D(_ e: CollectionEntry) {
        Task.detached(priority: .userInitiated) {
            var m: Molecule? = nil
            if let mol = e.molecule, Depictor.isThreeDimensionalPublic(mol) { m = mol }
            else if !e.smiles.isEmpty { m = try? SMILES3D.build(e.smiles) }
            else if let mol = e.molecule, let s = Optional(SMILES.write(mol)) { m = try? SMILES3D.build(s) }
            guard var mol = m else { return }
            mol.title = e.name
            let final = mol
            await MainActor.run { DrawingExport.openInNewWindow(final) }
        }
    }
}

/// Reads SDF, SMILES and CSV/TSV collections.
enum CollectionReader {
    struct ReadError: LocalizedError { let message: String; var errorDescription: String? { message } }

    static func read(_ url: URL) throws -> [CollectionEntry] {
        let text = try String(contentsOf: url, encoding: .utf8)
        switch url.pathExtension.lowercased() {
        case "sdf", "sd", "mol":
            let recs = try MDLMolFormat.parse(text)
            return recs.prefix(CollectionModel.maxEntries).enumerated().map { k, r in
                let props = r.properties.map { ($0.name, $0.value) }
                let name = r.molecule.title.isEmpty
                    ? (props.first { ["name", "_name", "title", "id", "compound"].contains($0.0.lowercased()) }?.1 ?? "Molecule \(k + 1)")
                    : r.molecule.title
                return CollectionEntry(index: k, name: name, smiles: SMILES.write(r.molecule), molecule: r.molecule, properties: props)
            }
        case "csv", "tsv":
            return try readTable(text, separator: url.pathExtension.lowercased() == "tsv" ? "\t" : ",")
        default:   // .smi, .smiles, .txt: "SMILES [name]" per line
            var out: [CollectionEntry] = []
            for line in text.split(whereSeparator: \.isNewline) where out.count < CollectionModel.maxEntries {
                let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                guard let smi = parts.first, !smi.hasPrefix("#"), !smi.isEmpty else { continue }
                let parsed = try? SMILES.parse(smi)
                if out.isEmpty && parsed == nil { continue }        // header line
                out.append(CollectionEntry(index: out.count, name: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "Molecule \(out.count + 1)",
                                           smiles: smi, molecule: parsed?.molecule, properties: [], stereo: parsed?.stereo))
            }
            guard !out.isEmpty else { throw ReadError(message: "No SMILES found in \(url.lastPathComponent)") }
            return out
        }
    }

    /// CSV/TSV with a header row; the SMILES column is found by name (or by content).
    static func readTable(_ text: String, separator: Character) throws -> [CollectionEntry] {
        func split(_ line: Substring) -> [String] {
            var out: [String] = [], cur = "", quoted = false
            for ch in line {
                if ch == "\"" { quoted.toggle() } else if ch == separator && !quoted { out.append(cur); cur = "" } else { cur.append(ch) }
            }
            out.append(cur)
            return out.map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let lines = text.split(whereSeparator: \.isNewline)
        guard let head = lines.first else { throw ReadError(message: "The file is empty") }
        let header = split(head)
        let rows = lines.dropFirst().map(split)
        var smilesCol = header.firstIndex { $0.lowercased().contains("smiles") }
        if smilesCol == nil, let first = rows.first {      // no header name: the first column that parses as SMILES
            smilesCol = first.indices.first { (try? SMILES.parse(first[$0])) != nil && first[$0].count > 1 }
        }
        guard let sc = smilesCol else { throw ReadError(message: "No SMILES column found (name a column “smiles”)") }
        let nameCol = header.firstIndex { ["name", "id", "title", "compound", "molecule"].contains($0.lowercased()) }
        var out: [CollectionEntry] = []
        for row in rows where row.count > sc && out.count < CollectionModel.maxEntries {
            let smi = row[sc]
            let props = header.indices.filter { $0 != sc && $0 != nameCol && $0 < row.count }.map { (header[$0], row[$0]) }
            let parsed = try? SMILES.parse(smi)
            out.append(CollectionEntry(index: out.count, name: nameCol.flatMap { $0 < row.count ? row[$0] : nil } ?? "Molecule \(out.count + 1)",
                                       smiles: smi, molecule: parsed?.molecule, properties: props, stereo: parsed?.stereo))
        }
        return out
    }
}

struct CollectionView: View {
    let url: URL?
    @StateObject private var model = CollectionModel()
    @State private var cardSize: CGFloat = 170

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                toolbar
                Divider()
                content
            }
            .frame(minWidth: 520)
            detail.frame(minWidth: 260, idealWidth: 300, maxWidth: 380)
        }
        .frame(minWidth: 860, minHeight: 540)
        .navigationTitle(url?.lastPathComponent ?? "Collection")
        // Dropping more lists opens each as its own collection; structure files open as documents.
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in DropRouter.handle(providers, editor: nil, asLayers: false) }
        .onAppear {
            if let url, model.entries.isEmpty { model.load(url) }
            if let q = AppEnv.value("COLLECTION_QUERY") { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { model.substructure = q } }   // screenshots
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search names, SMILES, properties", text: $model.search)
                .textFieldStyle(.roundedBorder).frame(minWidth: 160)
                .onChange(of: model.search) { _, _ in model.applyText() }
            Image(systemName: "hexagon").foregroundStyle(.secondary)
            TextField("Substructure (SMILES), e.g. c1ccccc1C(=O)O", text: $model.substructure)
                .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced)).frame(minWidth: 200)
            if !model.substructureStatus.isEmpty { Text(model.substructureStatus).font(.caption).foregroundStyle(.secondary).fixedSize() }
            Spacer()
            Text("\(model.visible.count) of \(model.entries.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Picker("", selection: $model.mode) {
                Image(systemName: "square.grid.2x2").tag(CollectionModel.Mode.cards)
                Image(systemName: "list.bullet").tag(CollectionModel.Mode.table)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if model.mode == .cards {
                Slider(value: $cardSize, in: 120...280).frame(width: 90).help("Card size")
            }
        }
        .padding(10)
    }

    @ViewBuilder private var content: some View {
        if let e = model.loadError {
            Text(e).foregroundStyle(.red).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.entries.isEmpty {
            ProgressView("Reading…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.mode == .cards {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: cardSize), spacing: 12)], spacing: 12) {
                    ForEach(model.visible) { e in card(e) }
                }
                .padding(12)
            }
        } else {
            Table(model.visible, selection: $model.selection) {
                TableColumn("") { e in thumb(e).frame(width: 64, height: 48) }.width(70)
                TableColumn("Name") { e in Text(e.name) }
                TableColumn("SMILES") { e in Text(e.smiles).font(.system(.caption, design: .monospaced)).lineLimit(1) }
                TableColumn("Formula") { e in Text(e.formula) }.width(90)
                TableColumn("MW") { e in Text(e.weight.map { String(format: "%.1f", $0) } ?? "") }.width(60)
            }
        }
    }

    private func thumb(_ e: CollectionEntry) -> some View {
        ZStack {
            Color.white
            if let d = model.drawing(for: e) { StructureCanvas(drawing: d, style: thumbStyle) }
            else if e.molecule == nil { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
    }

    private var thumbStyle: DrawingStyle {
        var s = DrawingStyle(); s.foreground = .black; s.padding = 6; s.maxBondLength = 22; return s
    }

    private func card(_ e: CollectionEntry) -> some View {
        let on = model.selection == e.id
        return VStack(spacing: 4) {
            thumb(e).frame(height: cardSize * 0.72).clipShape(RoundedRectangle(cornerRadius: 8))
            Text(e.name).font(.caption).lineLimit(1).truncationMode(.middle)
        }
        .padding(6)
        .background(on ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.openIn3D(e) }
        .onTapGesture { model.selection = e.id }
        .help("Click to select, double-click to open in 3D")
    }

    private var detail: some View {
        ScrollView {
            if let e = model.selected {
                VStack(alignment: .leading, spacing: 10) {
                    ZStack {
                        Color.white
                        if let d = model.drawing(for: e) { StructureCanvas(drawing: d, style: { var s = thumbStyle; s.maxBondLength = 30; return s }()) }
                    }
                    .frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 10))
                    Text(e.name).font(.headline).textSelection(.enabled)
                    if let w = e.weight { Text("\(e.formula) · \(String(format: "%.2f", w)) g/mol").font(.callout).foregroundStyle(.secondary) }
                    HStack {
                        Text(e.smiles).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(3)
                        Spacer()
                        Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(e.smiles, forType: .string) } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).help("Copy SMILES")
                    }
                    Button { model.openIn3D(e) } label: { Label("Open in 3D", systemImage: "cube") }
                        .disabled(e.molecule == nil && e.smiles.isEmpty)
                    if !e.properties.isEmpty {
                        Divider()
                        ForEach(Array(e.properties.enumerated()), id: \.offset) { _, p in
                            LabeledContent(p.0) { Text(p.1).textSelection(.enabled).lineLimit(2) }.font(.caption)
                        }
                    }
                }
                .padding(12)
            } else {
                Text("Select a molecule").foregroundStyle(.secondary).padding()
            }
        }
    }
}
