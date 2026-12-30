import Foundation
import MolCore

public struct SDFProperty: Sendable, Codable, Equatable, Hashable {
    public var name: String
    public var value: String
    public init(name: String, value: String) { self.name = name; self.value = value }
}

public struct SDFRecord: Sendable, Codable, Equatable {
    public var molecule: Molecule
    /// Data items ("> <NAME>") in file order.
    public var properties: [SDFProperty]
    public init(molecule: Molecule, properties: [SDFProperty] = []) {
        self.molecule = molecule; self.properties = properties
    }
    public func value(for name: String) -> String? { properties.first { $0.name == name }?.value }
}

/// MDL CTfile MOL / SDF reader (V2000 and V3000) and V2000 writer. Query and pseudo atoms (R, A, Q, *, R#…)
/// become dummy atoms (atomic number 0); query bond types 5–8 are read as single or aromatic bonds.
/// Isotopes are `M  ISO` lines, D and T, or the mass differences of old files.
/// `M  RGP` numbers and atom aliases (`A  n` + text line) are read into and written from `Atom.pseudoLabel`.
///
/// Charges: atom-block charge codes and `M  CHG` are summed into `Molecule.charge` (`M  CHG`
/// overrides the atom-block codes). Radicals (`M  RAD`, code 4) set `multiplicity`. The writer, which
/// only has a net charge, places `M  CHG` on a single heuristic atom (first N for cations, first O
/// for anions, else atom 1) so the net charge round-trips. Coordinates have 4 decimals.
public enum MDLMolFormat {
    private static func fail(_ line: Int?, _ msg: String) -> MolIOError {
        .parse(format: "mdl", line: line, message: msg)
    }

    public static func read(url: URL) throws -> [SDFRecord] { try parse(try readText(url)) }

    private static func slice(_ s: Substring, _ from: Int, _ to: Int) -> String {
        let u = Array(s.utf8)
        guard from < u.count else { return "" }
        return String(decoding: u[from..<min(to, u.count)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    public static func parse(_ text: String) throws -> [SDFRecord] {
        let lines = splitLines(text)
        var records: [SDFRecord] = []
        var i = 0
        while i < lines.count {
            if !records.isEmpty, lines[i...].allSatisfy({ $0.allSatisfy { $0 == " " || $0 == "\t" } }) { break }
            let rec: SDFRecord, next: Int
            do {
                (rec, next) = try parseRecord(lines, start: i)
            } catch let e as MolIOError {
                // Many SD writers emit blank separator lines after "$$$$". Strictly, the next record's
                // header starts right after the terminator (so a blank title line is legal). Only when
                // the strict reading fails do we retry from the first non-blank line.
                guard !records.isEmpty, case .parse = e else { throw e }
                var j = i
                while j < lines.count, lines[j].allSatisfy({ $0 == " " || $0 == "\t" }) { j += 1 }
                guard j > i, j < lines.count else { throw e }
                (rec, next) = try parseRecord(lines, start: j)
            }
            records.append(rec)
            i = next
        }
        if records.isEmpty { throw fail(nil, "no molecule records found") }
        return records
    }

    private static func parseRecord(_ lines: [Substring], start s: Int) throws -> (SDFRecord, Int) {
        guard s + 3 < lines.count else { throw fail(lines.count, "truncated header") }
        let title = lines[s].trimmingCharacters(in: .whitespaces)
        let counts = lines[s + 3]
        if counts.contains("V3000") {
            var (mol, p) = try parseV3000(lines, start: s + 4)
            mol.title = title
            return (SDFRecord(molecule: mol, properties: dataItems(lines, &p)), p)
        }
        let cu = Array(counts.utf8)
        var nA: Int? = nil, nB: Int? = nil
        if cu.count >= 6 { nA = Int(slice(counts, 0, 3)); nB = Int(slice(counts, 3, 6)) }
        if nA == nil || nB == nil {
            let t = tokens(counts)
            if t.count >= 2 { nA = Int(t[0]); nB = Int(t[1]) }
        }
        guard let na = nA, let nb = nB, na >= 0, nb >= 0, na <= 999_999, nb <= 999_999 else {
            throw fail(s + 4, "bad counts line")
        }
        var p = s + 4
        guard p + na + nb <= lines.count else { throw fail(lines.count, "truncated atom/bond block") }
        var atoms: [Atom] = []
        atoms.reserveCapacity(na)
        var chargeSum = 0
        var radicals = 0
        var atomCharges = [Int](repeating: 0, count: na)
        var massDifferences: [Int: Int] = [:]
        for k in 0..<na {
            let l = lines[p + k]
            var x: Double?, y: Double?, z: Double?, sym = "", code = 0
            let u = l.utf8.count
            if u >= 34 {
                x = Double(slice(l, 0, 10)); y = Double(slice(l, 10, 20)); z = Double(slice(l, 20, 30))
                sym = slice(l, 31, 34)
                code = Int(slice(l, 36, 39)) ?? 0
            }
            if x == nil || y == nil || z == nil || sym.isEmpty {
                let t = tokens(l)
                guard t.count >= 4, let tx = Double(t[0]), let ty = Double(t[1]), let tz = Double(t[2]) else {
                    throw fail(p + k + 1, "bad atom line")
                }
                x = tx; y = ty; z = tz; sym = String(t[3])
                code = t.count > 5 ? (Int(t[5]) ?? 0) : 0
            }
            guard let xx = x, let yy = y, let zz = z, xx.isFinite, yy.isFinite, zz.isFinite else {
                throw fail(p + k + 1, "bad coordinates")
            }
            let zn = atomicNumber(sym)
            let ch: Int
            switch code {
            case 1: ch = 3
            case 2: ch = 2
            case 3: ch = 1
            case 5: ch = -1
            case 6: ch = -2
            case 7: ch = -3
            default: ch = 0
            }
            if code == 4 { radicals += 1 }
            atomCharges[k] = ch
            atoms.append(Atom(id: k, atomicNumber: zn, position: Vec3(xx, yy, zz)))
            atoms[k].isotope = statedIsotope(sym)
            // The old way of `M  ISO`: the difference from the atomic weight.
            if u >= 36, let dd = Int(slice(l, 34, 36)), dd != 0, abs(dd) <= 4 { massDifferences[k] = Int(atoms[k].element.mass.rounded()) + dd }
        }
        p += na
        var bonds: [Bond] = []
        for k in 0..<nb {
            let l = lines[p + k]
            var a: Int?, b: Int?, t: Int?
            if l.utf8.count >= 9 { a = Int(slice(l, 0, 3)); b = Int(slice(l, 3, 6)); t = Int(slice(l, 6, 9)) }
            if a == nil || b == nil || t == nil {
                let tk = tokens(l)
                guard tk.count >= 3 else { throw fail(p + k + 1, "bad bond line") }
                a = Int(tk[0]); b = Int(tk[1]); t = Int(tk[2])
            }
            guard let ia = a, let ib = b, let ty = t else { throw fail(p + k + 1, "bad bond line") }
            guard ia >= 1, ib >= 1, ia <= na, ib <= na, ia != ib else {
                throw fail(p + k + 1, "bond references atom outside 1...\(na)")
            }
            let order: BondOrder
            switch ty {
            case 1: order = .single
            case 2: order = .double
            case 3: order = .triple
            case 4: order = .aromatic
            default: order = queryBondOrder(ty)
            }
            bonds.append(Bond(ia - 1, ib - 1, order: order))
        }
        p += nb
        // properties block
        var sawEnd = false
        var chg: [Int: Int]? = nil
        var rad: [Int: Int] = [:]
        var isotopes: [Int: Int]? = nil
        var groups: [Int: Int] = [:], aliases: [Int: String] = [:]
        while p < lines.count {
            let l = lines[p]
            p += 1
            if l.hasPrefix("M  END") { sawEnd = true; break }
            if l.hasPrefix("A  "), let ai = Int(slice(l, 3, 6)), p < lines.count, !lines[p].hasPrefix("M  END") {
                if (1...max(1, na)).contains(ai) { aliases[ai - 1] = String(lines[p]) }
                p += 1
                continue
            }
            if l.hasPrefix("M  RGP") {   // R# atoms without a usable number stay "X"
                let v = tokens(l).dropFirst(3).map { Int($0) ?? 0 }
                for q in stride(from: 0, to: v.count - 1, by: 2) where (1...max(1, na)).contains(v[q]) && v[q + 1] > 0 { groups[v[q] - 1] = v[q + 1] }
                continue
            }
            if l.hasPrefix("M  CHG") || l.hasPrefix("M  RAD") || l.hasPrefix("M  ISO") {
                let t = tokens(l)
                guard t.count >= 3, let n = Int(t[2]), n >= 0, t.count >= 3 + 2 * n else {
                    throw fail(p, "bad \(l.prefix(6)) line")
                }
                for q in 0..<n {
                    guard let ai = Int(t[3 + 2 * q]), let v = boundedInt(t[4 + 2 * q], limit: 9_999), ai >= 1, ai <= na else {
                        throw fail(p, "bad atom entry in \(l.prefix(6))")
                    }
                    if l.hasPrefix("M  CHG") { chg = chg ?? [:]; chg![ai - 1] = v }
                    else if l.hasPrefix("M  ISO") { isotopes = isotopes ?? [:]; isotopes![ai - 1] = v } else { rad[ai - 1] = v }
                }
            }
        }
        guard sawEnd else { throw fail(lines.count, "missing 'M  END' (truncated record?)") }
        for (k, n) in groups where k < na && atoms[k].atomicNumber == 0 { atoms[k].pseudoLabel = "R\(n)" }
        for (k, t) in aliases where k < na { if let l = PseudoLabel.clean(t) { atoms[k].pseudoLabel = l } }
        for (k, a) in isotopes ?? massDifferences where Isotopes.isPossible(a, z: atoms[k].atomicNumber) { atoms[k].isotope = a }
        if let c = chg { chargeSum = c.values.reduce(0, +) } else { chargeSum = atomCharges.reduce(0, +) }
        var unpaired = 0
        if !rad.isEmpty {
            for v in rad.values { if v == 2 { unpaired += 1 } else if v == 3 { unpaired += 2 } }
        } else { unpaired = radicals }
        let props = dataItems(lines, &p)
        var mol = Molecule(atoms: atoms, bonds: bonds, charge: chargeSum, multiplicity: 1 + unpaired, title: title)
        mol.title = title
        mol.normalizeBonds()   // (a bond listed twice counts once)
        return (SDFRecord(molecule: mol, properties: props), p)
    }

    /// Data items ("> <NAME>" blocks) up to and including the "$$$$" terminator; `p` ends after it.
    private static func dataItems(_ lines: [Substring], _ p: inout Int) -> [SDFProperty] {
        var props: [SDFProperty] = []
        while p < lines.count {
            let l = lines[p]
            if l.hasPrefix("$$$$") { p += 1; break }
            if l.hasPrefix(">") {
                guard let lt = l.firstIndex(of: "<"), let gt = l.lastIndex(of: ">"), lt < gt else {
                    // data header without a name: skip it
                    p += 1
                    while p < lines.count, !lines[p].allSatisfy({ $0 == " " }), !lines[p].isEmpty, !lines[p].hasPrefix("$$$$") { p += 1 }
                    continue
                }
                let name = String(l[l.index(after: lt)..<gt])
                p += 1
                var vals: [String] = []
                while p < lines.count, !lines[p].isEmpty, !lines[p].hasPrefix("$$$$") {
                    vals.append(String(lines[p])); p += 1
                }
                props.append(SDFProperty(name: name, value: vals.joined(separator: "\n")))
                continue
            }
            p += 1
        }
        return props
    }

    /// Element of an atom symbol; query and pseudo atoms (R, A, Q, *, L, R#, Pol…) are dummies (0).
    static func atomicNumber(_ sym: String) -> Int {
        if let z = IOElements.atomicNumber(exact: sym) { return z }
        if sym == "D" || sym == "T" { return 1 }   // deuterium, tritium
        return 0
    }

    static func statedIsotope(_ sym: String) -> Int? { sym == "D" ? 2 : sym == "T" ? 3 : nil }

    /// Query bond types: 5 single or double, 6 single or aromatic, 7 double or aromatic, 8 any.
    static func queryBondOrder(_ t: Int) -> BondOrder {
        switch t { case 6, 7: return .aromatic; default: return .single }
    }

    /// V3000 connection table ("M  V30 BEGIN CTAB" … "M  END"), starting after the counts line. Returns the
    /// molecule (charges from CHG=, radicals from RAD=) and the line after "M  END".
    private static func parseV3000(_ lines: [Substring], start: Int) throws -> (Molecule, Int) {
        // Join "M  V30" lines, following "-" continuations.
        var v30: [(line: Int, text: String)] = []
        var p = start
        var pending = ""
        var sawEnd = false
        while p < lines.count {
            let l = lines[p]
            p += 1
            if l.hasPrefix("M  END") { sawEnd = true; break }
            guard l.hasPrefix("M  V30") else { continue }
            var body = String(l.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            if body.hasSuffix("-") {
                body.removeLast()
                pending += body
                continue
            }
            v30.append((p, pending + body))
            pending = ""
        }
        guard sawEnd else { throw fail(lines.count, "missing 'M  END' (truncated V3000 record?)") }
        var atoms: [Atom] = []
        var bonds: [Bond] = []
        var idIndex: [Int: Int] = [:]
        var charge = 0, unpaired = 0
        var block = ""
        for (ln, t) in v30 {
            let up = t.uppercased()
            if up.hasPrefix("BEGIN ") { block = String(up.dropFirst(6)).trimmingCharacters(in: .whitespaces); continue }
            if up.hasPrefix("END ") { block = ""; continue }
            let f = v3000Fields(t)
            switch block {
            case "ATOM":
                guard f.count >= 5, let id = Int(f[0]), let x = Double(f[2]), let y = Double(f[3]), let z = Double(f[4]),
                      x.isFinite, y.isFinite, z.isFinite else { throw fail(ln, "bad V3000 atom line") }
                var sym = f[1]
                if sym.hasPrefix("[") || sym.hasPrefix("NOT[") { sym = "*" }   // atom lists are queries
                idIndex[id] = atoms.count
                atoms.append(Atom(id: atoms.count, atomicNumber: atomicNumber(sym), position: Vec3(x, y, z)))
                atoms[atoms.count - 1].isotope = statedIsotope(sym)
                for kv in f.dropFirst(6) {
                    let parts = kv.split(separator: "=", maxSplits: 1)
                    if parts.count == 2, parts[0].uppercased() == "RGROUPS" {   // RGROUPS=(1 n)
                        let v = parts[1].split(whereSeparator: { "() ".contains($0) }).compactMap { Int($0) }
                        if v.count == 2, v[1] > 0, atoms[atoms.count - 1].atomicNumber == 0 { atoms[atoms.count - 1].pseudoLabel = "R\(v[1])" }
                        continue
                    }
                    guard parts.count == 2, let v = boundedInt(parts[1], limit: 9_999) else { continue }
                    switch parts[0].uppercased() {
                    case "CHG": charge += v
                    case "MASS": if Isotopes.isPossible(v, z: atoms[atoms.count - 1].atomicNumber) { atoms[atoms.count - 1].isotope = v }
                    case "RAD": unpaired += v == 2 ? 1 : v == 3 ? 2 : 0
                    default: break
                    }
                }
            case "BOND":
                guard f.count >= 4, let ty = Int(f[1]), let a1 = Int(f[2]), let a2 = Int(f[3]) else { throw fail(ln, "bad V3000 bond line") }
                guard let i = idIndex[a1], let j = idIndex[a2], i != j else { throw fail(ln, "V3000 bond references an unknown atom") }
                let order: BondOrder
                switch ty { case 1: order = .single; case 2: order = .double; case 3: order = .triple; case 4: order = .aromatic
                default: order = queryBondOrder(ty) }   // 9 coordination and 10 hydrogen bonds are drawn as single
                bonds.append(Bond(i, j, order: order))
            default:
                break   // COUNTS, SGROUP, COLLECTION, 3D… are not needed for the structure
            }
        }
        guard !atoms.isEmpty else { throw fail(start, "V3000 record without atoms") }
        var mol = Molecule(atoms: atoms, bonds: bonds, charge: charge, multiplicity: 1 + unpaired)
        mol.normalizeBonds()
        return (mol, p)
    }

    /// Whitespace-separated V3000 fields; quoted strings and parenthesised lists stay one field.
    static func v3000Fields(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        var depth = 0, quoted = false
        for c in s {
            if c == "\"" { quoted.toggle(); cur.append(c); continue }
            if !quoted { if c == "(" { depth += 1 } else if c == ")" { depth = max(0, depth - 1) } }
            if c == " " && depth == 0 && !quoted {
                if !cur.isEmpty { out.append(cur); cur = "" }
            } else { cur.append(c) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    // MARK: writing

    private static func padL(_ s: String, _ n: Int) -> String {
        s.count >= n ? s : String(repeating: " ", count: n - s.count) + s
    }

    private static func molBlock(_ m: Molecule) -> String {
        var out = m.title.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ") + "\n"
        out += "  MolScope\n\n"
        // V2000 has 3-column counts and atom numbers and 10-column coordinates: anything larger needs V3000.
        let wide = { (v: Double) in v >= 99999.99995 || v <= -9999.99995 }
        if m.atoms.count > 999 || m.bonds.count > 999
            || m.atoms.contains(where: { wide($0.position.x) || wide($0.position.y) || wide($0.position.z) }) {
            return out + v3000Table(m)
        }
        out += padL(String(m.atoms.count), 3) + padL(String(m.bonds.count), 3) + "  0  0  0  0  0  0  0  0999 V2000\n"
        for a in m.atoms {
            let sym = PseudoLabel.mdlSymbol(a) ?? IOElements.symbol(a.atomicNumber)
            out += String(format: "%10.4f%10.4f%10.4f ", a.position.x, a.position.y, a.position.z)
            out += sym.padding(toLength: 3, withPad: " ", startingAt: 0) + " 0  0  0  0  0  0  0  0  0  0  0  0\n"
        }
        for b in m.bonds {
            let t: Int
            switch b.order { case .single: t = 1; case .double: t = 2; case .triple: t = 3; case .aromatic: t = 4 }
            out += padL(String(b.a + 1), 3) + padL(String(b.b + 1), 3) + padL(String(t), 3) + "  0\n"
        }
        out += PseudoLabel.mdlPropertyLines(m)
        if m.charge != 0, !m.atoms.isEmpty {
            let want = m.charge > 0 ? 7 : 8
            let idx = m.atoms.firstIndex { $0.atomicNumber == want } ?? 0
            out += "M  CHG  1 " + padL(String(idx + 1), 3) + " " + padL(String(m.charge), 3) + "\n"
        }
        let unpaired = m.multiplicity - 1
        if unpaired > 0 {
            var entries: [(Int, Int)] = []
            for k in 0..<min(unpaired, m.atoms.count) { entries.append((k + 1, 2)) }
            var q = 0
            while q < entries.count {
                let chunk = entries[q..<min(q + 8, entries.count)]
                out += "M  RAD" + padL(String(chunk.count), 3)
                for (ai, v) in chunk { out += " " + padL(String(ai), 3) + " " + padL(String(v), 3) }
                out += "\n"
                q += 8
            }
        }
        out += "M  END\n"
        return out
    }

    /// V3000 counts line and connection table, with the same charge and radical placement as the V2000 writer.
    private static func v3000Table(_ m: Molecule) -> String {
        var out = "  0  0  0     0  0            999 V3000\n"
        out += "M  V30 BEGIN CTAB\nM  V30 COUNTS \(m.atoms.count) \(m.bonds.count) 0 0 0\nM  V30 BEGIN ATOM\n"
        let charged = m.charge == 0 ? nil : (m.atoms.firstIndex { $0.atomicNumber == (m.charge > 0 ? 7 : 8) } ?? 0)
        for (i, a) in m.atoms.enumerated() {
            // V3000 has R-groups but no aliases: other labels are not written.
            let group = a.atomicNumber == 0 ? a.pseudoLabel.flatMap(PseudoLabel.rGroup) : nil
            out += "M  V30 \(i + 1) \(group != nil ? "R#" : IOElements.symbol(a.atomicNumber)) "
            out += String(format: "%.4f %.4f %.4f", a.position.x, a.position.y, a.position.z) + " 0"
            if let g = group { out += " RGROUPS=(1 \(g))" }
            if let mass = a.isotope { out += " MASS=\(mass)" }
            if i == charged { out += " CHG=\(m.charge)" }
            if i < m.multiplicity - 1 { out += " RAD=2" }
            out += "\n"
        }
        out += "M  V30 END ATOM\n"
        if !m.bonds.isEmpty {
            out += "M  V30 BEGIN BOND\n"
            for (k, b) in m.bonds.enumerated() {
                let t: Int
                switch b.order { case .single: t = 1; case .double: t = 2; case .triple: t = 3; case .aromatic: t = 4 }
                out += "M  V30 \(k + 1) \(t) \(b.a + 1) \(b.b + 1)\n"
            }
            out += "M  V30 END BOND\n"
        }
        return out + "M  V30 END CTAB\nM  END\n"
    }

    /// A single MOL block ending with `M  END`.
    public static func write(_ molecule: Molecule) -> String { molBlock(molecule) }

    public static func writeSDF(_ records: [SDFRecord]) -> String {
        var out = ""
        for r in records {
            out += molBlock(r.molecule)
            for p in r.properties {
                out += "> <\(p.name)>\n"
                let vals = p.value.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
                for v in vals { out += v + "\n" }
                out += "\n"
            }
            out += "$$$$\n"
        }
        return out
    }
}
