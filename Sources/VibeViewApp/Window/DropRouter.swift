import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolIO

/// One place that decides what a dropped (or Dock-opened) file or folder does: folders join the Files sidebar,
/// sessions restore, SMILES/CSV lists open as collections, and everything else opens as a document — or, with ⌥
/// held or the Layers panel open, overlays the structure as layers.
@MainActor
enum DropRouter {
    /// Set by the first document window; lets the app delegate open collection windows.
    static var openWindow: OpenWindowAction?

    static func open(_ urls: [URL], into editor: EditorModel? = nil, asLayers: Bool = false) {
        var layerFiles: [URL] = []
        var folders: [URL] = []
        for u in urls {
            switch DropKind.classify(u) {
            case .folder: folders.append(u)
            case .session: SessionStore.open(u)
            case .collection:
                if let ow = openWindow { ow(id: "collection", value: u) } else { DocumentOpener.open(u) }
            case .structure:
                if asLayers, editor != nil { layerFiles.append(u) } else { DocumentOpener.open(u) }
            case .trajectory:
                // Onto a window whose structure has the same atoms: play it there. Otherwise open it on its own.
                if let e = editor, !e.molecule.atoms.isEmpty,
                   MDTrajectoryLoader.atomCount(url: u).map({ $0 == e.molecule.atoms.count }) ?? (MDTrajectoryFormat.forExtension(u.pathExtension) == .mdcrd) {
                    e.loadTrajectory(u)
                } else {
                    DocumentOpener.open(u)
                }
            }
        }
        if !folders.isEmpty { addFolders(folders, editor: editor) }
        if let e = editor, !layerFiles.isEmpty {
            do {
                let n = try e.addLayers(from: layerFiles)
                e.showLayers = true
                e.statusMessage = "Added \(n) layer\(n == 1 ? "" : "s")"
            } catch { e.statusMessage = error.localizedDescription }
        }
    }

    /// Adds folders to the Files sidebar and shows it in the given (or front) window.
    static func addFolders(_ folders: [URL], editor: EditorModel?) {
        FolderStore.shared.add(folders)
        UserDefaults.standard.set("files", forKey: "vibeview.rightSidebar.tab")
        let e = editor ?? EditorRegistry.live.first
        e?.showInspector = true
        e?.statusMessage = folders.count == 1 ? "Added “\(folders[0].lastPathComponent)” to Files" : "Added \(folders.count) folders to Files"
    }

    /// Resolves file URLs from drop providers, then routes them on the main actor.
    /// Plain text (a SMILES or coordinates dragged from a browser or editor) is pasted into `editor`.
    static func handle(_ providers: [NSItemProvider], editor: EditorModel?, asLayers: Bool) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        if !files.isEmpty {
            let group = DispatchGroup()
            let box = URLBox()
            for p in files {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { box.append(url) }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                MainActor.assumeIsolated { open(box.urls, into: editor, asLayers: asLayers) }
            }
            return true
        }
        guard let editor, let p = providers.first(where: { $0.canLoadObject(ofClass: String.self) }) else { return false }
        _ = p.loadObject(ofClass: String.self) { s, _ in
            guard let s else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { _ = editor.pasteStructureText(s, source: "drop") }
            }
        }
        return true
    }

    static let dropTypes: [UTType] = [.fileURL, .plainText, .utf8PlainText]
}

/// Collects URLs from item-provider callbacks (which arrive on arbitrary queues).
private final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [URL] = []
    func append(_ u: URL) { lock.lock(); items.append(u); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return items }
}
