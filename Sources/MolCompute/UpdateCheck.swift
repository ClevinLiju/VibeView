import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A published release of an app on GitHub (one entry of `/repos/<owner>/<repo>/releases`).
public struct ReleaseInfo: Sendable, Equatable {
    /// "0.6.8" (the tag without a leading "v").
    public var version: String
    public var tag: String
    public var pageURL: URL
    /// The disk image to download, when the release has one.
    public var dmgURL: URL?
    /// Release notes (Markdown).
    public var notes: String
    public var published: Date?
}

/// Checks GitHub for a newer release. Sends nothing about the user or the Mac: one anonymous GET of the public
/// release list with a generic User-Agent (GitHub requires one).
public enum UpdateCheck {
    /// Numeric components of a version ("v0.6.10-beta" → [0, 6, 10]).
    public static func components(_ v: String) -> [Int] {
        var s = v.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        let core = s.prefix { $0.isNumber || $0 == "." }
        return core.split(separator: ".").compactMap { Int($0) }
    }

    /// True when `candidate` is a later version than `current` (0.6.10 > 0.6.9; missing parts count as 0).
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = components(candidate), b = components(current)
        guard !a.isEmpty, !b.isEmpty else { return false }
        for k in 0..<max(a.count, b.count) {
            let x = k < a.count ? a[k] : 0, y = k < b.count ? b[k] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Reads GitHub's JSON for one release. Drafts and pre-releases are ignored (nil).
    public static func parse(_ data: Data) -> ReleaseInfo? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parse(object: o)
    }

    static func parse(object o: [String: Any]) -> ReleaseInfo? {
        // Only web links are opened from the release (the Download button hands the URL to the browser).
        func https(_ s: Any?) -> URL? { (s as? String).flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil } }
        guard let tag = o["tag_name"] as? String, !tag.isEmpty, let page = https(o["html_url"]) else { return nil }
        if (o["draft"] as? Bool) == true || (o["prerelease"] as? Bool) == true { return nil }
        let assets = (o["assets"] as? [[String: Any]]) ?? []
        let dmg = assets.first { (($0["name"] as? String) ?? "").lowercased().hasSuffix(".dmg") }
        let dmgURL = https(dmg?["browser_download_url"])
        var published: Date?
        if let p = o["published_at"] as? String { published = ISO8601DateFormatter().date(from: p) }
        let version = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        return ReleaseInfo(version: version, tag: tag, pageURL: page, dmgURL: dmgURL,
                           notes: (o["body"] as? String) ?? "", published: published)
    }

    /// The release to offer from GitHub's release list: the highest version tagged `v<number>…`, skipping drafts and
    /// pre-releases. The repository also holds the Windows releases (tagged `windows-v…`), and GitHub's "latest" is
    /// simply the newest release, so it can be a Windows one.
    public static func parseList(_ data: Data) -> ReleaseInfo? {
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var best: ReleaseInfo?
        for o in items {
            guard let r = parse(object: o), isMacTag(r.tag) else { continue }
            if let b = best, !isNewer(r.version, than: b.version) { continue }
            best = r
        }
        return best
    }

    /// `v0.7.1` or `0.7.1`, not `windows-v0.7.1`.
    static func isMacTag(_ tag: String) -> Bool {
        var s = Substring(tag)
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        return s.first?.isNumber == true
    }

    /// The newest Mac release of `repository` ("owner/name"), nil when there is none.
    public static func latest(repository: String, timeout: TimeInterval = 10, session: URLSession = .shared) async throws -> ReleaseInfo? {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=30") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("VibeView-update-check", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await session.portableData(for: req)
            if let h = resp as? HTTPURLResponse {
                if h.statusCode == 404 { return nil }
                if h.statusCode != 200 { throw ComputeError.httpStatus(h.statusCode) }
            }
            return parseList(data)
        } catch let e as ComputeError { throw e
        } catch let e as URLError {
            switch e.code {
            case .timedOut: throw ComputeError.timeout
            case .cancelled: throw ComputeError.cancelled
            default: throw ComputeError.offline
            }
        }
    }

    /// The first few lines of release notes, plain enough for an alert.
    public static func summary(_ notes: String, maxLines: Int = 6, maxLength: Int = 500) -> String {
        let lines = notes.replacingOccurrences(of: "\r", with: "").split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("<!--") }
            .map { l -> String in
                var t = l
                while t.hasPrefix("#") { t.removeFirst() }
                return t.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            }
        var out = lines.prefix(maxLines).joined(separator: "\n")
        if out.count > maxLength { out = String(out.prefix(maxLength)) + "…" }
        else if lines.count > maxLines { out += "\n…" }
        return out
    }
}
