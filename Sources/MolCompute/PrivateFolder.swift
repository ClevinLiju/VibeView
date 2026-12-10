import Foundation

/// A folder only this user can open (0700). The agent socket lives in one: AGENTS.md promises a 0600 socket inside
/// a 0700 folder, and ~/Library/Application Support/VibeView is often created earlier (0755) by other parts of the app.
public enum PrivateFolder {
    /// Creates `url` (and missing parents) as 0700, or tightens it to 0700 if it is already there.
    public static func ensure(_ url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}
