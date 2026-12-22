import Foundation

/// Which ORCA is installed: `orca --version` prints the banner with "Program Version 7.0.0  -  RELEASE  -" and exits.
/// Calculation Setup uses it to offer options only newer ORCAs understand (IEF-PCM through MOIST and SURFF need ORCA 7).
public enum OrcaVersion {
    /// "7.0.0" from an ORCA banner or output ("Program Version 7.0.0  -  RELEASE   -").
    public static func parse(_ text: String) -> String? {
        guard let r = text.range(of: "Program Version ") else { return nil }
        let v = text[r.upperBound...].drop(while: { $0 == " " }).prefix(while: { $0.isNumber || $0 == "." })
        return v.first?.isNumber == true ? String(v) : nil
    }

    /// Major version number: 7 for "7.0.0".
    public static func major(_ version: String) -> Int? {
        Int(version.prefix(while: { $0.isNumber }))
    }

    /// Version from an install folder name such as orca_7_0_0 (ORCA's own naming; the Windows archives add a suffix,
    /// orca_6_1_0_win64_msmpi, and some installers use ORCA_6.1.0), the fallback when the executable can't be run.
    public static func fromFolderName(_ orca: URL) -> String? {
        let name = orca.resolvingSymlinksInPath().deletingLastPathComponent().lastPathComponent.lowercased()
        guard name.hasPrefix("orca_") || name.hasPrefix("orca-") || name.hasPrefix("orca ") else { return nil }
        let parts = name.dropFirst(5).split(whereSeparator: { $0 == "_" || $0 == "." })
        let numbers = parts.prefix(while: { !$0.isEmpty && $0.allSatisfy(\.isNumber) })
        return numbers.isEmpty ? nil : numbers.joined(separator: ".")
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        private var entries: [String: (modified: Date?, version: String?)] = [:]
        /// Synchronous, so the lock is never held across an await.
        func hit(_ path: String, modified: Date?) -> String?? {
            lock.withLock { entries[path].flatMap { $0.modified == modified ? Optional($0.version) : nil } }
        }
        func store(_ path: String, modified: Date?, version: String?) { lock.withLock { entries[path] = (modified, version) } }
    }
    private static let cache = Cache()

    /// Version of the ORCA at `orca`: runs `orca --version` (about 0.05 s), else reads the folder name.
    /// Cached per path and modification date, so a reinstall in place is noticed.
    public static func detect(orca: URL, timeout: TimeInterval = 10) async -> String? {
        let path = orca.resolvingSymlinksInPath().path
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
        if let hit = cache.hit(path, modified: modified) { return hit }
        var version: String?
        if let r = try? await ProgramRunner.run(executable: orca, arguments: ["--version"],
                                                workingDirectory: FileManager.default.temporaryDirectory,
                                                timeout: timeout, throwOnFailure: false) {
            version = parse(r.stdout) ?? parse(r.stderr)
        }
        version = version ?? fromFolderName(orca)
        if Task.isCancelled { return version }   // the program was stopped, not asked: nothing to remember
        cache.store(path, modified: modified, version: version)
        return version
    }
}
