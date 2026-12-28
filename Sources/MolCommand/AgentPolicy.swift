import Foundation

/// What AI agents may run through the MCP socket in View & build mode (Settings ▸ AI Agents ▸ Agents can). Ask me asks the
/// user about the rest; Full control allows everything. Names go through the registry, so aliases and unique prefixes are caught too.
public enum AgentCommandPolicy {
    /// Commands refused outright, with what they do.
    static let refused: [String: String] = [
        "save": "writes files", "export": "writes files", "convert": "writes files",
        "xtb": "starts a calculation", "close": "closes windows", "ls": "lists folders",
        "name": "sends the structure to PubChem",
        // There is no such command: clusters are out of reach of agents. Refused by name should one ever be added.
        "cluster": "sends jobs to a computing cluster",
    ]
    /// The 2D files `draw` writes (draw, draw flat|edit|tilt and draw 'SMILES' only drive the 2D panel).
    static let drawingExtensions: Set<String> = ["svg", "png", "pdf", "cdxml", "mol"]

    public struct Restriction: Sendable, Equatable { public var command: String; public var reason: String }

    /// Why `line` isn't allowed in View & build mode, or nil when it is.
    public static func viewAndBuildRefusal(_ line: String, registry: CommandRegistry) -> String? { restriction(line, registry: registry).map(refusal) }

    public static func refusal(_ r: Restriction) -> String {
        "'\(r.command)' \(r.reason), which agents can't do in View & build mode. "
            + "The user can allow it in VibeView ▸ Settings ▸ AI Agents ▸ Agents can: Ask me or Full control."
    }

    /// The first command of `line` beyond View & build and what it does. Lines that don't parse are left to the executor.
    public static func restriction(_ line: String, registry: CommandRegistry) -> Restriction? {
        guard let cmds = try? CommandTokenizer.parse(line) else { return nil }
        for c in cmds {
            let name = registry.lookup(c.name)?.name ?? c.name.lowercased()
            var reason = refused[name]
            switch name {
            case "draw":
                // As the command reads it: numbers and mono are flags, the first other word is the file (or a mode or SMILES).
                if let file = c.arguments.first(where: { $0 != "numbers" && $0 != "mono" }),
                   drawingExtensions.contains((file as NSString).pathExtension.lowercased()) { reason = "writes files" }
            case "open":
                if c.arguments.contains(where: CommandPaths.hasWildcard) { reason = "lists folders" }
            case "orbital":
                // 'orbital path' runs xtb at every frame.
                if c.arguments.first?.lowercased() == "path", c.arguments.dropFirst().first?.lowercased() != "off" {
                    reason = "starts xtb calculations"
                }
            case "autoopt":
                // Turning it off is fine. On runs ORCA (SURFF) after every edit; uff/surff changes the saved force field.
                if !(c.arguments.count == 1 && ["off", "0", "false"].contains(c.arguments[0].lowercased())) {
                    reason = "starts auto-optimise or changes its force field"
                }
            default:
                break
            }
            if let reason {
                return Restriction(command: c.raw, reason: reason)
            }
        }
        return nil
    }
}

/// Where AI agents may write, in every mode: no programs, scripts or shortcuts, and nothing in the folders and settings
/// files that macOS or a shell runs by itself.
public enum AgentFilePolicy {
    static let blockedExtensions: Set<String> = [
        "app", "command", "tool", "terminal", "sh", "bash", "zsh", "csh", "ksh", "fish", "py", "rb", "pl", "js", "scpt", "scptd",
        "applescript", "workflow", "action", "shortcut", "pkg", "mpkg", "dmg", "plist", "mobileconfig", "webloc", "inetloc", "fileloc",
        "dylib", "so", "bundle", "framework", "kext", "prefpane", "saver", "jar",
        "exe", "dll", "bat", "cmd", "ps1", "vbs", "lnk", "url",
    ]

    /// Why an agent may not write `url`, or nil when it may.
    public static func refusal(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let name = url.lastPathComponent
        let leaf = (realPath(url) as NSString).lastPathComponent
        if name.hasPrefix(".") || leaf.hasPrefix(".") || blockedExtensions.contains((leaf as NSString).pathExtension) || blockedExtensions.contains((name as NSString).pathExtension.lowercased()) {
            return "agents can't write files named '\(name)'"
        }
        // Compared in lower case: the usual macOS file systems ignore case. Links are resolved first.
        let target = realPath(url), home = realPath(home)
        let inHome = target.hasPrefix(home + "/") ? String(target.dropFirst(home.count + 1)) : nil
        let folders = inHome?.split(separator: "/").dropLast() ?? []
        // ~/Library (LaunchAgents, VibeView's own settings…) and hidden folders (~/.ssh, ~/.claude…); iCloud Drive is fine.
        let library = folders.first == "library" && !(folders.count > 1 && folders.dropFirst().first == "mobile documents")
        let system = ["/library/", "/system/", "/applications/", "/usr/", "/bin/", "/sbin/", "/etc/", "/private/etc/", "/opt/"].contains { target.hasPrefix($0) }
        if library || system || folders.contains(where: { $0.hasPrefix(".") }) || folders.contains(where: { $0.hasSuffix(".app") }) {
            return "agents can't write into \(url.deletingLastPathComponent().path)"
        }
        return nil
    }

    /// The path in lower case, with links resolved as far as it exists.
    static func realPath(_ url: URL) -> String {
        let fm = FileManager.default
        var existing = url.standardizedFileURL, rest: [String] = [], links = 0
        while existing.pathComponents.count > 1 {
            // A link is followed by hand: its target may not exist yet.
            if links < 32, let to = try? fm.destinationOfSymbolicLink(atPath: existing.path) {
                links += 1
                existing = URL(fileURLWithPath: to, relativeTo: existing.deletingLastPathComponent()).standardizedFileURL
                continue
            }
            if fm.fileExists(atPath: existing.path) { break }
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        return ([existing.resolvingSymlinksInPath().path] + rest).joined(separator: "/").replacingOccurrences(of: "//", with: "/").lowercased()
    }
}
