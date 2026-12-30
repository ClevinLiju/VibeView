import Foundation

/// Paths that a file names (a session's source file, the geometry of an ORCA `* xyzfile`). Opening a path on another
/// computer makes Windows sign in there, so a file from a stranger could send the user's password hash to a server of
/// its choice. Such a path is only followed on the computer the naming file came from, or when the user agrees.
public enum ReferencedPath {
    /// The other computer (or "a device") that `path` leads to; nil for drives, relative paths and WSL.
    public static func networkHost(_ path: String) -> String? {
        var p = path.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "\\")
        func isDrive(_ s: String) -> Bool { let c = Array(s.prefix(2)); return c.count == 2 && c[0].isASCII && c[0].isLetter && c[1] == ":" }
        // \\?\C:\…, \\?\UNC\host\…, \\.\…, \??\…
        for prefix in ["\\\\?\\", "\\\\.\\", "\\??\\"] where p.hasPrefix(prefix) {
            let rest = String(p.dropFirst(prefix.count))
            if isDrive(rest) { return nil }
            guard rest.lowercased().hasPrefix("unc\\") else { return "a device" }
            p = "\\\\" + rest.dropFirst(4)
            break
        }
        guard p.hasPrefix("\\\\") else { return nil }
        let host = p.drop { $0 == "\\" }.prefix { $0 != "\\" }.lowercased()
        if host == "wsl.localhost" || host == "wsl$" {   // Linux files on this computer, unless ".." leads out of them
            return p.split(separator: "\\").contains("..") ? "a device" : nil
        }
        return host.isEmpty ? "a device" : host
    }

    /// Paths on other computers anywhere in a program's input (Gaussian %oldchk and @file, ORCA %moinp, xtb --input…).
    public static func networkPaths(in text: String) -> [String] {
        var out: [String] = []
        for t in text.split(whereSeparator: { $0.isWhitespace || "=\"',;()<>@".contains($0) })
        where (t.first == "\\" || t.first == "/") && t.contains(where: { $0 != "\\" && $0 != "/" }) {
            let p = String(t)
            if networkHost(p) != nil, !out.contains(p) { out.append(p) }
        }
        return out
    }

    /// Whether the file (or folder) `source` may lead to `path` without asking.
    public static func isTrusted(_ path: String, namedBy source: String?) -> Bool {
        guard let host = networkHost(path) else { return true }
        return host != "a device" && source.flatMap(networkHost) == host
    }
}

/// What in an ORCA or Gaussian input starts other programs. Such inputs are fine when the user wrote them; one from
/// somebody else runs whatever it names.
public enum InputPrograms {
    public static func found(in text: String, program: QCProgram) -> [String] {
        var out: [String] = []
        func add(_ s: String) { if !out.contains(s) { out.append(s) } }
        func has(_ line: String, _ pattern: String) -> Bool {
            line.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        switch program {
        case .gaussian:
            var route = false
            for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                let l = raw.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("#") { route = true } else if l.isEmpty { route = false }
                if route, has(l, "\\bextern") { add("External") }
                if has(l, "^%\\s*subst") { add("%Subst") }
            }
        case .orca:
            for (name, pattern) in [("ExtOpt", "\\bextopt\\b"), ("ProgExt", "\\bprogext\\b"), ("Sys_Cmd", "\\bsys_cmd\\b"), ("%Compound file", "%\\s*compound\\s*\"")]
            where has(text, pattern) { add(name) }
        case .xtb:
            // The command line: methods that hand the work to another program.
            for (name, pattern) in [("--driver", "(^|\\s)--driver\\b"), ("--orca", "(^|\\s)--orca\\b"), ("--mopac", "(^|\\s)--mopac\\b"),
                                    ("--tm", "(^|\\s)--(tm|turbomole)\\b"), ("--oniom", "(^|\\s)--oniom\\b")]
            where has(text, pattern) { add(name) }
        default: break
        }
        return out
    }
}
