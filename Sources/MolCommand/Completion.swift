import Foundation
import MolCore

/// Tab-completion candidates. Each candidate is the full replacement for the word being completed.
public enum CommandCompleter {
    public static func candidates(for line: String, cursor: Int? = nil, cwd: URL, molecule: Molecule? = nil,
                                  registry: CommandRegistry = .standard) -> [String] {
        let chars = Array(line.prefix(max(cursor ?? line.count, 0)))
        let (command, start, quote) = lastWord(chars)
        let words = (try? CommandTokenizer.parse(String(chars[command..<start])))?.last.map { [$0.name] + $0.arguments } ?? []
        let partial = (try? CommandTokenizer.parse("word " + String(chars[start...]) + (quote.map(String.init) ?? "")))?.first?.arguments.first ?? ""
        func filter(_ xs: [String]) -> [String] {
            let p = partial.lowercased()
            return Array(Set(xs.filter { $0.lowercased().hasPrefix(p) })).sorted()
        }
        if words.isEmpty {
            // canonical names first; aliases only when no canonical name matches
            let names = filter(registry.commands.map(\.name))
            return names.isEmpty ? filter(registry.allNames) : names
        }
        guard let def = registry.lookup(words[0]) else { return [] }
        let n = words.count  // number of completed words including the command
        let elements = elementSymbols(molecule)
        let specWords = ["all", "none", "sel", "selection", "fragment", "within", "of", "and", "or", "not"]
        switch def.name {
        case "open": return paths(partial, quote, cwd)
        case "cd": return paths(partial, quote, cwd, dirsOnly: true)
        case "ls": return paths(partial, quote, cwd)
        case "save": return n == 1 ? paths(partial, quote, cwd) : filter(["xyz", "pdb", "mol", "sdf", "cml", "gaussianInput", "orcaInput", "qchemInput"])
        case "export":
            if n == 1 { return filter(["image", "gif", "mp4", "mov", "csv", "structure"]) }
            if n == 2 { return paths(partial, quote, cwd) }
            let kind = words[1].lowercased()
            if n == 3 && ["gif", "mp4", "mov"].contains(kind) { return filter(["vibration", "trajectory", "spin"]) }
            if n == 3 && kind == "csv" { return filter(CSVTableName.allCases.map(\.rawValue)) }
            if n == 3 && kind == "structure" { return filter(["all", "selected"]) }
            return []
        case "style": return n == 1 ? filter(DisplayStyleName.allCases.map(\.rawValue)) : []
        case "measure": return n == 1 ? filter(["distance", "angle", "dihedral"]) : []
        case "view": return n == 1 ? filter(["x", "y", "z"]) : []
        case "turn": return n == 1 ? filter(["x", "y", "z"]) : []
        case "label": return n == 1 ? filter(["on", "off"]) : (n == 2 ? filter(["atoms", "charges"]) : [])
        case "element": return n == 2 ? filter(elementSymbols(nil)) : []
        case "bond": return n == 3 ? filter(["single", "double", "triple", "aromatic"]) : []
        case "xtb": return n == 1 ? filter(["opt"]) : []
        case "autoopt", "autooptimise", "autooptimize": return n <= 2 ? filter(["on", "off", "uff", "surff"]) : []
        case "vibration": return n == 1 ? filter(["off"]) : []
        case "orbital":
            if n == 1 { return filter(["homo", "lumo", "homo-1", "homo-2", "lumo+1", "lumo+2", "off", "keep", "look", "iso", "path", "localised", "canonical"]) }
            guard n == 2 else { return [] }
            let head = words[1].lowercased()
            switch head {
            case "look": return filter(OrbitalLookMode.names)
            case "iso": return filter(["0.02", "0.05", "80%", "90%"])
            case "keep": return filter(["homo", "lumo", "homo-1", "lumo+1", "off"])
            case "localised", "localized": return filter(["on", "off", "ibo", "pm"])
            case "path": return filter(["xtb", "orca", "gaussian", "off"])
            default: return filter(["on", "off"])
            }
        case "help": return n == 1 ? filter(registry.allNames) : []
        case "select": return filter(specWords + elements)
        case "hide", "show": return filter(specWords + elements + (n == 1 ? ["hydrogens"] : []))
        case "color": return filter(specWords + elements + CommandColor.namedColors)
        default: return []
        }
    }

    private static func elementSymbols(_ m: Molecule?) -> [String] {
        if let m = m, !m.atoms.isEmpty {
            return Array(Set(m.atoms.map { Elements.symbol($0.atomicNumber) })).sorted()
        }
        return (1..<Elements.all.count).map { Elements.all[$0].symbol }
    }

    /// Where the word being completed starts, counted in characters: a candidate replaces the line from there to the cursor.
    public static func wordStart(in line: String, cursor: Int? = nil) -> Int {
        lastWord(Array(line.prefix(max(cursor ?? line.count, 0)))).start
    }

    /// By CommandTokenizer's rules: where the last command starts, where its last word does (at the end after a space), and the
    /// quote that word is still in.
    private static func lastWord(_ chars: [Character]) -> (command: Int, start: Int, quote: Character?) {
        var command = 0, start: Int?, quote: Character?, i = 0
        while i < chars.count {
            let c = chars[i], next = i + 1 < chars.count ? chars[i + 1] : nil
            if c == "\\", let next {
                let escaped: Bool
                if let quote {   // \\, and \" unless that quote ends the word ("C:\dir\")
                    escaped = next == "\\" || (next == quote && i + 2 < chars.count && !chars[i + 2].isWhitespace && chars[i + 2] != ";")
                } else { escaped = next.isWhitespace || ";#\"'".contains(next) }
                if escaped { start = start ?? i; i += 2; continue }
            }
            if quote != nil { if c == quote { quote = nil } }
            else if c == ";" || c.isNewline { command = i + 1; start = nil }
            else if c.isWhitespace { start = nil }
            else {
                start = start ?? i
                if c == "\"" || c == "'" { quote = c }
            }
            i += 1
        }
        return (command, start ?? chars.count, quote)
    }

    /// A path as it has to be typed: in the quotes it was begun with (closed after a file), or with "\" before spaces and quotes.
    private static func typed(_ path: String, _ quote: Character?, isFolder: Bool) -> String {
        if let quote {
            // \' before a space ends the word: a name with an apostrophe goes in the other quotes.
            let q = path.contains(quote) && !path.contains("\"") ? "\"" : String(quote)
            return q + path.replacingOccurrences(of: q, with: "\\" + q) + (isFolder ? "" : q)
        }
        return (path.hasPrefix("#") ? "\\" : "") + path.map { $0.isWhitespace || ";\"'".contains($0) ? "\\\($0)" : String($0) }.joined()
    }

    private static func paths(_ partial: String, _ quote: Character?, _ cwd: URL, dirsOnly: Bool = false) -> [String] {
        let slash = partial.lastIndex(where: CommandPaths.isSeparator)
        let dirText = slash.map { String(partial[...$0]) } ?? ""
        let namePrefix = slash.map { String(partial[partial.index(after: $0)...]) } ?? partial
        let dirURL = dirText.isEmpty ? cwd : CommandPaths.resolve(dirText, cwd: cwd)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dirURL.path)) ?? []
        var out: [String] = []
        #if os(Windows)
        let starts: (String) -> Bool = { $0.lowercased().hasPrefix(namePrefix.lowercased()) }   // names differ by more than case
        #else
        let starts: (String) -> Bool = { $0.hasPrefix(namePrefix) }
        #endif
        for n in names.sorted() where starts(n) && (namePrefix.hasPrefix(".") || !n.hasPrefix(".")) {
            var d: ObjCBool = false
            FileManager.default.fileExists(atPath: dirURL.appendingPathComponent(n).path, isDirectory: &d)
            if dirsOnly && !d.boolValue { continue }
            out.append(typed(dirText + n + (d.boolValue ? "/" : ""), quote, isFolder: d.boolValue))
        }
        return out
    }
}
