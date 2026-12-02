import Foundation
import SceneKit
import MolCore

// `OverlayLayer` (the platform-neutral description of a layer) lives in OverlayLayer.swift.

extension MoleculeRenderer {
    static let overlayRootName = "overlays"

    /// Rebuild the overlay layer nodes (called when the layers or the geometry options change).
    func rebuildOverlayLayers() {
        overlayRoot.childNodes.forEach { $0.removeFromParentNode() }
        overlayRoot.name = Self.overlayRootName
        if overlayRoot.parent == nil { root.addChildNode(overlayRoot) }
        let o = OverlayLayer.baseOptions(options)
        for (k, layer) in overlayLayers.enumerated() where layer.visible && !layer.molecule.atoms.isEmpty {
            let colors = layer.atomColors(options: o)
            let lo = layer.renderOptions(base: o)
            let node = SCNNode()
            node.name = "overlay:\(layer.id.uuidString)"
            node.addChildNode(AtomLayerBuilder.build(molecule: layer.molecule, options: lo, colors: colors, materials: overlayMaterials))
            node.addChildNode(BondLayerBuilder.build(molecule: layer.molecule, options: lo, colors: colors, materials: overlayMaterials))
            node.opacity = CGFloat(layer.clampedOpacity)
            // Translucent layers draw after the opaque main structure so blending sees it.
            node.renderingOrder = 10 + k
            node.enumerateHierarchy { n, _ in n.renderingOrder = 10 + k }
            overlayRoot.addChildNode(node)
        }
        hoverRevision &+= 1
    }

    /// Opacity of the main (editable) structure's atoms, bonds and cartoon.
    func applyPrimaryOpacity() {
        let a = CGFloat(max(0.02, min(1, primaryOpacity)))
        for n in [atomLayer, bondLayer, cartoonLayer] { n.opacity = a }
    }

    /// Positions of every visible overlay atom (for framing the view).
    var overlayPositions: [Vec3] {
        OverlayLayer.positions(overlayLayers)
    }
}
