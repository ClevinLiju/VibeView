import SwiftUI
import AppKit
import MolIO

/// Folders added to the Files browser (right sidebar ▸ Files). Shared by every window and remembered between launches.
@MainActor
final class FolderStore: ObservableObject {
    static let shared = FolderStore()
    static let key = "vibeview.browserFolders"

    @Published private(set) var folders: [URL]
    /// Bumped by Refresh so open folders list their contents again.
    @Published private(set) var generation = 0

    private init() {
        folders = (UserDefaults.standard.stringArray(forKey: Self.key) ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func add(_ urls: [URL]) {
        for u in urls.map(\.standardizedFileURL) where !folders.contains(u) { folders.append(u) }
        save()
    }

    func remove(_ url: URL) { folders.removeAll { $0 == url }; save() }
    func refresh() { generation += 1 }

    /// Asks for one or more folders with the standard open panel.
    func chooseFolders() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        p.prompt = "Add"
        p.message = "Choose folders to show in the Files sidebar."
        if p.runModal() == .OK { add(p.urls) }
    }

    private func save() { UserDefaults.standard.set(folders.map(\.path), forKey: Self.key) }
}

/// Right sidebar ▸ Files: the added folders as a tree of the files VibeView can open. Click a file to open it.
struct FilesBrowserView: View {
    @ObservedObject var editor: EditorModel
    @ObservedObject private var store = FolderStore.shared
    @State private var dropTargeted = false

    var body: some View {
        list
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                        .padding(4).allowsHitTesting(false)
                }
            }
            // Drop folders to add them; a dropped file adds the folder it is in.
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                for p in providers {
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        guard let url else { return }
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                let folder = DropKind.classify(url) == .folder ? url : url.deletingLastPathComponent()
                                DropRouter.addFolders([folder], editor: editor)
                            }
                        }
                    }
                }
                return !providers.isEmpty
            }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Folders").font(.headline)
                Spacer()
                Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Refresh").disabled(store.folders.isEmpty)
                Button { store.chooseFolders() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).help("Add a folder")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            if store.folders.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text("Add a folder, or drop one here, to browse its structures and calculation outputs.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Add Folder…") { store.chooseFolders() }
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(store.folders, id: \.self) { f in
                            FolderNode(editor: editor, url: f, isRoot: true, depth: 0)
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 8)
                }
                .id(store.generation)
            }
        }
    }
}

private struct FolderNode: View {
    @ObservedObject var editor: EditorModel
    let url: URL
    let isRoot: Bool
    let depth: Int
    @State private var expanded: Bool
    @State private var entries: [FolderListing.Entry]? = nil

    init(editor: EditorModel, url: URL, isRoot: Bool, depth: Int) {
        self.editor = editor; self.url = url; self.isRoot = isRoot; self.depth = depth
        _expanded = State(initialValue: isRoot)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 10)
                    Image(systemName: isRoot ? "folder.fill" : "folder").foregroundStyle(Color.accentColor)
                    Text(url.lastPathComponent).fontWeight(isRoot ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.leading, CGFloat(depth) * 14).padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(url.path)
            .contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                if isRoot { Button("Remove Folder") { FolderStore.shared.remove(url) } }
            }
            if expanded {
                let list = entries ?? []
                if list.isEmpty {
                    Text(FileManager.default.isReadableFile(atPath: url.path) ? "No structure files" : "Folder not found")
                        .font(.caption).foregroundStyle(.tertiary)
                        .padding(.leading, CGFloat(depth + 1) * 14 + 15).padding(.vertical, 3)
                }
                ForEach(list) { e in
                    if e.isFolder {
                        FolderNode(editor: editor, url: e.url, isRoot: false, depth: depth + 1)
                    } else {
                        FileRow(editor: editor, url: e.url, depth: depth + 1)
                    }
                }
            }
        }
        .onAppear { if expanded && entries == nil { entries = FolderListing.entries(in: url) } }
        .onChange(of: expanded) { _, open in if open { entries = FolderListing.entries(in: url) } }
    }
}

private struct FileRow: View {
    @ObservedObject var editor: EditorModel
    let url: URL
    let depth: Int
    /// What the file holds (an .out/.log is told apart by its first few KB), worked out in the background.
    @State private var format: MoleculeFileFormat?

    var body: some View {
        let current = editor.fileURL?.standardizedFileURL == url.standardizedFileURL
        let kind = FileKind(url: url, format: format)
        Button { DocumentOpener.open(url) } label: {
            HStack(spacing: 5) {
                Image(systemName: kind.symbol).foregroundStyle(kind.colour).frame(width: 16)
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 14 + 15).padding(.vertical, 3).padding(.trailing, 4)
            .background(current ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(kind.name): \(url.lastPathComponent)")
        .task(id: url) {
            if let known = FileFormatCache.shared.cached(url) { format = known }
            format = await FileFormatCache.shared.format(for: url)
        }
        .contextMenu {
            Button("Open") { DocumentOpener.open(url) }
            Button("Open as Layer") {
                do { _ = try editor.addLayers(from: [url]) } catch { editor.statusMessage = error.localizedDescription }
            }
            .disabled(editor.molecule.atoms.isEmpty)
            Menu("Convert To") {
                ForEach(FileConversion.targets(from: format), id: \.self) { f in
                    Button("\(f.displayName) (.\(f.fileExtensions.first ?? ""))") { convert(to: f) }
                }
            }
            .disabled(format == .xtbOutput)
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    private func convert(to f: MoleculeFileFormat) {
        do {
            let out = try FileConversion.convert(url, to: f)
            FolderStore.shared.refresh()
            var msg = "Converted \(url.lastPathComponent) to \(out.url.lastPathComponent)"
            msg += ": \(out.frameCount) frame\(out.frameCount == 1 ? "" : "s"), \(out.atomCount) atoms"
            if [.gaussianInput, .orcaInput, .qchemInput].contains(f) { msg += " (with the Calculation Setup's last method, basis, cores and memory; check them before running)" }
            editor.statusMessage = msg
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn’t convert \(url.lastPathComponent)"
            a.informativeText = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            a.runModal()
        }
    }
}

/// How the Files sidebar draws a file: a symbol for what it holds (structure, ensemble, protein, input, output,
/// orbitals, grid, vibrations) tinted by the program or family it belongs to.
struct FileKind {
    let symbol: String
    let colour: Color
    let name: String

    static let gaussian = Color(red: 0.30, green: 0.45, blue: 0.95)
    static let orca = Color.orange
    static let qchem = Color.teal
    static let xtb = Color.pink
    static let nwchem = Color.green
    static let gamess = Color.brown

    init(url: URL, format: MoleculeFileFormat?) {
        let ext = url.pathExtension.lowercased()
        switch format ?? MoleculeFileFormat.format(forExtension: ext) {
        case .xyz?: (symbol, colour, name) = ("atom", .cyan, "XYZ structure")
        case .mol?: (symbol, colour, name) = ("hexagon", .green, "MDL Molfile")
        case .sdf?: (symbol, colour, name) = ("square.stack.3d.up", .green, "SD file (records)")
        case .cml?: (symbol, colour, name) = ("chevron.left.forwardslash.chevron.right", .mint, "Chemical Markup Language")
        case .pdb?:
            let cif = ext == "cif" || ext == "mmcif"
            (symbol, colour, name) = ("scribble.variable", .purple, cif ? "PDBx/mmCIF" : "Protein Data Bank")
        case .gaussianInput?: (symbol, colour, name) = ("doc.badge.gearshape", Self.gaussian, "Gaussian input")
        case .orcaInput?: (symbol, colour, name) = ("doc.badge.gearshape", Self.orca, "ORCA input")
        case .qchemInput?: (symbol, colour, name) = ("doc.badge.gearshape", Self.qchem, "Q-Chem input")
        case .gaussianOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", Self.gaussian, "Gaussian output")
        case .orcaOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", Self.orca, "ORCA output")
        case .qchemOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", Self.qchem, "Q-Chem output")
        case .xtbOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", Self.xtb, "xtb output")
        case .nwchemOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", Self.nwchem, "NWChem output")
        case .gamessOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", Self.gamess, "GAMESS output")
        case .gamessUKOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", Self.gamess, "GAMESS-UK output")
        case .diracOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", .indigo, "DIRAC output")
        case .vaspOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", .brown, "VASP output")
        case .espressoOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", .mint, "Quantum ESPRESSO output")
        case .cp2kOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", .cyan, "CP2K output")
        case .psi4Output?: (symbol, colour, name) = ("doc.text.magnifyingglass", .purple, "Psi4 output")
        case .mopacOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", .yellow, "MOPAC output")
        case .turbomoleOutput?: (symbol, colour, name) = ("doc.text.magnifyingglass", .red, "Turbomole output")
        case .turbomoleData?: (symbol, colour, name) = ("atom", .red, "Turbomole data")
        case .mol2?: (symbol, colour, name) = ("hexagon", .teal, "Tripos MOL2")
        case .pdbqt?: (symbol, colour, name) = ("scribble.variable", .teal, "AutoDock PDBQT")
        case .formattedCheckpoint?: (symbol, colour, name) = ("circle.hexagongrid.fill", Self.gaussian, "Formatted checkpoint")
        case .molden?: (symbol, colour, name) = ("circle.hexagongrid", .yellow, "Molden orbitals")
        case .aimWavefunction?: (symbol, colour, name) = ("circle.hexagongrid", .orange, "AIM wavefunction")
        case .cube?: (symbol, colour, name) = ("cube.transparent", .indigo, "Cube grid")
        case .orcaHessian?: (symbol, colour, name) = ("waveform.path", Self.orca, "ORCA Hessian")
        case .poscar?: (symbol, colour, name) = ("cube", .brown, "VASP POSCAR (periodic)")
        case .crystalCIF?: (symbol, colour, name) = ("cube", .brown, "Crystal CIF (periodic)")
        case .gro?: (symbol, colour, name) = ("scribble.variable", .teal, "GROMACS structure")
        case nil: (symbol, colour, name) = ("doc", .secondary, "File")
        }
    }
}

/// File formats for the Files sidebar, detected off the main thread and remembered until the file changes. Telling an
/// .out or .log apart reads its first 64 KB; on a network or cluster mount that is a round trip per file, and for a
/// file that isn't on this Mac (iCloud Drive with "Optimize Mac Storage", other cloud folders) reading it would
/// download it first. Such files are named by their extension instead.
@MainActor
final class FileFormatCache {
    static let shared = FileFormatCache()
    private struct Entry { var modified: Date?; var format: MoleculeFileFormat? }
    private var entries: [URL: Entry] = [:]

    /// What is known already (possibly from before the file last changed), for drawing the row at once.
    func cached(_ url: URL) -> MoleculeFileFormat? { entries[url]?.format }

    func format(for url: URL) async -> MoleculeFileFormat? {
        let previous = entries[url]
        let result: (modified: Date?, format: MoleculeFileFormat?) = await Task.detached(priority: .utility) {
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                             .fileSizeKey, .totalFileAllocatedSizeKey]
            let v = try? url.resourceValues(forKeys: keys)
            let modified = v?.contentModificationDate
            if let p = previous, p.modified == modified { return (modified, p.format) }
            return (modified, Self.isPlaceholder(v) ? Self.byName(url) : MoleculeFileFormat.detect(url: url))
        }.value
        if entries.count > 20_000 { entries.removeAll(keepingCapacity: true) }
        entries[url] = Entry(modified: result.modified, format: result.format)
        return result.format
    }

    /// Not on this Mac: an iCloud item that isn't downloaded, or any cloud placeholder (a size but no blocks).
    nonisolated static func isPlaceholder(_ v: URLResourceValues?) -> Bool {
        guard let v else { return false }
        if v.isUbiquitousItem == true, v.ubiquitousItemDownloadingStatus == .notDownloaded { return true }
        if let size = v.fileSize, size > 0, v.totalFileAllocatedSize == 0 { return true }
        return false
    }

    /// The format from the file name alone.
    nonisolated static func byName(_ url: URL) -> MoleculeFileFormat? {
        if POSCARFormat.matchesFileName(url.lastPathComponent) { return .poscar }
        return MoleculeFileFormat.format(forExtension: url.pathExtension)
    }
}
