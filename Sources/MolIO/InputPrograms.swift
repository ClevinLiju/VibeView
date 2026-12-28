import Foundation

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
