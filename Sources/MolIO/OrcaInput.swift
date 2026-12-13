import Foundation
import MolCore

/// A `%name ... end` block of an ORCA input (raw body text, without the `%name` token and the final `end`).
public struct OrcaInputBlock: Sendable, Codable, Equatable {
    public var name: String
    public var body: String
}

/// Parsed ORCA input file: keywords, `%` blocks, geometry.
/// Supports `* xyz c m ... *`, `* xyzfile c m file`, and `* int c m ... *` (via `ZMatrix`).
/// Throws for text with no geometry block or no keyword line, or unsupported coordinate types (`gzmt`, `pdbfile`).
public struct OrcaInputFile: Sendable, Codable, Equatable {
    /// Individual keyword tokens from all "!" lines, in order (without the "!").
    public var keywords: [String] = []
    public var keywordLines: [String] = []
    public var blocks: [OrcaInputBlock] = []
    public var nprocs: Int?
    public var maxcore: Int?
    public var molecule: Molecule = Molecule()
    public var coordinateType: String = "xyz"
    public var title: String = ""

    public static func read(url: URL) throws -> OrcaInputFile {
        try parse(try readText(url), baseDirectory: url.deletingLastPathComponent())
    }

    public static func parse(_ text: String, baseDirectory: URL? = nil) throws -> OrcaInputFile {
        func fail(_ line: Int, _ m: String) -> MolIOError { .parse(format: "orca-input", line: line + 1, message: m) }
        let raw = splitLines(text)
        var r = OrcaInputFile()
        var haveGeom = false
        var i = 0
        func stripComment(_ s: Substring) -> String {
            var t = String(s)
            if let h = t.firstIndex(of: "#") { t = String(t[..<h]) }
            return t.trimmingCharacters(in: .whitespaces)
        }
        while i < raw.count {
            let line = stripComment(raw[i])
            if line.isEmpty {
                if r.title.isEmpty, raw[i].trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                    r.title = String(raw[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                i += 1; continue
            }
            if line.hasPrefix("!") {
                r.keywordLines.append(line)
                r.keywords.append(contentsOf: tokens(line.dropFirst()).map(String.init))
                i += 1; continue
            }
            if line.hasPrefix("%") {
                let first = tokens(line.dropFirst())
                guard let nameTok = first.first else { throw fail(i, "empty block name") }
                let name = String(nameTok)
                let lname = name.lowercased()
                if ["maxcore", "base", "moinp", "basis_name"].contains(lname) {
                    let rest = first.dropFirst().joined(separator: " ")
                    if lname == "maxcore" { r.maxcore = Int(rest) }
                    r.blocks.append(OrcaInputBlock(name: name, body: rest))
                    i += 1; continue
                }
                var body: [String] = [first.dropFirst().joined(separator: " ")]
                var k = i
                var closed = false
                while k < raw.count {
                    let cur = k == i ? body[0] : stripComment(raw[k])
                    if k != i { body.append(cur) }
                    if tokens(cur).last?.lowercased() == "end" {
                        // block ends if the next non-empty line starts a new top-level item (or EOF)
                        var n = k + 1
                        while n < raw.count, stripComment(raw[n]).isEmpty { n += 1 }
                        if n >= raw.count { closed = true; break }
                        let nx = stripComment(raw[n])
                        if nx.hasPrefix("%") || nx.hasPrefix("!") || nx.hasPrefix("*") { closed = true; break }
                    }
                    k += 1
                }
                guard closed else { throw fail(i, "block %\(name) is not terminated by 'end'") }
                // drop the final "end"
                var lines = body
                if var last = lines.last {
                    var t = tokens(last).map(String.init)
                    if t.last?.lowercased() == "end" { t.removeLast() }
                    last = t.joined(separator: " ")
                    lines[lines.count - 1] = last
                }
                let bodyText = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                r.blocks.append(OrcaInputBlock(name: name, body: bodyText))
                if lname == "pal" {
                    let t = tokens(bodyText.replacingOccurrences(of: "\n", with: " "))
                    if let p = t.firstIndex(where: { $0.lowercased() == "nprocs" }), p + 1 < t.count { r.nprocs = Int(t[p + 1]) }
                }
                i = k + 1; continue
            }
            if line.hasPrefix("*") {
                let t = tokens(line.dropFirst())
                guard t.count >= 3, let ch = Int(t[1]), let mu = Int(t[2]) else { throw fail(i, "bad coordinate header '\(line)'") }
                let kind = t[0].lowercased()
                r.coordinateType = kind
                var mol: Molecule
                switch kind {
                case "xyzfile":
                    guard t.count >= 4 else { throw fail(i, "missing xyz file name") }
                    guard let base = baseDirectory else { throw MolIOError.unsupported("* xyzfile needs a base directory") }
                    let frames = try XYZFormat.read(url: base.appendingPathComponent(String(t[3])))
                    guard let f0 = frames.first else { throw fail(i, "empty xyz file") }
                    mol = f0
                case "xyz", "int":
                    var rows: [String] = []
                    var k = i + 1
                    var closed = false
                    while k < raw.count {
                        let s = stripComment(raw[k])
                        if s == "*" || s.lowercased() == "end" { closed = true; break }
                        if !s.isEmpty { rows.append(s) }
                        k += 1
                    }
                    guard closed else { throw fail(i, "coordinate block not terminated by '*'") }
                    if kind == "xyz" {
                        var atoms: [Atom] = []
                        for (n, s) in rows.enumerated() {
                            let c = tokens(s)
                            guard c.count >= 4, let z = IOElements.atomicNumber(label: String(c[0])),
                                  let x = parseFortranDouble(c[1]), let y = parseFortranDouble(c[2]), let w = parseFortranDouble(c[3]) else {
                                throw fail(i + 1 + n, "bad atom line '\(s)'")
                            }
                            atoms.append(Atom(id: atoms.count, atomicNumber: z, position: Vec3(x, y, w)))
                        }
                        mol = Molecule(atoms: atoms)
                    } else {
                        var zrows: [ZMatrixRow] = []
                        for (n, s) in rows.enumerated() {
                            let c = tokens(s)
                            guard c.count >= 7, let z = IOElements.atomicNumber(label: String(c[0])),
                                  let a = Int(c[1]), let b = Int(c[2]), let d = Int(c[3]),
                                  let rv = parseFortranDouble(c[4]), let av = parseFortranDouble(c[5]), let dv = parseFortranDouble(c[6]) else {
                                throw fail(i + 1 + n, "bad internal-coordinate line '\(s)'")
                            }
                            zrows.append(ZMatrixRow(atomicNumber: z, bondAtom: a > 0 ? a - 1 : nil, bond: a > 0 ? .number(rv) : nil,
                                                    angleAtom: b > 0 ? b - 1 : nil, angle: b > 0 ? .number(av) : nil,
                                                    dihedralAtom: d > 0 ? d - 1 : nil, dihedral: d > 0 ? .number(dv) : nil))
                        }
                        do { mol = try ZMatrix(rows: zrows).molecule() }
                        catch { throw fail(i, "internal coordinates: \(error)") }
                    }
                    i = k
                default:
                    throw MolIOError.unsupported("ORCA coordinate type '\(kind)'")
                }
                mol.charge = ch; mol.multiplicity = mu
                mol.perceiveBonds()
                r.molecule = mol
                haveGeom = true
                i += 1; continue
            }
            i += 1   // unknown line (e.g. "$new_job"): ignored
        }
        guard !r.keywords.isEmpty || !r.blocks.isEmpty else { throw MolIOError.parse(format: "orca-input", line: nil, message: "no keyword line or block found") }
        guard haveGeom, !r.molecule.atoms.isEmpty else { throw MolIOError.parse(format: "orca-input", line: nil, message: "no coordinate block") }
        return r
    }
}
