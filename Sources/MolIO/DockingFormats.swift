import Foundation
import MolCore

// Docking formats: Tripos MOL2 (read and write) and AutoDock PDBQT (read; Vina's poses are its models).

/// Tripos MOL2: @<TRIPOS>MOLECULE / ATOM / BOND; several molecules in a file are read as frames.
public enum Mol2Format {
    private static func fail(_ line: Int?, _ msg: String) -> MolIOError { .parse(format: "mol2", line: line, message: msg) }

    /// The element of a SYBYL atom type ("C.ar", "Du", "Cl", "CU"), with the atom name to fall back on.
    static func element(type: String, name: String) -> Int? {
        let base = String(type.split(separator: ".").first ?? "")
        if ["Du", "LP", "Any", "Hal", "Het", "Hev"].contains(base) { return 0 }
        func z(_ s: String) -> Int? {
            s.isEmpty ? nil : IOElements.atomicNumber(exact: s.prefix(1).uppercased() + s.dropFirst().lowercased())
        }
        if let v = z(base) { return v }
        let letters = String(name.prefix { $0.isLetter })
        return z(String(letters.prefix(2))) ?? z(String(letters.prefix(1)))
    }

    public static func parse(_ text: String) throws -> [Molecule] {
        var out: [Molecule] = []
        var m = Molecule(), index: [String: Int] = [:], bonded = Set<Bond>()
        var section = "", row = 0, charged = false, ammonium = 0
        func finish() {
            if charged {
                // Partial charges add up to the total charge, within rounding.
                let sum = m.atoms.reduce(0) { $0 + $1.charge }
                if abs(sum) < 1000, abs(sum - sum.rounded()) < 0.1 { m.charge = Int(sum.rounded()) }
            } else { m.charge = ammonium }
            if !m.atoms.isEmpty { out.append(m) }
            m = Molecule(); index = [:]; bonded = []; charged = false; ammonium = 0
        }
        for (n, raw) in splitLines(text).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("@<TRIPOS>") {
                section = String(line.dropFirst(9)).uppercased(); row = 0
                if section == "MOLECULE" { finish() }
                continue
            }
            if section == "MOLECULE" {
                row += 1
                if row == 1 { m.title = line == "****" ? "" : line }
                if row == 4 { charged = !line.isEmpty && line.uppercased() != "NO_CHARGES" }
                continue
            }
            guard !line.isEmpty else { continue }
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            switch section {
            case "ATOM":
                guard f.count >= 6, let x = Double(f[2]), let y = Double(f[3]), let z = Double(f[4]),
                      x.isFinite, y.isFinite, z.isFinite else { throw fail(n + 1, "bad atom line") }
                guard let el = element(type: f[5], name: f[1]) else { throw fail(n + 1, "cannot determine the element of '\(f[5])'") }
                var a = Atom(id: m.atoms.count, atomicNumber: el, position: Vec3(x, y, z))
                a.label = f[1]
                if charged, f.count >= 9, let q = Double(f[8]), q.isFinite { a.charge = q }
                if f[5] == "N.4" { ammonium += 1 }
                index[f[0]] = m.atoms.count
                m.atoms.append(a)
            case "BOND":
                guard f.count >= 4, let a = index[f[1]], let b = index[f[2]] else { throw fail(n + 1, "bad bond line") }
                let order: BondOrder
                switch f[3].lowercased() {
                case "nc": continue
                case "2": order = .double
                case "3": order = .triple
                case "ar": order = .aromatic
                default: order = .single   // 1, am, du, un
                }
                if a != b, bonded.insert(Bond(a, b)).inserted { m.bonds.append(Bond(a, b, order: order)) }
            default: break
            }
        }
        finish()
        guard !out.isEmpty else { throw fail(nil, "no atoms found") }
        return out
    }

    /// SYBYL atom type from the element, its bonds and its neighbours.
    static func atomType(_ i: Int, _ m: Molecule, _ bonds: [[(Int, BondOrder)]]) -> String {
        let b = bonds[i]
        func has(_ o: BondOrder) -> Bool { b.contains { $0.1 == o } }
        func z(_ j: Int) -> Int { m.atoms[j].atomicNumber }
        let doubles = b.filter { $0.1 == .double }.count
        switch z(i) {
        case 0: return "Du"
        case 6: return has(.aromatic) ? "C.ar" : has(.triple) || doubles > 1 ? "C.1" : doubles == 1 ? "C.2" : "C.3"
        case 7:
            if has(.aromatic) { return "N.ar" }
            if has(.triple) || doubles > 1 { return "N.1" }
            if doubles == 1 { return b.count == 3 ? "N.pl3" : "N.2" }
            if b.count == 4 { return "N.4" }
            for (j, _) in b where z(j) == 6 {
                if bonds[j].contains(where: { $0.1 == .double && (z($0.0) == 8 || z($0.0) == 16) }) { return "N.am" }
            }
            for (j, _) in b where bonds[j].contains(where: { $0.1 == .aromatic || $0.1 == .double }) { return "N.pl3" }
            return "N.3"
        case 8:
            // Carboxylates and phosphates: two or more terminal oxygens on the same atom.
            if b.count == 1, z(b[0].0) == 6 || z(b[0].0) == 15 {
                let terminal = bonds[b[0].0].filter { z($0.0) == 8 && bonds[$0.0].count == 1 }
                if terminal.count >= 2 { return "O.co2" }
            }
            return doubles > 0 || has(.aromatic) ? "O.2" : "O.3"
        case 16:
            let o = b.filter { $0.1 == .double && z($0.0) == 8 }.count
            return o >= 2 ? "S.o2" : o == 1 ? "S.o" : doubles > 0 || has(.aromatic) ? "S.2" : "S.3"
        case 15: return "P.3"
        default: return IOElements.symbol(z(i))
        }
    }

    public static func write(_ m: Molecule) -> String {
        var bonds = [[(Int, BondOrder)]](repeating: [], count: m.atoms.count)
        for b in m.bonds { bonds[b.a].append((b.b, b.order)); bonds[b.b].append((b.a, b.order)) }
        let types = m.atoms.indices.map { atomType($0, m, bonds) }
        let charged = m.atoms.contains { $0.charge != 0 }
        var title = m.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if title.isEmpty || title.hasPrefix("@") || title.hasPrefix("#") { title = "molecule" }
        var out = "@<TRIPOS>MOLECULE\n\(title)\n\(m.atoms.count) \(m.bonds.count) 1\nSMALL\n"
        out += (charged ? "USER_CHARGES" : "NO_CHARGES") + "\n\n@<TRIPOS>ATOM\n"
        for (i, a) in m.atoms.enumerated() {
            var name = a.label ?? ""
            if name.isEmpty || name.contains(where: \.isWhitespace) { name = IOElements.symbol(a.atomicNumber) + "\(i + 1)" }
            out += "\(i + 1) \(name) " + String(format: "%.4f %.4f %.4f ", a.position.x, a.position.y, a.position.z)
            out += "\(types[i]) 1 UNL1 " + String(format: "%.4f", a.charge) + "\n"
        }
        out += "@<TRIPOS>BOND\n"
        for (k, b) in m.bonds.enumerated() {
            let t: String
            switch b.order {
            case .double: t = "2"
            case .triple: t = "3"
            case .aromatic: t = "ar"
            case .single:
                let pair = [types[b.a], types[b.b]]
                t = pair.contains("N.am") && pair.contains("C.2") ? "am" : "1"
            }
            out += "\(k + 1) \(b.a + 1) \(b.b + 1) \(t)\n"
        }
        return out + "@<TRIPOS>SUBSTRUCTURE\n1 UNL1 1\n"
    }
}

/// AutoDock PDBQT: PDB atom records with a partial charge (columns 67–76) and an AutoDock atom type (78–79).
public enum PDBQTFormat {
    /// The element of an AutoDock atom type; nil for water sites and other pseudo atoms.
    static func symbol(type: String) -> String? {
        switch type {
        case "A", "G", "CG", "CG0", "CG1", "CG2", "CG3": return "C"   // aromatic and ring-closure carbons
        case "OA", "OS": return "O"
        case "NA", "NS", "NX": return "N"   // acceptor nitrogen, not sodium
        case "SA": return "S"
        case "HD", "HS": return "H"
        case "W", "G0", "G1", "G2", "G3": return nil
        default:
            let s = type.prefix(1).uppercased() + type.dropFirst().lowercased()
            return IOElements.atomicNumber(exact: s) == nil ? nil : s
        }
    }

    public static func parse(_ text: String) throws -> PDBFile {
        var pdb: [String] = [], charges: [[Double]] = [[]], energies: [String?] = [nil], name = ""
        for raw in splitLines(text) {
            let b = Array(raw.utf8)
            func field(_ from: Int, _ to: Int) -> String {
                guard from <= b.count else { return "" }
                return String(decoding: b[(from - 1)..<min(to, b.count)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            }
            if raw.hasPrefix("ATOM") || raw.hasPrefix("HETATM") {
                guard b.count >= 54 else { throw MolIOError.parse(format: "pdbqt", line: nil, message: "atom line too short") }
                guard let el = symbol(type: field(78, 79)) else { continue }
                charges[charges.count - 1].append(Double(field(67, 76)) ?? 0)
                var head = String(decoding: b.prefix(66), as: UTF8.self)
                head += String(repeating: " ", count: 76 - min(66, b.count))
                pdb.append(head + (el.count == 1 ? " " + el : el))
            } else if raw.hasPrefix("MODEL") {
                if !charges[charges.count - 1].isEmpty { charges.append([]); energies.append(nil) }
                pdb.append(String(raw))
            } else if raw.hasPrefix("ENDMDL") || raw.hasPrefix("CRYST1") {
                pdb.append(String(raw))
            } else if let r = raw.range(of: "VINA RESULT:") {
                energies[energies.count - 1] = raw[r.upperBound...].split(separator: " ").first.map(String.init)
            } else if name.isEmpty, let r = raw.range(of: "Name = ") {
                name = raw[r.upperBound...].trimmingCharacters(in: .whitespaces)
            }
        }
        var f = try PDBFormat.parse(pdb.joined(separator: "\n"), keepAltLocs: true)
        for i in f.models.indices where i < charges.count {
            if charges[i].count == f.models[i].atoms.count {
                for k in charges[i].indices where charges[i][k].isFinite { f.models[i].atoms[k].charge = charges[i][k] }
            }
            f.models[i].title = [name, energies[i].map { "\($0) kcal/mol" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return f
    }
}
