import Foundation

/// Linux port of VibeViewApp/Calc/XTBOutputOptions.swift: where xtb runs are written, and whether their .log files
/// are removed afterwards. Same UserDefaults keys as macOS; set in the xtb sheet (Output) and Preferences ▸ xtb,
/// used by every xtb run that keeps a folder (xtb sheet, Compute Wavefunction, queued xtb jobs).
/// The default folder is the Linux job folder: next to the document when it is writable, else
/// `$XDG_DATA_HOME/VibeView/Jobs` (macOS uses ~/Documents/VibeView Calculations for unsaved structures).
@MainActor
enum XTBOutputOptions {
    static let folderKey = "vibeview.xtb.outputFolder"     // "" = default
    static let deleteLogsKey = "vibeview.xtb.deleteLogs"

    /// The folder chosen by the user, if any.
    static var customFolder: URL? {
        guard let p = UserDefaults.standard.string(forKey: folderKey)?.trimmingCharacters(in: .whitespaces), !p.isEmpty else { return nil }
        return URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true)
    }

    static var deleteLogs: Bool { UserDefaults.standard.bool(forKey: deleteLogsKey) }

    static func defaultFolder(documentURL: URL?) -> URL { JobQueue.defaultJobBase(documentURL) }

    static func folder(documentURL: URL?) -> URL { customFolder ?? defaultFolder(documentURL: documentURL) }

    /// A fresh run folder, e.g. `<folder>/aspirin-xtb-20261202-143012`.
    static func jobDirectory(name: String, documentURL: URL?) -> URL {
        folder(documentURL: documentURL)
            .appendingPathComponent("\(JobQueue.safeName(name))-xtb-\(JobQueue.stamp())", isDirectory: true)
    }

    /// Delete the `.log` files of a finished run (xtbopt.log, xtbsiman.log…); the main output `xtb.out`,
    /// the optimized geometry and everything else stay. Returns the names removed.
    @discardableResult
    nonisolated static func removeLogs(in dir: URL) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        var removed: [String] = []
        for n in names where n.lowercased().hasSuffix(".log") {
            if (try? fm.removeItem(at: dir.appendingPathComponent(n))) != nil { removed.append(n) }
        }
        return removed.sorted()
    }

    /// The caption shown under the folder (xtb sheet and Preferences ▸ xtb).
    static func folderCaption(custom: Bool) -> String {
        custom ? "Each run gets its own folder inside this one."
               : "Default: next to the document (when the folder is writable), otherwise ~/.local/share/VibeView/Jobs. Each run gets its own folder."
    }
}
