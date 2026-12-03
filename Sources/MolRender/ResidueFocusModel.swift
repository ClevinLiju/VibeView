import Foundation
import simd
import MolCore
import MolAnalysis

// Platform-neutral part of the protein residue focus (click a water, ligand, residue or ribbon): residue identity,
// neighbour selection, polar contacts, framing and the cartoon mask. Used by the SceneKit renderer
// (ResidueFocus.swift) and the OpenGL renderer (GL/GLFocusSymmetry.swift).

/// Residue identity of an atom (from the PDB/mmCIF records, or the perceived protein residues).
public struct ResidueTag: Sendable, Hashable {
    public var name: String        // "HOH", "GLU", "HEM"
    public var chain: String
    public var seq: Int
    public var atomName: String    // "OE1", "FE" ("" if unknown)
    public init(name: String, chain: String, seq: Int, atomName: String) {
        self.name = name; self.chain = chain; self.seq = seq; self.atomName = atomName
    }
    public var isWater: Bool { ["HOH", "WAT", "H2O", "DOD", "SOL", "TIP", "TIP3", "SPC"].contains(name.uppercased()) }
    /// "HOH 301 · A".
    public var label: String { "\(name) \(seq)" + (chain.isEmpty ? "" : " · \(chain)") }
}

/// A focused residue (water, ligand or amino acid): its atoms, the residues around it shown explicitly, and polar
/// contacts drawn as dashed lines.
public struct ResidueFocus: Sendable, Equatable {
    public var tag: ResidueTag
    public var center: [Int]
    /// Atoms drawn explicitly while focused (centre + neighbouring residues).
    public var shown: Set<Int>
    /// Polar contacts (N/O/S pairs 2.5–3.5 Å) between the centre and its neighbours.
    public var contacts: [Contact]
    public struct Contact: Sendable, Equatable {
        public var a: Int; public var b: Int; public var distance: Double
        public init(a: Int, b: Int, distance: Double) { self.a = a; self.b = b; self.distance = distance }
    }
    public init(tag: ResidueTag, center: [Int], shown: Set<Int>, contacts: [Contact]) {
        self.tag = tag; self.center = center; self.shown = shown; self.contacts = contacts
    }

    /// Status text: "Water · HOH 301 · A · 3 contacts".
    public var summary: String {
        (tag.isWater ? "Water · " : "") + tag.label
            + (contacts.isEmpty ? "" : " · \(contacts.count) contact\(contacts.count == 1 ? "" : "s")")
    }

    /// Colour of the dashed contact lines.
    public static let contactColor = RGBA(0.45, 0.72, 1.0)
    public static let contactRadius = 0.07
}

/// Residue lookup and focus computation over a molecule with optional PDB records and perceived protein structure.
public struct ResidueContext {
    public var molecule: Molecule
    public var records: PDBProteinRecords?
    public var protein: ProteinStructure?
    public init(molecule: Molecule, records: PDBProteinRecords?, protein: ProteinStructure?) {
        self.molecule = molecule; self.records = records; self.protein = protein
    }

    /// Records aligned with the molecule's atoms (first model), if any.
    public var alignedRecords: [PDBProteinRecords.AtomRecord]? {
        guard let m = records?.models.first, m.count == molecule.atoms.count else { return nil }
        return m
    }

    /// Residue identity of atom `i`.
    public func residueTag(of i: Int) -> ResidueTag? {
        residueTag(of: i, aligned: alignedRecords)
    }

    private func residueTag(of i: Int, aligned rec: [PDBProteinRecords.AtomRecord]?) -> ResidueTag? {
        guard i >= 0, i < molecule.atoms.count else { return nil }
        if let rec {
            let r = rec[i]
            return ResidueTag(name: r.resName, chain: r.chainID, seq: r.resSeq, atomName: r.name)
        }
        if let p = protein, p.atomCount == molecule.atoms.count, let res = p.residues.first(where: { $0.atoms.contains(i) }) {
            return ResidueTag(name: res.name, chain: res.chain, seq: res.seq, atomName: molecule.atoms[i].label ?? "")
        }
        return nil
    }

    /// All atoms of the residue containing `i` (records grouping, else perceived residue, else the bonded fragment).
    public func residueAtoms(of i: Int) -> [Int] {
        residueAtoms(of: i, aligned: alignedRecords)
    }

    private func residueAtoms(of i: Int, aligned rec: [PDBProteinRecords.AtomRecord]?) -> [Int] {
        if let rec {
            let r = rec[i]
            return rec.indices.filter { rec[$0].chainID == r.chainID && rec[$0].resSeq == r.resSeq && rec[$0].iCode == r.iCode && rec[$0].resName == r.resName }
        }
        if let p = protein, let res = p.residues.first(where: { $0.atoms.contains(i) }) { return res.atoms }
        return molecule.fragment(containing: i)
    }

    func fallbackTag(_ i: Int) -> ResidueTag? {
        let a = molecule.atoms[i]
        return ResidueTag(name: ElementPalette.symbol(a.atomicNumber), chain: "", seq: i + 1, atomName: "")
    }

    /// Compute the focus around the residue containing atom `i`. Neighbours: residues with a heavy atom within
    /// `radius` Å of a heavy centre atom (waters within contact distance only).
    public func makeFocus(atom i: Int, radius: Double = 4.0) -> ResidueFocus? {
        let rec = alignedRecords
        guard i >= 0, i < molecule.atoms.count, let tag = residueTag(of: i, aligned: rec) ?? fallbackTag(i) else { return nil }
        let center = residueAtoms(of: i, aligned: rec)
        let atoms = molecule.atoms
        let heavyCenter = center.filter { atoms[$0].atomicNumber != 1 }
        let centerSet = Set(center)
        let r2 = radius * radius
        var shown = Set(center)
        var contacts: [ResidueFocus.Contact] = []
        let polar: Set<Int> = [7, 8, 16]
        var seenResidue = Set<Int>()   // representative atom per neighbour residue
        for j in atoms.indices where !centerSet.contains(j) && atoms[j].atomicNumber != 1 {
            let pj = atoms[j].position
            var near = false
            for c in heavyCenter {
                let d2 = simd_distance_squared(pj, atoms[c].position)
                if d2 < r2 { near = true }
                if polar.contains(atoms[j].atomicNumber) && polar.contains(atoms[c].atomicNumber) {
                    let d = d2.squareRoot()
                    if d >= 2.5 && d <= 3.5 { contacts.append(.init(a: c, b: j, distance: d)) }
                }
            }
            guard near, !shown.contains(j) else { continue }
            let isWater = residueTag(of: j, aligned: rec)?.isWater ?? false
            let inContact = contacts.contains(where: { $0.b == j })
            // A focused water shows only the residues it touches; otherwise residues within the radius, and
            // waters only when in contact.
            if (tag.isWater || isWater) && !inContact { continue }
            let res = residueAtoms(of: j, aligned: rec)
            if let rep = res.min(), seenResidue.insert(rep).inserted { shown.formUnion(res) }
        }
        return ResidueFocus(tag: tag, center: center, shown: shown, contacts: contacts)
    }
}

public enum ResidueFocusMath {
    /// Camera framing for a focus: centroid of the centre residue and a radius covering the shown atoms (4…14 Å).
    public static func framing(_ f: ResidueFocus, molecule m: Molecule) -> (center: Vec3, radius: Double) {
        let pts = f.shown.filter { $0 < m.atoms.count }.map { m.atoms[$0].position }
        let c = Geometry.centroid(f.center.filter { $0 < m.atoms.count }.map { m.atoms[$0].position })
        var r = 4.0
        for p in pts { r = max(r, simd_distance(p, c) + 1.2) }
        return (c, min(r, 14))
    }

    /// The cartoon mask with the focus applied: the residue and its neighbours drawn as atoms (heavy atoms; H too
    /// when hydrogens are shown, not for water).
    public static func applyFocus(_ f: ResidueFocus?, to mask: AtomVisibilityMask, molecule m: Molecule,
                                  protein p: ProteinStructure, showHydrogens: Bool) -> AtomVisibilityMask {
        guard let f, mask.state.count == m.atoms.count else { return mask }
        var st = mask.state
        for i in f.shown where i < st.count {
            let isH = m.atoms[i].atomicNumber == 1
            let water = i < p.waterAtoms.count && p.waterAtoms[i]
            if !isH || (showHydrogens && !water) { st[i] = 0 }
        }
        return AtomVisibilityMask(state: st)
    }

    /// Dash pieces of the polar contacts (trimmed to the atom surfaces).
    public static func contactSegments(_ f: ResidueFocus, molecule m: Molecule, options: RenderOptions) -> [BondSegment] {
        var out: [BondSegment] = []
        let color = ResidueFocus.contactColor, radius = ResidueFocus.contactRadius
        for ct in f.contacts where ct.a < m.atoms.count && ct.b < m.atoms.count {
            let a = m.atoms[ct.a].position, b = m.atoms[ct.b].position
            let ra = RenderMetrics.atomRadius(atomicNumber: m.atoms[ct.a].atomicNumber, options: options) * 0.9
            let rb = RenderMetrics.atomRadius(atomicNumber: m.atoms[ct.b].atomicNumber, options: options) * 0.9
            let d = b - a, len = simd_length(d)
            guard len > ra + rb + 0.1 else { continue }
            let u = d / len
            let seg = BondSegment(start: a + u * ra, end: b - u * rb, radius: radius, color: color, dashed: true, bondIndex: -1)
            var dashes = BondGeometry.expandDashes([seg])
            if dashes.count < 3 { dashes = [seg] }
            out += dashes
        }
        return out
    }

    /// CA atom of the cartoon residue drawn under a view point: within `maxDistance` points of its CA, front-most
    /// first, then the closest on screen. `project` returns the view point and a depth (smaller = nearer).
    public static func ribbonResidue(protein p: ProteinStructure, molecule m: Molecule, at point: CGPoint,
                                     maxDistance: Double = 22, depthTolerance: Double = 0.002,
                                     project: (Vec3) -> (point: CGPoint, depth: Double)?) -> Int? {
        guard p.atomCount == m.atoms.count else { return nil }
        var best: (atom: Int, dist: Double, depth: Double)?
        for r in p.residues where r.ca >= 0 && r.ca < m.atoms.count {
            guard let v = project(m.atoms[r.ca].position) else { continue }
            let d = hypot(Double(v.point.x - point.x), Double(v.point.y - point.y))
            guard d < maxDistance else { continue }
            if let b = best {
                if v.depth < b.depth - depthTolerance || (abs(v.depth - b.depth) <= depthTolerance && d < b.dist) { best = (r.ca, d, v.depth) }
            } else { best = (r.ca, d, v.depth) }
        }
        return best?.atom
    }

    /// Name the residue in a hover tooltip ("Water · HOH 301 · A", "GLU 43 · A" with the atom name).
    public static func nameResidue(_ t: inout HoverTooltip, tag: ResidueTag, atomicNumber: Int) {
        guard !t.isEmpty else { return }
        let element = Elements.element(atomicNumber).name
        if tag.isWater { t.title = "Water"; t.subtitle = tag.label }
        else { t.title = tag.label; t.subtitle = tag.atomName.isEmpty ? element : "\(tag.atomName) · \(element)" }
    }

    /// Inspector text for an atom's residue: "Water · HOH 301 · A", "GLU 43 · A · OE1".
    public static func residueDescription(_ tag: ResidueTag) -> String {
        (tag.isWater ? "Water · " : "") + tag.label + (tag.atomName.isEmpty ? "" : " · \(tag.atomName)")
    }
}
