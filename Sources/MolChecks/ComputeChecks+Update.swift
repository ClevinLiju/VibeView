import Foundation
@testable import MolCompute

// Update check (VibeView ▸ Check for Updates…): version comparison and GitHub's release JSON. Offline.
extension Checks {
    static let computeUpdate: [Check] = [
        Check("compute.update.versionOrder", updateVersionOrder),
        Check("compute.update.parseRelease", updateParseRelease),
        Check("compute.update.latestMacRelease", updateLatestMacRelease),
    ]

    /// The repository also holds the Windows releases (tags windows-v…). From GitHub's release list (newest first) the
    /// Mac app takes the highest v-tagged version, skipping Windows releases, pre-releases and drafts.
    private static func updateLatestMacRelease() throws {
        func rel(_ tag: String, dmg: Bool = false, pre: Bool = false, draft: Bool = false) -> String {
            let asset = dmg ? #"{"name":"VibeView.dmg","browser_download_url":"https://example.com/\#(tag).dmg"}"# : ""
            return #"{"tag_name":"\#(tag)","html_url":"https://github.com/ClevinLiju/VibeView/releases/tag/\#(tag)","draft":\#(draft),"prerelease":\#(pre),"assets":[\#(asset)]}"#
        }
        func list(_ items: [String]) -> Data { Data(("[" + items.joined(separator: ",") + "]").utf8) }
        let feed = list([rel("windows-v0.7.2"), rel("v0.8.0-beta", dmg: true, pre: true), rel("v0.9.0", dmg: true, draft: true),
                         rel("v0.7.1", dmg: true), rel("windows-v0.7.1"), rel("v0.7.0", dmg: true)])
        guard let r = UpdateCheck.parseList(feed) else { throw CheckFailure(description: "no release picked") }
        try expect(r.tag == "v0.7.1" && r.version == "0.7.1", "picked \(r.tag)")
        try expect(r.dmgURL?.absoluteString == "https://example.com/v0.7.1.dmg", "\(String(describing: r.dmgURL))")
        // The highest version wins whatever GitHub's order.
        try expect(UpdateCheck.parseList(list([rel("v0.6.9", dmg: true), rel("v0.7.1", dmg: true), rel("v0.7.0", dmg: true)]))?.tag == "v0.7.1")
        // Only Windows releases, an empty list or junk: nothing to offer.
        try expect(UpdateCheck.parseList(list([rel("windows-v0.9.0")])) == nil)
        try expect(UpdateCheck.parseList(list([])) == nil && UpdateCheck.parseList(Data("{}".utf8)) == nil)
    }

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
