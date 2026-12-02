import Foundation

/// Where xtb runs are written, and whether their .log files are removed afterwards. Remembered between runs;
/// set in the xtb settings sheet (Output section) and used by every xtb path (sheet, toolbar button, job queue).
enum XTBOutputOptions {
    static let folderKey = "vibeview.xtb.outputFolder"     // "" = default
    static let deleteLogsKey = "vibeview.xtb.deleteLogs"

    /// The folder chosen by the user, if any.
    static var customFolder: URL? {
        guard let p = UserDefaults.standard.string(forKey: folderKey), !p.isEmpty else { return nil }
        return URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true)
    }

    static var deleteLogs: Bool { UserDefaults.standard.bool(forKey: deleteLogsKey) }

    /// Default: next to the document when it has been saved, else ~/Documents/VibeView Calculations.
    static func defaultFolder(documentURL: URL?) -> URL {
        if let d = documentURL { return d.deletingLastPathComponent() }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("VibeView Calculations", isDirectory: true)
    }

    static func folder(documentURL: URL?) -> URL { customFolder ?? defaultFolder(documentURL: documentURL) }

    /// A fresh run folder, e.g. `<folder>/aspirin-xtb-20261202-143012`.
    @MainActor static func jobDirectory(name: String, documentURL: URL?) -> URL {
        folder(documentURL: documentURL)
            .appendingPathComponent("\(JobQueue.safeName(name))-xtb-\(JobQueue.stamp())", isDirectory: true)
    }

    /// Delete the `.log` files of a finished run (xtbopt.log, xtbsiman.log…); the main output `xtb.out`,
    /// the optimized geometry and everything else stay. Returns the names removed.
    @discardableResult
    static func removeLogs(in dir: URL) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        var removed: [String] = []
        for n in names where n.lowercased().hasSuffix(".log") {
            if (try? fm.removeItem(at: dir.appendingPathComponent(n))) != nil { removed.append(n) }
        }
        return removed.sorted()
    }
}
