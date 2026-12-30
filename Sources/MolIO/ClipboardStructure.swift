import Foundation
import MolCore

/// What a piece of pasted text holds, for Edit ▸ Paste on the 3D view.
public enum ClipboardContent: Sendable {
    /// Text in a file format VibeView reads (XYZ with its count line, MOL/SDF, PDB, Gaussian/ORCA/Q-Chem input, outputs…).
    case file(LoadedMolecularFile)
    /// Bare "symbol x y z" lines, as copied out of an input file or a paper's SI. Bonds are not set.
    case coordinates(Molecule)
    /// A single SMILES string (optionally followed by a name, as in a .smi file). Building 3D is up to the caller.
    case smiles(String)
}

public enum ClipboardStructure {
    /// Works out what `text` holds, or nil when it isn't a structure.
    public static func classify(_ text: String) -> ClipboardContent? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if let m = coordinates(t) { return .coordinates(m) }
        if let s = smiles(t) { return .smiles(s) }
        if MoleculeFileFormat.detect(contents: t) != nil, let f = try? MolecularFileLoader.load(text: t),
           f.molecules.contains(where: { !$0.atoms.isEmpty }) {
            return .file(f)
        }
        return nil
    }

    /// Bare Cartesian lines: `C 0 0 0`, `C1 0.1 0.2 0.3`, `6 0 0 0`, Gaussian's `C 0 x y z` (freeze code) or
    /// `C(Fragment=1) x y z`. An XYZ count and comment line, a Gaussian charge/multiplicity line, blank lines and
    /// ORCA's `* xyz 0 1` / `*` wrappers are skipped. Needs every other line to be an atom line.
    public static func coordinates(_ text: String) -> Molecule? {
        var atoms: [Atom] = []
        var charge = 0, mult = 1
        let lines = splitLines(text).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for (k, line) in lines.enumerated() {
            let tk = tokens(Substring(line))
            if let a = atomLine(tk, id: atoms.count) { atoms.append(a); continue }
            // Allowed non-atom lines: only before the first atom, or a closing "*".
            if line == "*" || line.lowercased().hasPrefix("end") { continue }
            guard atoms.isEmpty, k < 3 else { return nil }
            if line.hasPrefix("*") {   // ORCA "* xyz 0 1"
                let w = tk.dropFirst(line.hasPrefix("* ") ? 2 : 1)
                if w.count >= 2, let c = statedCharge(w[w.startIndex]), let m = statedMultiplicity(w[w.startIndex + 1]) { charge = c; mult = m }
                continue
            }
            if tk.count == 2, let c = statedCharge(tk[0]), let m = statedMultiplicity(tk[1]) { charge = c; mult = m; continue }
            if k == 0, tk.count == 1, Int(tk[0]) != nil { continue }          // XYZ atom count
            if k == 1, lines.count > 2, let n = Int(tokens(Substring(lines[0])).first ?? ""), n == lines.count - 2 { continue }  // XYZ comment
            return nil
        }
        guard !atoms.isEmpty else { return nil }
        return Molecule(atoms: atoms, charge: charge, multiplicity: mult)
    }

    private static func atomLine(_ t: [Substring], id: Int) -> Atom? {
        guard t.count >= 4, t.count <= 8 else { return nil }
        var label = String(t[0])
        if let p = label.firstIndex(of: "(") { label = String(label[..<p]) }           // C(Fragment=1)
        guard let z = elementNumber(label) else { return nil }
        // Gaussian freeze code: `C 0 x y z` / `C -1 x y z`
        var start = 1
        if t.count >= 5, let f = Int(t[1]), f == 0 || f == -1, parseFortranDouble(t[4]) != nil { start = 2 }
        guard let x = parseFortranDouble(t[start]), let y = parseFortranDouble(t[start + 1]), let c = parseFortranDouble(t[start + 2]),
              x.isFinite, y.isFinite, c.isFinite else { return nil }
        // Anything after the coordinates must be numeric (charges, occupancies), not more words.
        for extra in t[(start + 3)...] where parseFortranDouble(extra) == nil { return nil }
        return Atom(id: id, atomicNumber: z, position: Vec3(x, y, c))
    }

    /// "C", "Cl", "C12" (numbered label), "6" (atomic number); not "X" or "Bq".
    private static func elementNumber(_ s: String) -> Int? {
        if let n = Int(s) { return (1...118).contains(n) ? n : nil }
        let letters = String(s.prefix { $0.isLetter })
        guard !letters.isEmpty, letters.count <= 2, s.dropFirst(letters.count).allSatisfy(\.isNumber) else { return nil }
        let norm = letters.prefix(1).uppercased() + letters.dropFirst().lowercased()
        guard let z = Elements.atomicNumber(symbol: norm), z > 0 else { return nil }
        return z
    }

    /// One line of SMILES (an optional name after a space or tab is dropped) that the SMILES reader accepts.
    public static func smiles(_ text: String) -> String? {
        guard !text.contains("\n") else { return nil }
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let first = words.first ?? ""
        guard first.count >= 1, first.count <= 2000 else { return nil }
        // Anything after the SMILES is a name ("CCO ethanol"), not numbers ("C 0 0" is a broken coordinate line).
        guard words.dropFirst().allSatisfy({ w in w.contains(where: \.isLetter) }) else { return nil }
        let allowed = CharacterSet(charactersIn: "BCNOPSFIKLMRHZTGAUVWYDEbcnopsaeilrgtuvzh0123456789[]()=#$:/\\@+-.%*")
        guard first.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        // Plain words ("Hello", "Caffeine") are not SMILES even though some parse; require something chemical:
        // a lower-case aromatic atom, a bond or branch symbol, a ring digit, brackets, or an all-organic-subset word.
        let structural = first.contains { "()=#[]/\\@123456789".contains($0) }
        let organic = first.allSatisfy { "BCNOPSFIclnosbrp".contains($0) }   // e.g. CCO, CCCl, c1ccccc1
        guard structural || organic else { return nil }
        guard let r = try? SMILES.parse(first), !r.molecule.atoms.isEmpty else { return nil }
        return first
    }
}
