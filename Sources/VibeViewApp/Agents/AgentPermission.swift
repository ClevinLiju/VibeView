import Foundation
import AppKit
import MolCommand
import enum MolCompute.PrivateFolder

/// What AI agents may do (Settings ▸ AI Agents ▸ Agents can).
enum AgentPermission: String, CaseIterable {
    /// Look, open and build, but not write files, start calculations or close windows.
    case safe
    /// The same, and the user is asked about each command beyond it.
    case ask
    case full

    /// For `vibeview_status`.
    var summary: String {
        switch self {
        case .safe: "view & build (no saving files, exports, calculations, auto-optimise, folder listings or closing windows)"
        case .ask: "ask me (saving, exports, calculations, online lookups, folder listings and closing need the user's OK each time; the reply waits for it)"
        case .full: "full control"
        }
    }
}

/// When Full control goes back to View & build.
enum FullControlEnd: String, CaseIterable {
    case quit, hour, never
    var title: String {
        switch self {
        case .quit: "When VibeView quits"
        case .hour: "After an hour"
        case .never: "Never"
        }
    }
}

extension AgentSettings {
    static let endKey = "vibeview.agents.fullEnds"
    static let untilKey = "vibeview.agents.fullUntil"

    /// The level in force. An hour of Full control that has run out ends here.
    static var permission: AgentPermission {
        let d = UserDefaults.standard
        let p = d.string(forKey: permissionKey).flatMap(AgentPermission.init) ?? .safe
        if p == .full, fullEnd == .hour, Date().timeIntervalSince1970 >= d.double(forKey: untilKey) {
            d.set(AgentPermission.safe.rawValue, forKey: permissionKey)
            return .safe
        }
        return p
    }

    /// Nothing stored: chosen before Full control could end, so it doesn't.
    static var fullEnd: FullControlEnd {
        get { UserDefaults.standard.string(forKey: endKey).flatMap(FullControlEnd.init) ?? .never }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: endKey)
            if newValue == .hour { UserDefaults.standard.set(Date().timeIntervalSince1970 + 3600, forKey: untilKey) }
        }
    }

    static func choose(_ p: AgentPermission) {
        if p == .full { fullEnd = .quit }
        UserDefaults.standard.set(p.rawValue, forKey: permissionKey)
    }

    /// At launch and on quitting: Full control given until VibeView quits is over (also after a crash).
    static func endSession() {
        if permission == .full, fullEnd == .quit { UserDefaults.standard.set(AgentPermission.safe.rawValue, forKey: permissionKey) }
    }

    /// When Full control ends, in words for the user and for agents (nil when it isn't on).
    static var fullEndText: String? {
        guard permission == .full else { return nil }
        switch fullEnd {
        case .quit: return "when VibeView quits"
        case .never: return "never"
        case .hour:
            return "at " + Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: untilKey)).formatted(date: .omitted, time: .shortened)
        }
    }
}

/// The question shown for a command beyond View & build in Ask me mode. Don't Allow is the default button, so typing in the
/// window when the question comes up can't allow it.
@MainActor
final class AgentQuestion {
    enum Answer { case allowed, refused, unanswered }
    private var alert: NSAlert?
    private var done: ((Answer) -> Void)?

    init(command: String, reason: String, in window: NSWindow?, done: @escaping (Answer) -> Void) {
        self.done = done
        guard let window else { finish(.unanswered); return }
        let a = NSAlert()
        a.messageText = "Allow an AI agent to run this command?"
        a.informativeText = "\(command.count > 600 ? String(command.prefix(600)) + "…" : command)\n\nIt \(reason)."
        a.addButton(withTitle: "Don’t Allow").keyEquivalent = "\r"
        a.addButton(withTitle: "Allow").keyEquivalent = ""
        alert = a
        NSApp.requestUserAttention(.informationalRequest)
        a.beginSheetModal(for: window) { [weak self] r in
            MainActor.assumeIsolated { self?.finish(r == .alertSecondButtonReturn ? .allowed : .refused) }
        }
    }

    /// The agent stopped waiting: takes the question away.
    func withdraw() {
        guard done != nil else { return }
        let sheet = alert?.window
        finish(.unanswered)
        if let sheet, let parent = sheet.sheetParent { parent.endSheet(sheet, returnCode: .cancel) }
    }

    private func finish(_ a: Answer) {
        let d = done
        done = nil; alert = nil
        d?(a)
    }
}

/// What agents asked for and whether it was done, one line each: ~/Library/Logs/VibeView/agents.log (this user only; the
/// last megabyte or two).
enum AgentLog {
    static var url: URL {
        if let d = ProcessInfo.processInfo.environment["VIBEVIEW_AGENT_LOG_DIR"], !d.isEmpty { return URL(fileURLWithPath: d).appendingPathComponent("agents.log") }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/\(AppInfo.name)/agents.log")
    }
    private static let queue = DispatchQueue(label: "vibeview.agentlog")

    static func write(_ request: String, _ outcome: String) {
        let clean = { (s: String) in String(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }.prefix(1000)) }
        let line = "\(Date().ISO8601Format())  \(clean(request))  →  \(clean(outcome))\n"
        queue.async {
            let fm = FileManager.default, u = url
            try? PrivateFolder.ensure(u.deletingLastPathComponent())
            if let size = (try? fm.attributesOfItem(atPath: u.path))?[.size] as? Int, size > 1 << 20 {
                let old = u.appendingPathExtension("old")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: u, to: old)
            }
            if !fm.fileExists(atPath: u.path) { fm.createFile(atPath: u.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
            guard let h = try? FileHandle(forWritingTo: u) else { return }
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
        }
    }
}
