import Foundation
@testable import MolCompute

// Update check (VibeView ▸ Check for Updates…): version comparison and GitHub's release JSON. Offline.
extension Checks {
    static let computeUpdate: [Check] = [
        Check("compute.update.versionOrder", updateVersionOrder),
        Check("compute.update.parseRelease", updateParseRelease),
    ]

    private static func updateVersionOrder() throws {
        try expect(UpdateCheck.components("v0.6.10-beta") == [0, 6, 10])
        try expect(UpdateCheck.isNewer("0.6.10", than: "0.6.9"), "numeric, not alphabetical")
        try expect(UpdateCheck.isNewer("v0.7", than: "0.6.9") && UpdateCheck.isNewer("1.0.0", than: "0.9.99"))
        try expect(!UpdateCheck.isNewer("0.6.7", than: "0.6.7") && !UpdateCheck.isNewer("0.6", than: "0.6.0"), "equal is not newer")
        try expect(!UpdateCheck.isNewer("0.6.6", than: "0.6.7") && !UpdateCheck.isNewer("", than: "0.6.7") && !UpdateCheck.isNewer("0.7", than: "development build"))
    }

    private static func updateParseRelease() throws {
        let json = #"""
        {"tag_name":"v0.6.8","html_url":"https://github.com/ClevinLiju/VibeView/releases/tag/v0.6.8","draft":false,"prerelease":false,
         "published_at":"2026-12-06T12:00:00Z","body":"## What's new\r\n\r\n- **Update check**\r\n- deMon files\r\n<!-- hidden -->",
         "assets":[{"name":"checksums.txt","browser_download_url":"https://example.com/c.txt"},
                   {"name":"VibeView-0.6.8.dmg","browser_download_url":"https://github.com/ClevinLiju/VibeView/releases/download/v0.6.8/VibeView-0.6.8.dmg"}]}
        """#
        guard let r = UpdateCheck.parse(Data(json.utf8)) else { throw CheckFailure(description: "not parsed") }
        try expect(r.version == "0.6.8" && r.tag == "v0.6.8" && r.published != nil)
        try expect(r.dmgURL?.lastPathComponent == "VibeView-0.6.8.dmg", "\(String(describing: r.dmgURL))")
        let s = UpdateCheck.summary(r.notes)
        try expect(s == "What's new\n- Update check\n- deMon files", "summary: \(s)")
        // Drafts, pre-releases and junk are not offered.
        try expect(UpdateCheck.parse(Data(json.replacingOccurrences(of: #""prerelease":false"#, with: #""prerelease":true"#).utf8)) == nil)
        try expect(UpdateCheck.parse(Data(json.replacingOccurrences(of: #""draft":false"#, with: #""draft":true"#).utf8)) == nil)
        try expect(UpdateCheck.parse(Data("{}".utf8)) == nil && UpdateCheck.parse(Data("not json".utf8)) == nil)
    }
}
