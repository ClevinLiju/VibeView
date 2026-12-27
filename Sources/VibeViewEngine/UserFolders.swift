import Foundation

/// The user's own folders, as far as the engine writes there unasked: calculations, My Fragments, downloaded structures,
/// and the console's first working directory.
enum UserFolders {
    /// Set by the self-test, before its first request: a scratch folder that stands in for the home and data folders.
    nonisolated(unsafe) static var sandbox: URL?

    /// VibeView's own folders, where AI agents may not write: the program (the engine is in resources\engine) and %APPDATA%\VibeView.
    static var own: [URL] {
        var program = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
        let up = program.deletingLastPathComponent()
        if up.lastPathComponent.lowercased() == "resources" { program = up.deletingLastPathComponent() }
        let data = ProcessInfo.processInfo.environment["APPDATA"].map { URL(fileURLWithPath: $0).appendingPathComponent("VibeView", isDirectory: true) }
        return [program] + (data.map { [$0] } ?? [])
    }

    static var home: URL { sandbox?.appendingPathComponent("Home", isDirectory: true) ?? FileManager.default.homeDirectoryForCurrentUser }
}

extension Params {
    /// Parameters that name files or folders, and console lines, which can.
    private static let pathKeys: Set<String> = ["path", "paths", "directory", "folder", "destination", "fileName", "inputFile", "baseName", "name", "root", "line"]

    /// A path can't hold a NUL character, and Foundation ends the program when it meets one.
    func checkPaths() throws {
        for (k, v) in raw where Self.pathKeys.contains(k) {
            let texts = v.stringValue.map { [$0] } ?? v.arrayValue?.compactMap(\.stringValue) ?? []
            if texts.contains(where: { $0.unicodeScalars.contains("\0") }) { throw RPCError.badRequest("'\(k)' contains a NUL character") }
        }
    }
}
