import Foundation
import MolSIMD
import MolCore

// Periodic structures: VASP POSCAR/CONTCAR and small-molecule (crystallographic) CIF. Both give a Molecule with a
// `cell`. Written from the VASP and IUCr CIF format descriptions.

// MARK: - VASP POSCAR / CONTCAR

public enum POSCARFormat {
    private static func fail(_ line: Int?, _ msg: String) -> MolIOError { .parse(format: "POSCAR", line: line, message: msg) }

    /// True for a file named POSCAR, CONTCAR (optionally with a suffix such as POSCAR_relaxed) or *.vasp / *.poscar.
    public static func matchesFileName(_ name: String) -> Bool {
        let u = name.uppercased()
        let ext = (name as NSString).pathExtension.lowercased()
        return u.hasPrefix("POSCAR") || u.hasPrefix("CONTCAR") || ext == "vasp" || ext == "poscar"
    }

    /// Content check: scale line, three lattice vectors, then counts (VASP 4) or symbols + counts (VASP 5).
    public static func looksLikePOSCAR(_ text: String) -> Bool {
        let lines = splitLines(String(text.prefix(4096)))
        guard lines.count >= 8 else { return false }
        let scale = tokens(lines[1])
        guard (scale.count == 1 || scale.count == 3), scale.allSatisfy({ parseFortranDouble($0) != nil }) else { return false }
        for k in 2...4 {
            let t = tokens(lines[k])
            guard t.count >= 3, t.prefix(3).allSatisfy({ parseFortranDouble($0) != nil }) else { return false }
        }
        let l5 = tokens(lines[5])
        guard !l5.isEmpty else { return false }
        if l5.allSatisfy({ Int($0) != nil }) { return true }
        let l6 = tokens(lines[6])
        return l5.allSatisfy({ IOElements.atomicNumber(exact: String($0.split(separator: "/").first ?? $0)) != nil })
            && !l6.isEmpty && l6.allSatisfy({ Int($0) != nil })
    }

    public static func parse(_ text: String) throws -> Molecule {
        let lines = splitLines(text)
        guard lines.count >= 8 else { throw fail(nil, "too short for a POSCAR file") }
        let title = lines[0].trimmingCharacters(in: .whitespaces)
        let sc = tokens(lines[1]).compactMap { parseFortranDouble($0) }
        guard sc.count == 1 || sc.count == 3 else { throw fail(2, "expected the scaling factor") }
        var vecs: [Vec3] = []
        for k in 2...4 {
            let t = tokens(lines[k]).compactMap { parseFortranDouble($0) }
            guard t.count >= 3 else { throw fail(k + 1, "expected a lattice vector") }
            vecs.append(Vec3(t[0], t[1], t[2]))
        }
        // Scaling: one positive factor, a negative target volume, or three per-axis factors.
        var scaleVec = Vec3(1, 1, 1)
        if sc.count == 3 { scaleVec = Vec3(sc[0], sc[1], sc[2]) }
        else if sc[0] < 0 {
            let v0 = abs(simd_dot(vecs[0], simd_cross(vecs[1], vecs[2])))
            guard v0 > 0 else { throw fail(2, "zero cell volume") }
            scaleVec = Vec3(repeating: cbrt(-sc[0] / v0))
        } else { scaleVec = Vec3(repeating: sc[0]) }
        vecs = vecs.map { $0 * scaleVec }
        let cell = UnitCell(a: vecs[0], b: vecs[1], c: vecs[2])

        var i = 5
        var symbols: [String] = []
        if !tokens(lines[i]).allSatisfy({ Int($0) != nil }) {
            // VASP 5: element line ("Si", or POTCAR-style "Fe_pv" / "O/abc123")
            symbols = tokens(lines[i]).map { String($0.split(separator: "/").first ?? $0).split(separator: "_").first.map(String.init) ?? String($0) }
            i += 1
        }
        let counts = tokens(lines[i]).compactMap { Int($0) }
        guard !counts.isEmpty, counts.allSatisfy({ (0...10_000_000).contains($0) }) else { throw fail(i + 1, "expected atom counts") }
        if symbols.isEmpty {
            // VASP 4: symbols are conventionally on the title line.
            let t = tokens(lines[0]).map(String.init).filter { IOElements.atomicNumber(exact: $0) != nil }
            guard t.count >= counts.count else { throw fail(i + 1, "no element names (VASP 4 file without symbols in the title)") }
            symbols = Array(t.prefix(counts.count))
        }
        guard symbols.count == counts.count else { throw fail(i + 1, "\(symbols.count) element names but \(counts.count) counts") }
        i += 1
        guard i < lines.count else { throw fail(i, "missing coordinate mode") }
        if lines[i].trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("s") { i += 1 }   // Selective dynamics
        guard i < lines.count else { throw fail(i, "missing coordinate mode") }
        let mode = lines[i].trimmingCharacters(in: .whitespaces).lowercased()
        let cartesian = mode.hasPrefix("c") || mode.hasPrefix("k")
        i += 1

        var atoms: [Atom] = []
        for (s, n) in zip(symbols, counts) {
            guard let z = IOElements.atomicNumber(exact: s) ?? IOElements.atomicNumber(label: s) else { throw fail(nil, "unknown element '\(s)'") }
            for _ in 0..<n {
                guard i < lines.count else { throw fail(lines.count, "expected \(counts.reduce(0, +)) positions") }
                let t = tokens(lines[i]).compactMap { parseFortranDouble($0) }
                guard t.count >= 3 else { throw fail(i + 1, "bad position") }
                let p = Vec3(t[0], t[1], t[2])
                atoms.append(Atom(id: atoms.count, atomicNumber: z, position: cartesian ? p * scaleVec : cell.cartesian(p)))
                i += 1
            }
        }
        return Molecule(atoms: atoms, title: title, cell: cell)
    }

    /// VASP 5 POSCAR in direct (fractional) coordinates, atoms grouped by element in order of first appearance.
    /// A structure without a cell gets a box 10 Å larger than the molecule.
    public static func write(_ m: Molecule) -> String {
        let cell = m.cell ?? boxCell(m)
        var order: [Int] = []
        for a in m.atoms where !order.contains(a.atomicNumber) { order.append(a.atomicNumber) }
        let title = m.title.isEmpty ? m.formula : m.title
        var out = title.replacingOccurrences(of: "\n", with: " ") + "\n   1.0\n"
        for v in [cell.a, cell.b, cell.c] { out += String(format: " %15.10f %15.10f %15.10f\n", v.x, v.y, v.z) }
        out += order.map { "  " + IOElements.symbol($0) }.joined() + "\n"
        out += order.map { z in "  \(m.atoms.filter { $0.atomicNumber == z }.count)" }.joined() + "\n"
        out += "Direct\n"
        // Shift a boxed molecule to the middle of its box.
        let shift = m.cell == nil ? (cell.a + cell.b + cell.c) / 2 - Geometry.centroid(m.atoms.map(\.position)) : Vec3(0, 0, 0)
        for z in order {
            for a in m.atoms where a.atomicNumber == z {
                let f = cell.fractional(a.position + shift)
                out += String(format: " %15.10f %15.10f %15.10f\n", f.x, f.y, f.z)
            }
        }
        return out
    }

    static func boxCell(_ m: Molecule) -> UnitCell {
        let p = m.atoms.map(\.position)
        guard let first = p.first else { return UnitCell(a: Vec3(10, 0, 0), b: Vec3(0, 10, 0), c: Vec3(0, 0, 10)) }
        var lo = first, hi = first
        for q in p { lo = simd_min(lo, q); hi = simd_max(hi, q) }
        let d = hi - lo + Vec3(repeating: 10)
        return UnitCell(a: Vec3(d.x, 0, 0), b: Vec3(0, d.y, 0), c: Vec3(0, 0, d.z))
    }
}

// MARK: - Small-molecule CIF

public enum CrystalCIFFormat {
    private static func fail(_ msg: String) -> MolIOError { .parse(format: "CIF", line: nil, message: msg) }

    /// A crystallographic CIF (`_cell_length_a`, fractional `_atom_site_fract_x`), as opposed to PDBx/mmCIF
    /// (dotted names such as `_atom_site.Cartn_x`).
    public static func looksLikeCrystalCIF(_ text: String) -> Bool {
        text.contains("_cell_length_a") && (text.contains("_atom_site_fract_x") || !text.contains("_atom_site."))
    }

    /// Reads the first data block: the cell, the symmetry operations and the atom sites, expanded to the full cell.
    public static func parse(_ text: String) throws -> Molecule {
        let (items, loops, title) = scan(text)
        func num(_ k: String) -> Double? { items[k].flatMap(value) }
        guard let a = num("_cell_length_a"), let b = num("_cell_length_b"), let c = num("_cell_length_c") else {
            throw fail("no cell lengths (_cell_length_a/b/c)")
        }
        let al = num("_cell_angle_alpha") ?? 90, be = num("_cell_angle_beta") ?? 90, ga = num("_cell_angle_gamma") ?? 90
        let cell = UnitCell(a: a, b: b, c: c, alpha: al, beta: be, gamma: ga)
        guard a > 0, b > 0, c > 0, cell.volume > 1e-6 else { throw fail("impossible cell parameters") }

        // Symmetry operations (old and new tag names); identity when none are given.
        var ops: [SymOp] = [SymOp.identity]
        let opKeys = ["_symmetry_equiv_pos_as_xyz", "_space_group_symop_operation_xyz", "_symmetry_equiv.pos_as_xyz", "_space_group_symop.operation_xyz"]
        if let loop = loops.first(where: { l in opKeys.contains(where: { l.columns[$0] != nil }) }),
           let col = opKeys.compactMap({ loop.columns[$0] }).first {
            let parsed = loop.rows.compactMap { SymOp(String($0[col])) }
            if !parsed.isEmpty { ops = parsed }
        } else if let one = opKeys.compactMap({ items[$0] }).first, let op = SymOp(one) {
            ops = [op]
        }

        guard let sites = loops.first(where: { $0.columns["_atom_site_fract_x"] != nil }) else {
            throw fail("no atom sites (_atom_site_fract_x)")
        }
        let cx = sites.columns["_atom_site_fract_x"]!
        guard let cy = sites.columns["_atom_site_fract_y"], let cz = sites.columns["_atom_site_fract_z"] else { throw fail("incomplete atom site coordinates") }
        let cType = sites.columns["_atom_site_type_symbol"], cLabel = sites.columns["_atom_site_label"]

        let cOcc = sites.columns["_atom_site_occupancy"], cGroup = sites.columns["_atom_site_disorder_group"], cPart = sites.columns["_atom_site_disorder_assembly"]
        let cU = sites.columns["_atom_site_u_iso_or_equiv"], cB = sites.columns["_atom_site_b_iso_or_equiv"]
        let tensors = displacements(loops, cell: cell)
        func code(_ s: String) -> String? { s == "." || s == "?" || s.isEmpty ? nil : s }

        var asym: [CrystalSites.Site] = []
        for r in sites.rows {
            guard let x = value(r[cx]), let y = value(r[cy]), let zc = value(r[cz]) else { continue }
            let label = cLabel.map { r[$0] }
            let sym = cType.map { r[$0] } ?? label ?? ""
            let deuterium = cType == nil ? nil : ["D", "T"].firstIndex(of: String(sym.prefix { $0.isLetter }).uppercased())
            guard let z = deuterium != nil ? 1 : element(sym) ?? label.flatMap(element), z > 0 else { continue }
            var s = CrystalSites.Site(z: z, frac: Vec3(x, y, zc), label: label)
            s.isotope = deuterium.map { $0 + 2 }
            s.occupancy = cOcc.flatMap { value(r[$0]) }.flatMap { (0...1.5).contains($0) ? $0 : nil }
            if let g = cGroup.flatMap({ code(r[$0]) }) {
                // A number, or a letter (A, B: 1, 2).
                s.group = Int(g).flatMap { (-9999...9999).contains($0) ? $0 : nil } ?? g.uppercased().unicodeScalars.first.flatMap { ("A"..."Z").contains($0) ? Int($0.value) - 64 : nil } ?? 0
            }
            s.assembly = cPart.flatMap { code(r[$0]) }
            let iso = cU.flatMap { value(r[$0]) } ?? cB.flatMap { value(r[$0]) }.map { $0 / (8 * Double.pi * Double.pi) }
            s.u = label.flatMap { tensors[$0] } ?? iso.flatMap { $0 > 0 && $0 < 100 ? [$0] : nil }
            asym.append(s)
        }
        guard !asym.isEmpty else { throw fail("no readable atom sites") }

        guard asym.allSatisfy({ s in (0..<3).allSatisfy { abs(s.frac[$0]) < 1e6 } }), asym.count * ops.count <= 5_000_000 else { throw fail("impossible atom sites") }
        let (atoms, disorder) = CrystalSites.build(asym, ops: ops, cell: cell)
        let name = items["_chemical_name_common"] ?? items["_chemical_name_systematic"] ?? items["_chemical_formula_sum"] ?? title
        var m = Molecule(atoms: atoms, title: name.trimmingCharacters(in: .whitespacesAndNewlines), cell: cell)
        m.disorder = disorder
        return m
    }

    /// The anisotropic displacement tensors by site label, in fractional coordinates: from Uij, Bij = 8π²Uij or βij.
    private static func displacements(_ loops: [Loop], cell: UnitCell) -> [String: [Double]] {
        guard let loop = loops.first(where: { $0.columns["_atom_site_aniso_label"] != nil }), let cLabel = loop.columns["_atom_site_aniso_label"] else { return [:] }
        let ij = ["11", "22", "33", "12", "13", "23"], pi2 = Double.pi * Double.pi
        for (kind, scale) in [("u", 1), ("b", 1 / (8 * pi2)), ("beta", 1 / (2 * pi2))] {
            let columns = ij.compactMap { loop.columns["_atom_site_aniso_\(kind)_\($0)"] }
            guard columns.count == 6 else { continue }
            var out: [String: [Double]] = [:]
            for r in loop.rows {
                let u = columns.compactMap { value(r[$0]) }.filter { abs($0) < 1e4 }.map { $0 * scale }
                guard u.count == 6, u.contains(where: { $0 != 0 }) else { continue }
                out[r[cLabel]] = kind == "beta" ? u : Displacement.fractional(cif: u, cell: cell)
            }
            return out
        }
        return [:]
    }

    /// P1 CIF of the structure (every atom written as its own site). A structure without a cell is boxed.
    public static func write(_ m: Molecule) -> String {
        let cell = m.cell ?? POSCARFormat.boxCell(m)
        let l = cell.lengths, g = cell.angles
        // Fractional coordinates don't depend on how the lattice is oriented, so the parameters alone describe it.
        let name = (m.title.isEmpty ? m.formula : m.title).replacingOccurrences(of: "\n", with: " ")
        let block = String(name.filter { $0.isLetter || $0.isNumber || $0 == "_" }.prefix(40))
        var out = "data_\(block.isEmpty ? "vibeview" : block)\n"
        out += "_chemical_name_common '\(name.replacingOccurrences(of: "'", with: ""))'\n"
        out += String(format: "_cell_length_a %.5f\n_cell_length_b %.5f\n_cell_length_c %.5f\n", l.x, l.y, l.z)
        out += String(format: "_cell_angle_alpha %.4f\n_cell_angle_beta %.4f\n_cell_angle_gamma %.4f\n", g.x, g.y, g.z)
        out += "_symmetry_space_group_name_H-M 'P 1'\nloop_\n_symmetry_equiv_pos_as_xyz\n'x, y, z'\n"
        out += "loop_\n_atom_site_label\n_atom_site_type_symbol\n_atom_site_fract_x\n_atom_site_fract_y\n_atom_site_fract_z\n"
        // What a crystal structure says beyond the positions, when it does.
        let partial = m.atoms.contains { $0.occupancy != nil || $0.disorder != nil }, thermal = m.cell != nil && m.atoms.contains { $0.displacement != nil }
        if partial { out += "_atom_site_occupancy\n_atom_site_disorder_assembly\n_atom_site_disorder_group\n" }
        if thermal { out += "_atom_site_U_iso_or_equiv\n_atom_site_adp_type\n" }
        var tensors = ""
        let shift = m.cell == nil ? (cell.a + cell.b + cell.c) / 2 - Geometry.centroid(m.atoms.map(\.position)) : Vec3(0, 0, 0)
        var perElement: [Int: Int] = [:]
        for a in m.atoms {
            let sym = IOElements.symbol(a.atomicNumber)
            perElement[a.atomicNumber, default: 0] += 1
            let f = cell.fractional(a.position + shift)
            let label = "\(sym)\(perElement[a.atomicNumber]!)"
            out += String(format: "%@ %@ %.6f %.6f %.6f", label, sym, f.x, f.y, f.z)
            if partial {
                out += a.occupancy.map { String(format: " %.4f", $0) } ?? " 1"
                out += a.disorder.map { " \($0.assembly + 1) \($0.component + 1)" } ?? " . ."
            }
            if thermal {
                out += a.displacement.map { String(format: " %.5f %@", Displacement.equivalent($0), $0.count == 6 ? "Uani" : "Uiso") } ?? " ? ."
                if let u = a.displacement, u.count == 6 { tensors += label + Displacement.cif(cartesian: u, cell: cell).map { String(format: " %.5f", $0) }.joined() + "\n" }
            }
            out += "\n"
        }
        if !tensors.isEmpty {
            out += "loop_\n_atom_site_aniso_label\n" + ["11", "22", "33", "12", "13", "23"].map { "_atom_site_aniso_U_\($0)\n" }.joined() + tensors
        }
        return out
    }

    // MARK: helpers

    /// "5.4307(2)" → 5.4307; "." and "?" (unknown) → nil.
    static func value(_ s: String) -> Double? {
        var t = s
        if let p = t.firstIndex(of: "(") { t = String(t[..<p]) }
        return parseFortranDouble(t)
    }

    /// "O2-" → O, "Fe3+" → Fe, "C12A" → C, "Cl1" → Cl, "CL" → Cl.
    static func element(_ raw: String) -> Int? {
        let letters = String(raw.prefix { $0.isLetter })
        guard !letters.isEmpty else { return nil }
        if letters.count >= 2 {
            let two = letters.prefix(1).uppercased() + letters.dropFirst().prefix(1).lowercased()
            // "CA" in a type_symbol is calcium; in a label like "CA1" it is usually carbon A. Prefer two letters
            // when the second is written lower case (as element symbols are) or the label has no digits.
            let secondLower = letters.dropFirst().first?.isLowercase ?? false
            if let z = Elements.atomicNumber(symbol: two), secondLower || letters.count == raw.count || raw.contains(where: { "+-".contains($0) }) { return z }
        }
        return Elements.atomicNumber(symbol: letters.prefix(1).uppercased())
    }

    struct Loop { var columns: [String: Int]; var rows: [[String]] }

    /// Tokenises the first data block into single items and loops (CIF 1.1 lexical rules: quotes, ; text fields, #).
    static func scan(_ text: String) -> (items: [String: String], loops: [Loop], title: String) {
        var toks: [String] = []
        var title = ""
        var blocks = 0
        var inText = false
        var textBuf = ""
        for raw in splitLines(text) {
            let line = String(raw)
            if inText {
                if line.hasPrefix(";") { toks.append(textBuf); textBuf = ""; inText = false } else { textBuf += (textBuf.isEmpty ? "" : "\n") + line }
                continue
            }
            if line.hasPrefix(";") { inText = true; textBuf = String(line.dropFirst()); continue }
            var i = line.startIndex
            while i < line.endIndex {
                let ch = line[i]
                if ch == " " || ch == "\t" { i = line.index(after: i); continue }
                if ch == "#" { break }
                if ch == "'" || ch == "\"" {
                    // A quote ends only where it is followed by whitespace or the end of the line.
                    var j = line.index(after: i)
                    while j < line.endIndex {
                        let nx = line.index(after: j)
                        if line[j] == ch && (nx == line.endIndex || line[nx] == " " || line[nx] == "\t") { break }
                        j = nx
                    }
                    toks.append(String(line[line.index(after: i)..<j]))
                    i = j < line.endIndex ? line.index(after: j) : j
                    continue
                }
                var j = i
                while j < line.endIndex, line[j] != " ", line[j] != "\t" { j = line.index(after: j) }
                let w = String(line[i..<j])
                if w.lowercased().hasPrefix("data_") {
                    blocks += 1
                    if blocks > 1 { return assemble(toks, title) }
                    title = String(w.dropFirst(5))
                } else { toks.append(w) }
                i = j
            }
        }
        return assemble(toks, title)
    }

    private static func assemble(_ toks: [String], _ title: String) -> (items: [String: String], loops: [Loop], title: String) {
        var items: [String: String] = [:]
        var loops: [Loop] = []
        var k = 0
        func isTag(_ s: String) -> Bool { s.hasPrefix("_") }
        while k < toks.count {
            let t = toks[k]
            if t.lowercased() == "loop_" {
                k += 1
                var cols: [String] = []
                while k < toks.count, isTag(toks[k]) { cols.append(toks[k].lowercased()); k += 1 }
                var vals: [String] = []
                while k < toks.count, !isTag(toks[k]), toks[k].lowercased() != "loop_" { vals.append(toks[k]); k += 1 }
                guard !cols.isEmpty else { continue }
                var rows: [[String]] = []
                var r = 0
                while r + cols.count <= vals.count { rows.append(Array(vals[r..<(r + cols.count)])); r += cols.count }
                var map: [String: Int] = [:]
                for (n, cname) in cols.enumerated() { map[cname] = n }
                loops.append(Loop(columns: map, rows: rows))
            } else if isTag(t) {
                if k + 1 < toks.count, !isTag(toks[k + 1]), toks[k + 1].lowercased() != "loop_" {
                    items[t.lowercased()] = toks[k + 1]; k += 2
                } else { k += 1 }
            } else { k += 1 }
        }
        return (items, loops, title)
    }
}

/// A symmetry operation "x, y, z" / "-x+1/2, y, -z" as a rotation (rows) plus translation, in fractional space.
struct SymOp {
    var rot: simd_double3x3
    var trans: Vec3

    static let identity = SymOp(rot: matrix_identity_double3x3, trans: .zero)

    init(rot: simd_double3x3, trans: Vec3) { self.rot = rot; self.trans = trans }

    init?(_ s: String) {
        var text = s.trimmingCharacters(in: .whitespaces)
        // Some files number the operation: "1 x,y,z"
        if let sp = text.firstIndex(of: " "), Int(text[..<sp]) != nil { text = String(text[sp...]) }
        let parts = text.lowercased().replacingOccurrences(of: " ", with: "").split(separator: ",")
        guard parts.count == 3 else { return nil }
        var rows: [Vec3] = []
        var t = Vec3.zero
        for (k, p) in parts.enumerated() {
            var row = Vec3.zero
            var sign = 1.0
            var numBuf = ""
            func flushNumber() -> Bool {
                guard !numBuf.isEmpty else { return true }
                let v: Double?
                if let sl = numBuf.firstIndex(of: "/") {
                    let n = Double(numBuf[..<sl]), d = Double(numBuf[numBuf.index(after: sl)...])
                    v = (n != nil && d != nil && d! != 0) ? n! / d! : nil
                } else { v = Double(numBuf) }
                guard let v else { return false }
                t[k] += sign * v
                numBuf = ""
                return true
            }
            for ch in p {
                switch ch {
                case "+", "-":
                    guard flushNumber() else { return nil }
                    sign = ch == "-" ? -1 : 1
                case "x", "y", "z":
                    // "2x" style coefficients are rare; treat a pending number as the coefficient.
                    let coeff = numBuf.isEmpty ? 1.0 : (Double(numBuf) ?? 1)
                    numBuf = ""
                    row[ch == "x" ? 0 : ch == "y" ? 1 : 2] += sign * coeff
                    sign = 1
                case "0"..."9", ".", "/":
                    numBuf.append(ch)
                case "*":
                    continue
                default:
                    return nil
                }
            }
            guard flushNumber() else { return nil }
            rows.append(row)
        }
        // simd matrices are column-major: build from rows via transpose.
        rot = simd_double3x3(rows: rows)
        trans = t
    }

    func apply(_ f: Vec3) -> Vec3 { rot * f + trans }
}
