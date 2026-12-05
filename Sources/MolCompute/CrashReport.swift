import Foundation

/// A macOS crash report (`~/Library/Logs/DiagnosticReports/<App>-<date>.ips`) reduced to what a bug report needs:
/// version, macOS, the exception and the crashing thread's call stack. Used to offer "Report on GitHub" after
/// VibeView quits unexpectedly. Nothing is sent anywhere by this type: it builds a link the user opens and reviews.
/// Windows: the Electron front end does its own crash detection and reporting (windows/main/crash-report.js, same
/// issue layout); this type is shared with macOS and covered by the compute.crash checks.
public struct CrashReport: Sendable, Equatable {
    public struct Frame: Sendable, Equatable {
        public var image: String
        public var symbol: String?
        public var file: String?
        public var line: Int?
        public var offset: Int?
        /// "AtomSection.body.getter (InspectorView.swift:92)" or "VibeView + 0x65f8c0".
        public var text: String {
            if let symbol {
                let loc = file.map { f in " (\(f)\(line.map { ":\($0)" } ?? ""))" } ?? ""
                return image == "VibeView" ? symbol + loc : "\(symbol)\(loc) [\(image)]"
            }
            return "\(image) + 0x\(String(offset ?? 0, radix: 16))"
        }
    }

    public var url: URL?
    public var appName: String
    public var appVersion: String
    public var osVersion: String
    public var date: Date?
    public var exception: String
    /// Fatal-error text the runtime left in the report ("Index out of range"), when present.
    public var message: String?
    public var frames: [Frame]

    /// The frames worth reading: runtime/assertion frames at the top are skipped up to the first frame in the app.
    public var relevantFrames: [Frame] {
        guard let k = frames.firstIndex(where: { $0.image == appName && $0.symbol.map { !$0.contains("assertionFailure") } ?? true }) else {
            return Array(frames.prefix(25))
        }
        return Array(frames[max(0, k - 2)...].prefix(25))
    }

    /// One line for an issue title: "Crash in AtomSection.body.getter (InspectorView.swift:92)".
    public var headline: String {
        if let f = relevantFrames.first(where: { $0.image == appName && $0.symbol != nil }) { return "Crash in " + f.text }
        return "Crash (\(exception))"
    }

    // MARK: Reading

    /// Parses an `.ips` file: a JSON header line, then the JSON report.
    public static func parse(_ text: String, url: URL? = nil) -> CrashReport? {
        guard let nl = text.firstIndex(of: "\n"),
              let header = try? JSONSerialization.jsonObject(with: Data(text[..<nl].utf8)) as? [String: Any],
              let body = try? JSONSerialization.jsonObject(with: Data(text[text.index(after: nl)...].utf8)) as? [String: Any]
        else { return nil }
        let name = (header["app_name"] as? String) ?? (body["procName"] as? String) ?? "?"
        var version = (header["app_version"] as? String) ?? ""
        if let b = header["build_version"] as? String, !b.isEmpty, b != version { version += version.isEmpty ? b : " (\(b))" }
        let os = (header["os_version"] as? String) ?? "?"
        var date: Date?
        if let ts = header["timestamp"] as? String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd HH:mm:ss.SS Z"
            date = f.date(from: ts)
        }
        var exception = "unknown"
        if let e = body["exception"] as? [String: Any] {
            exception = [e["type"] as? String, e["signal"] as? String].compactMap { $0 }.joined(separator: " / ")
        }
        var message: String?
        if let asi = body["asi"] as? [String: [String]] {
            message = asi.values.flatMap { $0 }.first { !$0.isEmpty }
        }
        let images = (body["usedImages"] as? [[String: Any]]) ?? []
        let threads = (body["threads"] as? [[String: Any]]) ?? []
        let faulting = body["faultingThread"] as? Int
        let thread = threads.first { ($0["triggered"] as? Bool) == true } ?? faulting.flatMap { threads.indices.contains($0) ? threads[$0] : nil }
        let frames: [Frame] = ((thread?["frames"] as? [[String: Any]]) ?? []).map { f in
            let i = f["imageIndex"] as? Int
            let image = i.flatMap { images.indices.contains($0) ? images[$0]["name"] as? String : nil } ?? "?"
            return Frame(image: image, symbol: f["symbol"] as? String, file: f["sourceFile"] as? String,
                         line: f["sourceLine"] as? Int, offset: f["imageOffset"] as? Int)
        }
        return CrashReport(url: url, appName: name, appVersion: version, osVersion: os, date: date,
                           exception: exception, message: message, frames: frames)
    }

    /// The newest crash report of `app` written after `since`, from `directory` (default: the user's
    /// DiagnosticReports folder).
    public static func latest(app: String = "VibeView", since: Date, in directory: URL? = nil) -> CrashReport? {
        let dir = directory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        let candidates = items.filter { $0.pathExtension == "ips" && $0.lastPathComponent.hasPrefix(app + "-") }
            .compactMap { u -> (URL, Date)? in
                guard let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d > since else { return nil }
                return (u, d)
            }
            .sorted { $0.1 > $1.1 }
        for (u, _) in candidates {
            guard let t = try? String(contentsOf: u, encoding: .utf8), let r = parse(t, url: u), r.appName == app else { continue }
            return r
        }
        return nil
    }

    // MARK: Reporting

    /// Markdown for the issue body: what the user was doing (to fill in), version, macOS, exception and stack.
    public func issueBody(maxFrames: Int = 25) -> String {
        var s = "**What were you doing when VibeView quit?**\n\n<!-- e.g. opened a .mol file, pressed Undo three times… -->\n\n"
        s += "**Details**\n\n"
        s += "- VibeView: \(appVersion.isEmpty ? "development build" : appVersion)\n"
        s += "- macOS: \(osVersion)\n"
        if let date { s += "- When: \(ISO8601DateFormatter().string(from: date))\n" }
        s += "- Exception: \(exception)\n"
        if let message { s += "- Message: \(Self.redacted(message))\n" }
        s += "\n**Crashing thread**\n\n```\n"
        for (k, f) in relevantFrames.prefix(maxFrames).enumerated() { s += "\(k)  \(f.text)\n" }
        s += "```\n\n<!-- The full crash report is on your clipboard: paste it below if you're happy to share it. -->\n"
        return s
    }

    /// A GitHub "new issue" link with the title, body and `crash` label filled in. The body is shortened to keep
    /// the link under `maxLength` characters (browsers and GitHub reject very long URLs).
    public func issueURL(repository: String, maxLength: Int = 7500) -> URL? {
        var frames = 25
        while frames >= 3 {
            if let u = Self.newIssueURL(repository: repository, title: headline, body: issueBody(maxFrames: frames), labels: ["crash"]),
               u.absoluteString.count <= maxLength { return u }
            frames -= 4
        }
        return Self.newIssueURL(repository: repository, title: headline, body: issueBody(maxFrames: 3), labels: ["crash"])
    }

    public static func newIssueURL(repository: String, title: String, body: String, labels: [String] = []) -> URL? {
        var c = URLComponents(string: "https://github.com/\(repository)/issues/new")
        var q = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: body)]
        if !labels.isEmpty { q.append(URLQueryItem(name: "labels", value: labels.joined(separator: ","))) }
        c?.queryItems = q
        // URLComponents leaves "+" and "&" inside values as they are; GitHub would read "+" as a space.
        let q2 = c?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        c?.percentEncodedQuery = q2
        return c?.url
    }

    /// The full report with the home folder replaced by "~" (for the clipboard).
    /// Windows: the profile folder in either slash style and any letter case ("C:\Users\name", "c:/users/name"),
    /// and "\Users\name\" elsewhere, become "~" and "\Users\USER\".
    public static func redacted(_ text: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let user = NSUserName()
        #if os(Windows)
        var t = text
        var homes = Set<String>()
        for h in [home, String(home.drop(while: { $0 == "/" }))] where h.count > 3 {
            homes.insert(h.replacingOccurrences(of: "\\", with: "/"))
            homes.insert(h.replacingOccurrences(of: "/", with: "\\"))
        }
        if let env = ProcessInfo.processInfo.environment["USERPROFILE"], env.count > 3 {
            homes.insert(env); homes.insert(env.replacingOccurrences(of: "\\", with: "/"))
        }
        for h in homes.sorted(by: { $0.count > $1.count }) { t = t.replacingOccurrences(of: h, with: "~", options: .caseInsensitive) }
        if user.count > 2 {
            for sep in ["\\", "/"] {
                t = t.replacingOccurrences(of: "\(sep)Users\(sep)\(user)\(sep)", with: "\(sep)Users\(sep)USER\(sep)", options: .caseInsensitive)
            }
        }
        return t
        #else
        var t = text.replacingOccurrences(of: home, with: "~")
        if user.count > 2 { t = t.replacingOccurrences(of: "/Users/\(user)/", with: "/Users/USER/") }
        return t
        #endif
    }
}
