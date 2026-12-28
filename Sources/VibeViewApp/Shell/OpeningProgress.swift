import AppKit
import SwiftUI
import MolIO

import ObjectiveC

/// Opens big files without freezing the app. SwiftUI reads a document on the main thread, so a 30 MB output used to
/// hang every window, with no sign of life, for as long as the parse took. Files over `backgroundThreshold` are now
/// read on a background thread first, with a small "Opening …" panel (spinner, Cancel); the document then takes the
/// parsed result from `PreparsedFiles` instead of reading the file again.
///
/// Every open goes through `openDocument(withContentsOf:display:completionHandler:)`: File ▸ Open, Open Recent,
/// Finder, drops, the `open` command and agents. SwiftUI installs its own document controller (a subclass of ours
/// crashes it at launch), so `install()` swaps that one method on whatever class the shared controller is.
@MainActor
enum BackgroundOpening {
    /// Smaller files read fast enough on the main thread.
    static let backgroundThreshold = 1_000_000
    private static var installed = false

    /// Idempotent; call once SwiftUI has created the shared controller (applicationDidFinishLaunching) and before
    /// any open.
    static func install() {
        guard !installed else { return }
        installed = true
        let cls: AnyClass = type(of: NSDocumentController.shared)
        let original = #selector(NSDocumentController.openDocument(withContentsOf:display:completionHandler:))
        let replacement = #selector(NSDocumentController.vv_openDocument(withContentsOf:display:completionHandler:))
        guard let m1 = class_getInstanceMethod(cls, original),
              let m2 = class_getInstanceMethod(NSDocumentController.self, replacement) else { return }
        // Add ours on the concrete class if it inherits the method; otherwise exchange the two implementations.
        if class_addMethod(cls, original, method_getImplementation(m2), method_getTypeEncoding(m2)) {
            class_replaceMethod(cls, replacement, method_getImplementation(m1), method_getTypeEncoding(m1))
        } else {
            method_exchangeImplementations(m1, m2)
        }
        debugLog("background opening installed on \(NSStringFromClass(cls))")
    }

    /// True when the file is read in the background (the original open then runs once the read is done).
    static func open(_ url: URL, controller: NSDocumentController,
                     completion: @escaping (NSDocument?, Bool, (any Error)?) -> Void,
                     original: @escaping () -> Void) -> Bool {
        let size = ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize) ?? 0
        guard url.isFileURL, size >= backgroundThreshold, controller.document(for: url) == nil else { return false }
        // Already being read: the first request opens it.
        let progress = ParseProgress()
        guard OpeningProgress.shared.begin(url, size: size, progress: progress) else {
            completion(nil, false, CocoaError(.userCancelled)); return true
        }
        DispatchQueue.global(qos: .userInitiated).async {
            PreparsedFiles.parse(url, progress: progress)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if OpeningProgress.shared.end(url) {
                        PreparsedFiles.discard(url)
                        completion(nil, false, CocoaError(.userCancelled))
                    } else {
                        original()
                    }
                }
            }
        }
        return true
    }
}

extension NSDocumentController {
    /// After `BackgroundOpening.install()` this runs as `openDocument(withContentsOf:…)`, and calling
    /// `vv_openDocument` runs the original.
    @objc dynamic func vv_openDocument(withContentsOf url: URL, display displayDocument: Bool,
                                       completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        PreparsedFiles.noteFolder(of: url)
        let started = MainActor.assumeIsolated {
            BackgroundOpening.open(url, controller: self, completion: completionHandler) { [self] in
                self.vv_openDocument(withContentsOf: url, display: displayDocument, completionHandler: completionHandler)
            }
        }
        if !started { vv_openDocument(withContentsOf: url, display: displayDocument, completionHandler: completionHandler) }
    }
}

/// Results of background reads, handed to `MoleculeDocument.init(configuration:)`, which only sees the file name
/// and contents (not the URL): they are matched by file name and byte count, and taken once.
enum PreparsedFiles {
    private struct Key: Hashable { let name: String; let bytes: Int }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var store: [Key: Result<LoadedFile, any Error>] = [:]

    nonisolated(unsafe) private static var folders: [Key: URL] = [:]

    /// Remembers where a file about to be opened is: Turbomole and CP2K keep parts of a run in files next to it, and the
    /// document isn't told its folder.
    static func noteFolder(of url: URL) {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return }
        lock.lock(); defer { lock.unlock() }
        folders[Key(name: url.lastPathComponent, bytes: size)] = url.deletingLastPathComponent()
    }
    static func takeFolder(fileName: String?, bytes: Int) -> URL? {
        guard let fileName else { return nil }
        lock.lock(); defer { lock.unlock() }
        return folders.removeValue(forKey: Key(name: fileName, bytes: bytes))
    }

    /// The extension `MoleculeDocument` passes to `IOBridge` for this file name.
    static func documentExtension(forFileName name: String) -> String {
        let e = (name as NSString).pathExtension
        return MolFormat.forExtension(e)?.ext ?? e
    }

    /// Reads and parses `url` exactly as the document would, and keeps the outcome for it.
    @discardableResult
    static func parse(_ url: URL, progress: ParseProgress) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }   // the document reports the error
        let name = url.lastPathComponent
        let t0 = CFAbsoluteTimeGetCurrent()
        // The readers report to `progress` (the card's bar) and stop with CancellationError when it is cancelled.
        let r = ParseProgress.$current.withValue(progress) {
            Result { try IOBridge.read(data: data, ext: documentExtension(forFileName: name), fileName: name,
                                       directory: url.deletingLastPathComponent()) }
        }
        debugLog(String(format: "background read %@ in %.0f ms%@", name, (CFAbsoluteTimeGetCurrent() - t0) * 1000,
                        progress.isCancelled ? " (cancelled)" : ""))
        if progress.isCancelled { return false }
        lock.lock(); store[Key(name: name, bytes: data.count)] = r; lock.unlock()
        return true
    }

    /// The kept outcome for these file contents, if any (removed from the store).
    static func take(fileName: String?, bytes: Int) -> Result<LoadedFile, any Error>? {
        guard let fileName else { return nil }
        lock.lock(); defer { lock.unlock() }
        return store.removeValue(forKey: Key(name: fileName, bytes: bytes))
    }

    static func discard(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        store = store.filter { $0.key.name != url.lastPathComponent }
    }
}

/// The floating "Opening …" card. It appears only if a read takes longer than a moment, shows how far the read has got
/// (the readers report through `ParseProgress`), and Cancel stops the reads.
@MainActor
final class OpeningProgress: ObservableObject {
    static let shared = OpeningProgress()

    struct Item: Identifiable { let url: URL; let size: Int; let progress: ParseProgress; var id: URL { url } }
    @Published private(set) var items: [Item] = []
    private var cancelled = Set<URL>()
    private var panel: NSPanel?

    /// False when the file is already being read (a second request for it is ignored).
    func begin(_ url: URL, size: Int, progress: ParseProgress) -> Bool {
        guard !items.contains(where: { $0.url == url }) else { return false }
        items.append(Item(url: url, size: size, progress: progress))
        cancelled.remove(url)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.items.contains(where: { $0.url == url }) else { return }
                self.showPanel()
            }
        }
        return true
    }

    /// Removes the file from the panel. Returns true when the user cancelled it.
    func end(_ url: URL) -> Bool {
        items.removeAll { $0.url == url }
        if items.isEmpty { hidePanel() }
        return cancelled.remove(url) != nil
    }

    func cancelAll() {
        for i in items { cancelled.insert(i.url); i.progress.cancel() }
        items.removeAll()
        hidePanel()
    }

    private func hidePanel() {
        guard let p = panel else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
    }

    /// Room around the card for its shadow (the panel itself is transparent).
    static let shadowMargin: CGFloat = 28

    private func showPanel() {
        if panel == nil {
            // Borderless and transparent: the SwiftUI card draws its own rounded material, edge and shadow, like the
            // command palette, instead of a system window frame.
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 120),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.isMovableByWindowBackground = true
            p.becomesKeyOnlyIfNeeded = true
            let host = NSHostingView(rootView: OpeningProgressView(model: self).padding(Self.shadowMargin))
            host.sizingOptions = [.intrinsicContentSize]
            p.contentView = host
            p.setContentSize(host.fittingSize)
            panel = p
        }
        guard let p = panel, !p.isVisible else { return }
        p.appearance = InterfaceStyle.current == .graphite ? NSAppearance(named: .darkAqua) : nil   // Graphite is always dark
        // Over the front window, a third of the way down (where the command palette sits); it moves with it.
        if let w = NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.orderedWindows.first(where: { $0.isVisible && !($0 is NSPanel) }),
           w !== p {
            let f = w.frame
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.maxY - f.height / 3 - p.frame.height / 2))
            w.addChildWindow(p, ordered: .above)
        } else {
            p.center()
        }
        p.orderFrontRegardless()
    }
}

private struct OpeningProgressView: View {
    @ObservedObject var model: OpeningProgress
    @AppStorage(InterfaceStyle.key) private var interface = InterfaceStyle.classic.rawValue

    private let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "doc.text").font(.system(size: 18)).foregroundStyle(Color.accentColor).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    if let first = model.items.first {
                        Text("Opening \(first.url.lastPathComponent)").font(.headline).lineLimit(1).truncationMode(.middle)
                        Text(detail(first)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                Button("Cancel") { model.cancelAll() }
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            // Polled: the readers update the fraction from a background thread.
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let f = model.items.first?.progress.fraction ?? 0
                if f > 0 { ProgressView(value: f).progressViewStyle(.linear).controlSize(.small) }
                else { ProgressView().progressViewStyle(.linear).controlSize(.small) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(width: 380)
        .modifier(OpeningCardChrome(shape: shape, graphite: interface == InterfaceStyle.graphite.rawValue))
    }

    private func detail(_ item: OpeningProgress.Item) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)
        let more = model.items.count - 1
        return more > 0 ? "\(size) · \(more) more file\(more == 1 ? "" : "s") waiting" : "\(size) · reading the calculation"
    }
}

/// Same card treatment as the floating inspector and command palette: glass on macOS 26, material before.
private struct OpeningCardChrome: ViewModifier {
    let shape: RoundedRectangle
    let graphite: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.background { Color.clear.glassEffect(.regular, in: shape) }
                .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        } else if graphite {
            content
                .background(InterfaceStyle.cardFill, in: shape)
                .overlay(shape.strokeBorder(InterfaceStyle.cardEdge))
                .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(.separator))
                .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
        }
    }
}
