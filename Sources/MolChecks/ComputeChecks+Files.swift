import Foundation
import MolCompute

// The agent socket's folder (~/Library/Application Support/VibeView) must be private (0700) even when something else
// created it first with the usual 0755, as AGENTS.md promises.
extension Checks {
    static let computeFiles: [Check] = [
        Check("compute.privateFolder") {
            let fm = FileManager.default
            let base = fm.temporaryDirectory.appendingPathComponent("vibeview-private-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: base) }
            func mode(_ u: URL) throws -> Int { (try fm.attributesOfItem(atPath: u.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
            // Already there, readable by everyone: tightened.
            let existing = base.appendingPathComponent("existing")
            try fm.createDirectory(at: existing, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            try PrivateFolder.ensure(existing)
            try expect(try mode(existing) == 0o700, String(format: "existing folder %o", try mode(existing)))
            // Missing: created private.
            let fresh = base.appendingPathComponent("a/b")
            try PrivateFolder.ensure(fresh)
            try expect(try mode(fresh) == 0o700, String(format: "new folder %o", try mode(fresh)))
        },
    ]
}
