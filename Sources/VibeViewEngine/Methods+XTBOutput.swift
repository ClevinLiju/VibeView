import Foundation

// xtb output options (port of macOS 0.5.2 XTBOutputOptions.swift): the renderer chooses the output folder (xtb.run
// "directory"; a fresh <name>-xtb-<stamp> folder inside the folder set in xtb Settings) and may ask for the .log
// files to be removed after a successful run (xtb.run "deleteLogs"; job.finished then lists them in "removedLogs").

enum XTBOutput {
    /// Delete the `.log` files of a finished run (xtbopt.log, xtbsiman.log…); the main output `xtb.out`, the
    /// optimized geometry and everything else stay. Returns the names removed, sorted.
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
