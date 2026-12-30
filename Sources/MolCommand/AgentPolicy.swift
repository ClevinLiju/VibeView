import Foundation
import MolIO
#if os(Windows)
import WinSDK
#endif

/// What AI agents may run through the agent pipe in View & Build mode (Edit ▸ AI Agents ▸ Agents can; Full control
/// allows everything). Names go through the registry, so aliases and unique prefixes are caught too. On Windows the
/// main process asks the engine for this (`command.agentRefusal`, windows/main/agent-server.js) before a request
/// reaches the window.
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

    /// The file a path names once "." and ".." are worked out: a.svg for "a.svg/." and "a.svg/x/..". Text only: looking at
    /// the disk could already reach another computer.
    static func fileName(_ path: String) -> String {
        var parts: [Substring] = []
        for p in path.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            if p == ".." { _ = parts.popLast(); continue }
            var name = p
            while let last = name.last, last == "." || last == " " { name.removeLast() }   // Windows drops them as well
            if !name.isEmpty { parts.append(name) }
        }
        return parts.last.map(String.init) ?? ""
    }

    /// The first path on another computer in `line`, or nil. Opening one signs in there with the user's account, so agents need the
    /// user's yes for it. Read by the parser that runs the line: it knows more kinds of white space than JavaScript does.
    public static func networkPath(_ line: String) -> String? {
        guard let cmds = try? CommandTokenizer.parse(line) else { return nil }
        for word in cmds.flatMap({ [$0.name] + $0.arguments }) {
            if ReferencedPath.networkHost(word) != nil { return word }
            if let p = ReferencedPath.networkPaths(in: word).first { return p }
        }
        return nil
    }

    /// Why `line` isn't allowed in View & Build mode, or nil when it is. Lines that don't parse are left to the executor.
    public static func viewAndBuildRefusal(_ line: String, registry: CommandRegistry) -> String? {
        guard let cmds = try? CommandTokenizer.parse(line) else { return nil }
        for c in cmds {
            let name = registry.lookup(c.name)?.name ?? c.name.lowercased()
            var reason = refused[name]
            switch name {
            case "draw":
                // As the command reads it: numbers and mono are flags, the first other word is the file (or a mode or SMILES).
                if let file = c.arguments.first(where: { $0 != "numbers" && $0 != "mono" }),
                   drawingExtensions.contains((fileName(file) as NSString).pathExtension.lowercased()) { reason = "writes files" }
            case "open":
                if c.arguments.contains(where: CommandPaths.hasWildcard) { reason = "lists folders" }
            case "cube":
                if ["save", "write"].contains(c.arguments.first?.lowercased()) { reason = "writes files" }
            case "orbital":
                // 'orbital path' runs xtb, ORCA or Gaussian at every frame.
                if c.arguments.first?.lowercased() == "path", c.arguments.dropFirst().first?.lowercased() != "off" {
                    reason = "starts calculations"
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
                return "'\(c.raw)' \(reason), which agents can't do in View & Build mode. "
                    + "The user can allow it in VibeView: Edit > AI Agents… > Agents can: Full control."
            }
        }
        return nil
    }
}

/// Where AI agents may write, in every mode: not under names Windows runs (the Save dialog's list, windows/main/main.js),
/// not into the Start menu (Startup runs what is there at sign-in), and not into VibeView's own folders.
public enum AgentFilePolicy {
    static let blockedExtensions: Set<String> = [
        "exe", "dll", "sys", "drv", "bat", "cmd", "ps1", "psm1", "psd1", "vbs", "vbe", "js", "jse", "wsf", "wsh", "msc", "msi", "msp",
        "scr", "cpl", "pif", "lnk", "url", "hta", "reg", "inf", "jar", "application", "appref-ms", "gadget", "scf",
    ]

    /// Why an agent may not write `url`, or nil when it may. `ownFolders`: VibeView's program and settings folders.
    public static func refusal(_ url: URL, ownFolders: [URL] = []) -> String? {
        let name = url.lastPathComponent
        // Windows drops dots and spaces at the end of a name, and what follows a colon names a stream of the file.
        let bare = String(name.reversed().drop { $0 == "." || $0 == " " }.reversed())
        if bare != name || name.contains(":") || blockedExtensions.contains((bare as NSString).pathExtension.lowercased()) {
            return "agents can't write files named '\(name)'"
        }
        let target = realPath(url)
        if ["/start menu/", "/appdata/roaming/vibeview/", "/appdata/local/programs/vibeview/"].contains(where: target.contains) {
            return "agents can't write into \(url.deletingLastPathComponent().path)"
        }
        for f in ownFolders where target.hasPrefix(realPath(f) + "/") { return "agents can't write into VibeView's own folder" }
        return nil
    }

    /// The path in lower case with "/" between the parts, links and short names (PROGRA~1) resolved as far as it exists.
    static func realPath(_ url: URL) -> String {
        #if os(Windows)
        var existing = CommandPaths.collapsed(url), rest: [String] = []
        let top = existing.path.hasPrefix("//") ? 3 : 1   // ["/", server, share]
        #else
        var existing = url.standardizedFileURL, rest: [String] = []
        let top = 1
        #endif
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > top {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var p = existing.resolvingSymlinksInPath().path
        #if os(Windows)
        let native = existing.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? p
        native.withCString(encodedAs: UTF16.self) { w in
            let h = CreateFileW(w, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                                DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
            guard let h, h != INVALID_HANDLE_VALUE else { return }
            defer { CloseHandle(h) }
            var buf = [WCHAR](repeating: 0, count: 32768)
            let n = GetFinalPathNameByHandleW(h, &buf, DWORD(buf.count), 0)
            if n > 0, Int(n) < buf.count { p = String(decoding: buf[..<Int(n)], as: UTF16.self) }
        }
        #endif
        p = p.replacingOccurrences(of: "\\", with: "/")
        if p.hasPrefix("//?/") { p.removeFirst(4) }
        while p.hasSuffix("/") { p.removeLast() }
        // \\this-pc\C$\Users is C:\Users. (Taken for any computer: its names and addresses are too many to know.)
        return ([p] + rest).joined(separator: "/").lowercased()
            .replacingOccurrences(of: #"^(unc/|//?)[^/]+/([a-z])\$(?=/|$)"#, with: "$2:", options: .regularExpression)
    }
}
