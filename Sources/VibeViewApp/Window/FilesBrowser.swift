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

    var body: some View {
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
                    Text("Add a folder to browse its structures and calculation outputs here.")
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

    var body: some View {
        let current = editor.fileURL?.standardizedFileURL == url.standardizedFileURL
        Button { DocumentOpener.open(url) } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 14 + 15).padding(.vertical, 3).padding(.trailing, 4)
            .background(current ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(url.lastPathComponent)")
        .contextMenu {
            Button("Open") { DocumentOpener.open(url) }
            Button("Open as Layer") {
                do { _ = try editor.addLayers(from: [url]) } catch { editor.statusMessage = error.localizedDescription }
            }
            .disabled(editor.molecule.atoms.isEmpty)
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    private var icon: String {
        switch url.pathExtension.lowercased() {
        case "out", "log", "orcaout", "qcout", "xtbout": "doc.text.magnifyingglass"
        case "gjf", "com", "gau", "inp", "in", "qcin": "doc.badge.gearshape"
        case "pdb", "ent", "cif", "mmcif": "scribble.variable"
        case "cube", "cub", "fchk", "fch", "molden", "mold", "input": "circle.hexagongrid"
        default: "atom"
        }
    }
}
