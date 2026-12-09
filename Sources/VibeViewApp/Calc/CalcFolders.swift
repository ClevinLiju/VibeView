import Foundation

/// Where calculations are written (Settings ▸ Calculations): one root for every program, `~/calcs/vibeview` unless
/// changed. Folder and file names VibeView makes use "_" instead of spaces, so the paths are safe in shells and job scripts.
enum CalcFolders {
    static let rootKey = "vibeview.calcFolder"            // "" = default
    static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("calcs/vibeview", isDirectory: true)
    }
    static var root: URL {
        guard let p = UserDefaults.standard.string(forKey: rootKey), !p.isEmpty else { return defaultRoot }
        return URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true)
    }
    /// "~/calcs/vibeview" for display.
    static func display(_ u: URL) -> String { u.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
}
