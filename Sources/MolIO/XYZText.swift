import Foundation
import MolCore

/// A problem in XYZ text being edited, with its 1-based line number.
public struct XYZTextError: Error, Equatable, LocalizedError {
    public let line: Int
    public let message: String
    public init(line: Int, message: String) { self.line = line; self.message = message }
    public var errorDescription: String? { "Line \(line): \(message)" }
}

/// The Coordinates tab's XYZ text: written from the structure, parsed as the user types (forgiving: bare
/// coordinate lines, a wrong count line) and applied back onto the structure.
public enum XYZText {
    /// Count line, title line, then `El  x y z` (Å, 6 decimals).
    public static func make(_ m: Molecule) -> String {
        var out = "\(m.atoms.count)\n"
        out += m.title.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ") + "\n"
        for a in m.atoms {
            out += IOElements.symbol(a.atomicNumber).padding(toLength: 3, withPad: " ", startingAt: 0)
            out += String(format: " %12.6f %12.6f %12.6f\n", a.position.x, a.position.y, a.position.z)
        }
        return out
    }

    /// Atoms from the text. A lone integer on the first non-blank line is the count line (ignored: the atom
    /// lines decide) and the line after it the title; otherwise every non-blank line is an atom line.
    public static func parse(_ text: String) throws -> Molecule {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        func blank(_ s: String) -> Bool { s.allSatisfy { $0 == " " || $0 == "\t" } }
        var i = 0
        while i < lines.count, blank(lines[i]) { i += 1 }
        var title = ""
        if i < lines.count, tokens(lines[i]).count == 1, Int(tokens(lines[i])[0]) != nil {
            title = i + 1 < lines.count ? lines[i + 1].trimmingCharacters(in: .whitespaces) : ""
            i += 2
        }
        var atoms: [Atom] = []
        while i < lines.count {
            defer { i += 1 }
            if blank(lines[i]) { continue }
            let t = tokens(lines[i])
            guard t.count >= 4 else { throw XYZTextError(line: i + 1, message: "expected an element and three numbers") }
            guard let z = IOElements.atomicNumber(label: String(t[0])) else {
                throw XYZTextError(line: i + 1, message: "unknown element '\(t[0])'")
            }
            var xyz: [Double] = []
            for s in t[1...3] {
                guard let v = parseFortranDouble(s), v.isFinite else { throw XYZTextError(line: i + 1, message: "'\(s)' is not a number") }
                xyz.append(v)
            }
            atoms.append(Atom(id: atoms.count, atomicNumber: z, position: Vec3(xyz[0], xyz[1], xyz[2])))
        }
        guard !atoms.isEmpty else { throw XYZTextError(line: 1, message: "no atoms") }
        return Molecule(atoms: atoms, title: title)
    }

    /// Same elements in the same order: only positions change (exactly as typed; bonds, colours and labels kept).
    /// Otherwise the structure is rebuilt from the text, keeping the title, charge and multiplicity.
    public static func apply(_ parsed: Molecule, onto m: Molecule) -> (Molecule, ZMatrixText.ApplyMode) {
        if parsed.atoms.count == m.atoms.count,
           zip(parsed.atoms, m.atoms).allSatisfy({ $0.atomicNumber == $1.atomicNumber }) {
            var out = m
            for k in out.atoms.indices { out.atoms[k].position = parsed.atoms[k].position }
            return (out, .positions)
        }
        var r = parsed
        r.title = m.title
        r.charge = m.charge
        r.multiplicity = m.multiplicity
        r.bonds = []
        r.perceiveBonds()
        r.perceiveBondOrders()
        return (r, .replace)
    }
}
