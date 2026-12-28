import Foundation

/// Settings ▸ General ▸ Never go online. Every request VibeView makes itself (database lookups, structure names, the
/// update check) goes through `URLSession.portableData`, which refuses while this is on, whoever asks. Pages the user
/// opens in the browser are not affected.
public enum OnlineAccess {
    public static let neverKey = "vibeview.neverGoOnline"
    public static var isOff: Bool { UserDefaults.standard.bool(forKey: neverKey) }
    static func check() throws { if isOff { throw ComputeError.onlineAccessOff } }
}
