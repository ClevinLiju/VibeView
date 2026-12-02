import Foundation
import SceneKit
import simd
import MolCore
import MolAnalysis

/// Residue identity of an atom (from the PDB/mmCIF records, or the perceived protein residues).
public struct ResidueTag: Sendable, Hashable {
    public var name: String        // "HOH", "GLU", "HEM"
    public var chain: String
    public var seq: Int
    public var atomName: String    // "OE1", "FE" ("" if unknown)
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
    public struct Contact: Sendable, Equatable { public var a: Int; public var b: Int; public var distance: Double }
}

extension MoleculeRenderer {
    /// Records aligned with the molecule's atoms (first model), if any.
    var alignedRecords: [PDBProteinRecords.AtomRecord]? {
        guard let m = proteinRecords?.models.first, m.count == molecule.atoms.count else { return nil }
        return m
    }

    /// Residue identity of atom `i`.
    public func residueTag(of i: Int) -> ResidueTag? {
        guard i >= 0, i < molecule.atoms.count else { return nil }
        if let rec = alignedRecords {
            let r = rec[i]
            return ResidueTag(name: r.resName, chain: r.chainID, seq: r.resSeq, atomName: r.name)
        }
        if let p = protein, p.atomCount == molecule.atoms.count, let res = p.residues.first(where: { $0.atoms.contains(i) }) {
            return ResidueTag(name: res.name, chain: res.chain, seq: res.seq, atomName: molecule.atoms[i].label ?? "")
        }
        return nil
    }

    /// All atoms of the residue containing `i` (records grouping, else perceived residue, else the bonded fragment).
    func residueAtoms(of i: Int) -> [Int] {
        if let rec = alignedRecords {
            let r = rec[i]
            return rec.indices.filter { rec[$0].chainID == r.chainID && rec[$0].resSeq == r.resSeq && rec[$0].iCode == r.iCode && rec[$0].resName == r.resName }
        }
        if let p = protein, let res = p.residues.first(where: { $0.atoms.contains(i) }) { return res.atoms }
        return molecule.fragment(containing: i)
    }

    /// Compute the focus around the residue containing atom `i`. Neighbours: residues with a heavy atom within
    /// `radius` Å of a heavy centre atom (waters within contact distance only).
    public func makeFocus(atom i: Int, radius: Double = 4.0) -> ResidueFocus? {
        guard i >= 0, i < molecule.atoms.count, let tag = residueTag(of: i) ?? fallbackTag(i) else { return nil }
        let center = residueAtoms(of: i)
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
            let isWater = residueTag(of: j)?.isWater ?? false
            let inContact = contacts.contains(where: { $0.b == j })
            // A focused water shows only the residues it touches; otherwise residues within the radius, and
            // waters only when in contact.
            if (tag.isWater || isWater) && !inContact { continue }
            let res = residueAtoms(of: j)
            if let rep = res.min(), seenResidue.insert(rep).inserted { shown.formUnion(res) }
        }
        return ResidueFocus(tag: tag, center: center, shown: shown, contacts: contacts)
    }

    private func fallbackTag(_ i: Int) -> ResidueTag? {
        let a = molecule.atoms[i]
        return ResidueTag(name: ElementPalette.symbol(a.atomicNumber), chain: "", seq: i + 1, atomName: "")
    }

    /// Focus on the residue containing atom `i`: show it and its neighbours explicitly, draw contacts, and fly the
    /// camera in. Returns the focus (nil if nothing to focus).
    @discardableResult
    public func focus(onAtom i: Int, animated: Bool = true) -> ResidueFocus? {
        guard let f = makeFocus(atom: i) else { return nil }
        focus = f
        let pts = f.shown.map { molecule.atoms[$0].position }
        let c = Geometry.centroid(f.center.map { molecule.atoms[$0].position })
        var r = 4.0
        for p in pts { r = max(r, simd_distance(p, c) + 1.2) }
        camera.fit(center: c, radius: min(r, 14), animated: animated)
        return f
    }

    public func clearFocus() { if focus != nil { focus = nil } }

    /// Dashed polar contacts of the focus.
    func rebuildFocusLayer() {
        let layer = SCNNode(); layer.name = "vibeview.focus"
        if let f = focus, !f.contacts.isEmpty {
            let color = RGBA(0.45, 0.72, 1.0)
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = color.nsColor
            let unit = SCNCylinder(radius: 0.07, height: 1)
            unit.radialSegmentCount = 8
            unit.firstMaterial = mat
            for ct in f.contacts {
                let a = molecule.atoms[ct.a].position, b = molecule.atoms[ct.b].position
                let ra = RenderMetrics.atomRadius(atomicNumber: molecule.atoms[ct.a].atomicNumber, options: options) * 0.9
                let rb = RenderMetrics.atomRadius(atomicNumber: molecule.atoms[ct.b].atomicNumber, options: options) * 0.9
                let d = b - a, len = simd_length(d)
                guard len > ra + rb + 0.1 else { continue }
                let u = d / len
                let seg = BondSegment(start: a + u * ra, end: b - u * rb, radius: 0.07, color: color, dashed: true, bondIndex: -1)
                var dashes = BondGeometry.expandDashes([seg])
                if dashes.count < 3 { dashes = [seg] }
                for s in dashes {
                    let n = SCNNode(geometry: unit)
                    BondLayerBuilder.place(n, s)
                    layer.addChildNode(n)
                }
            }
        }
        replace(&focusLayer, with: layer)
    }
}
