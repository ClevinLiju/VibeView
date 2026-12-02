import Foundation
import SceneKit
import simd
import MolCore
import MolAnalysis

// ResidueTag, ResidueFocus and the focus logic (neighbours, contacts, framing) live in ResidueFocusModel.swift,
// shared with the OpenGL renderer.

extension MoleculeRenderer {
    /// Residue lookup over the current molecule, records and perceived protein.
    var residueContext: ResidueContext {
        ResidueContext(molecule: molecule, records: proteinRecords, protein: protein)
    }

    /// Records aligned with the molecule's atoms (first model), if any.
    var alignedRecords: [PDBProteinRecords.AtomRecord]? { residueContext.alignedRecords }

    /// Residue identity of atom `i`.
    public func residueTag(of i: Int) -> ResidueTag? { residueContext.residueTag(of: i) }

    /// All atoms of the residue containing `i` (records grouping, else perceived residue, else the bonded fragment).
    func residueAtoms(of i: Int) -> [Int] { residueContext.residueAtoms(of: i) }

    /// Compute the focus around the residue containing atom `i`. Neighbours: residues with a heavy atom within
    /// `radius` Å of a heavy centre atom (waters within contact distance only).
    public func makeFocus(atom i: Int, radius: Double = 4.0) -> ResidueFocus? {
        residueContext.makeFocus(atom: i, radius: radius)
    }

    /// Focus on the residue containing atom `i`: show it and its neighbours explicitly, draw contacts, and fly the
    /// camera in. Returns the focus (nil if nothing to focus).
    @discardableResult
    public func focus(onAtom i: Int, animated: Bool = true) -> ResidueFocus? {
        guard let f = makeFocus(atom: i) else { return nil }
        focus = f
        let fr = ResidueFocusMath.framing(f, molecule: molecule)
        camera.fit(center: fr.center, radius: fr.radius, animated: animated)
        return f
    }

    public func clearFocus() { if focus != nil { focus = nil } }

    /// Dashed polar contacts of the focus.
    func rebuildFocusLayer() {
        let layer = SCNNode(); layer.name = "vibeview.focus"
        if let f = focus, !f.contacts.isEmpty {
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = ResidueFocus.contactColor.nsColor
            let unit = SCNCylinder(radius: CGFloat(ResidueFocus.contactRadius), height: 1)
            unit.radialSegmentCount = 8
            unit.firstMaterial = mat
            for s in ResidueFocusMath.contactSegments(f, molecule: molecule, options: options) {
                let n = SCNNode(geometry: unit)
                BondLayerBuilder.place(n, s)
                layer.addChildNode(n)
            }
        }
        replace(&focusLayer, with: layer)
    }
}
