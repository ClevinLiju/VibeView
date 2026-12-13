import AppKit
import Combine
import MolCore

/// Reopens the windows of the last run, and recovers unsaved structures after a crash.
///
/// Every open structure window is written to `~/Library/Application Support/VibeView/Restore/` as a session (the same
/// JSON as File ▸ Save Session) a couple of seconds after each edit and every 30 s, and once more on quit. The
/// manifest records whether the app quit normally:
/// - normal quit: the windows come back on the next launch (Settings ▸ General ▸ Reopen windows; on by default);
/// - crash or force quit: the next launch offers to restore them, unsaved edits included.
/// Launching with files (Finder, `open`, the command line) opens just those files; a crash is still offered.
@MainActor
enum WindowRestore {
    static let reopenKey = "vibeview.restore.reopenWindows"
    static var reopenEnabled: Bool { UserDefaults.standard.object(forKey: reopenKey) as? Bool ?? true }

    struct Manifest: Codable {
        var cleanExit: Bool
        var saved: Date
        var windows: [Entry]
    }
    struct Entry: Codable {
        var file: String          // session file name inside the restore folder
        var title: String
        var edited: Bool
    }

    /// `VIBEVIEW_RESTORE_DIR` overrides the folder (tests, headless runs).
    private static var directory: URL {
        if let d = AppEnv.value("RESTORE_DIR") { return URL(fileURLWithPath: d, isDirectory: true) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("VibeView/Restore", isDirectory: true)
    }
    private static var manifestURL: URL { directory.appendingPathComponent("manifest.json") }

    private static var timer: Timer?
    private static var pending: DispatchWorkItem?
    /// Watched editors (weakly) and their change subscriptions, by the editor's never-reused `uid`.
    private static var observed: [Int: WeakEditor] = [:]
    private static var bag: [Int: AnyCancellable] = [:]
    /// Last bytes written per session file, so unchanged windows aren't rewritten.
    private static var lastWritten: [String: Data] = [:]
    /// Session file name per window (stable while the window is open).
    private static var names: [Int: String] = [:]
    private static var started = false
    /// True while the previous run's windows are reopening: saving then would delete sessions not yet read.
    private static var restoring = false

    // MARK: launch

    /// Call once at launch. `openedFiles`: the app was launched to open specific files.
    static func start(openedFiles: Bool) {
        guard !started, AppEnv.value("SNAPSHOT_DIR") == nil || AppEnv.value("RESTORE_DIR") != nil, AppEnv.value("README_SHOTS") == nil else { return }
        started = true
        let previous = readManifest()
        // From now on this run counts as "not yet quit cleanly".
        writeManifest(cleanExit: false)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { saveAll() } }
        guard let previous, !previous.windows.isEmpty else { return }
        if !previous.cleanExit {
            offerRecovery(previous)
        } else if reopenEnabled && !openedFiles {
            restore(previous.windows)
        }
    }

    private static func offerRecovery(_ m: Manifest) {
        // VIBEVIEW_RESTORE_AUTO=restore|skip answers the question without showing it (tests).
        switch AppEnv.value("RESTORE_AUTO")?.lowercased() {
        case "restore"?: restore(m.windows); return
        case "skip"?: discard(m.windows); return
        default: break
        }
        let edited = m.windows.filter(\.edited).count
        let a = NSAlert()
        a.messageText = "VibeView didn't quit normally"
        let n = m.windows.count
        a.informativeText = "Restore the \(n) window\(n == 1 ? "" : "s") that \(n == 1 ? "was" : "were") open"
            + (edited > 0 ? ", including unsaved changes in \(edited)?" : "?")
        a.addButton(withTitle: "Restore")
        a.addButton(withTitle: "Don't Restore")
        if a.runModal() == .alertFirstButtonReturn { restore(m.windows) } else { discard(m.windows) }
    }

    /// Opens the saved windows one after another (each waits for the previous window to appear).
    private static func restore(_ entries: [Entry]) {
        var queue = entries
        restoring = true
        func next() {
            guard !queue.isEmpty else { restoring = false; saveAll(); return }
            let en = queue.removeFirst()
            let url = directory.appendingPathComponent(en.file)
            guard let d = try? Data(contentsOf: url), let s = try? SessionStore.decode(d) else { next(); return }
            do { try SessionStore.open(s, name: en.title, completion: { next() }) } catch { next() }
        }
        next()
    }

    private static func discard(_ entries: [Entry]) {
        for en in entries { try? FileManager.default.removeItem(at: directory.appendingPathComponent(en.file)) }
        writeManifest(cleanExit: false)
    }

    // MARK: saving

    /// Watch an editor: save shortly after each edit. Called when its window appears.
    static func watch(_ e: EditorModel) {
        let id = e.uid
        guard started, observed[id] == nil else { return }
        // Forget editors that are gone (closed windows), then watch this one.
        for (k, w) in observed where w.editor == nil { observed[k] = nil; bag[k] = nil }
        observed[id] = WeakEditor(editor: e)
        bag[id] = e.$molecule.dropFirst().sink { _ in scheduleSave() }
    }

    static func scheduleSave() {
        pending?.cancel()
        let w = DispatchWorkItem { MainActor.assumeIsolated { saveAll() } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }

    /// Windows still on screen (an editor whose window closed may linger until it is released).
    private static var openEditors: [EditorModel] {
        EditorRegistry.live.filter { $0.viewport.renderer.view.window?.isVisible == true }
    }

    static func saveAll(cleanExit: Bool = false) {
        guard started, !restoring else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var entries: [Entry] = []
        var keep = Set<String>(["manifest.json"])
        for e in openEditors {
            let hasStructure = !e.molecule.atoms.isEmpty
            guard hasStructure || e.fileURL != nil else { continue }   // blank Untitled windows aren't worth restoring
            let edited = e.canUndo
            let name = names[e.uid] ?? "window-\(UUID().uuidString).vibeview"
            names[e.uid] = name
            keep.insert(name)
            entries.append(Entry(file: name, title: title(of: e), edited: edited))
            // Unedited files reopen from disk: leave the structure out so big proteins don't get rewritten.
            let temporary = e.fileURL.map { $0.path.hasPrefix(FileManager.default.temporaryDirectory.path) } ?? true
            guard let data = try? SessionStore.encode(e, includeStructure: edited || temporary) else { continue }
            if lastWritten[name] == data { continue }
            lastWritten[name] = data
            try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
        // Remove sessions of windows that have closed.
        if let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for f in files where !keep.contains(f) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(f))
                lastWritten[f] = nil
            }
        }
        write(Manifest(cleanExit: cleanExit, saved: Date(), windows: entries))
    }

    /// Final save on quit; marks the run as a clean exit.
    static func applicationWillTerminate() {
        guard started else { return }
        timer?.invalidate()
        restoring = false
        saveAll(cleanExit: true)
    }

    private static func title(of e: EditorModel) -> String {
        if let u = e.fileURL { return u.deletingPathExtension().lastPathComponent }
        let t = e.molecule.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = (t.isEmpty ? "Recovered" : t).replacingOccurrences(of: "/", with: "-")
        return String(safe.prefix(60))
    }

    // MARK: manifest

    private static func readManifest() -> Manifest? {
        guard let d = try? Data(contentsOf: manifestURL) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(Manifest.self, from: d)
    }

    private static func writeManifest(cleanExit: Bool) {
        let windows = readManifest()?.windows ?? []
        write(Manifest(cleanExit: cleanExit, saved: Date(), windows: windows))
    }

    private static func write(_ m: Manifest) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted]
        if let d = try? enc.encode(m) { try? d.write(to: manifestURL, options: .atomic) }
    }
}
