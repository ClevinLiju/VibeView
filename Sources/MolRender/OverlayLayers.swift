import Foundation
import SceneKit
import MolCore

/// An extra molecule drawn over the main one (conformers, optimisation frames, docking poses…), with its own
/// opacity and an optional single tint colour. Overlays are display-only: they are not picked or edited.
public struct OverlayLayer: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var molecule: Molecule
    /// 0…1.
    public var opacity: Double
    /// Draw every atom and bond in this colour (nil: element colours).
    public var tint: RGBA?
    public var visible: Bool
    public init(id: UUID = UUID(), molecule: Molecule, opacity: Double = 0.6, tint: RGBA? = nil, visible: Bool = true) {
        self.id = id; self.molecule = molecule; self.opacity = opacity; self.tint = tint; self.visible = visible
    }
}

extension MoleculeRenderer {
    static let overlayRootName = "overlays"

    /// Rebuild the overlay layer nodes (called when the layers or the geometry options change).
    func rebuildOverlayLayers() {
        overlayRoot.childNodes.forEach { $0.removeFromParentNode() }
        overlayRoot.name = Self.overlayRootName
        if overlayRoot.parent == nil { root.addChildNode(overlayRoot) }
        var o = options
        if o.style == .cartoon { o.style = .ballAndStick }
        o.atomMask = .none
        for (k, layer) in overlayLayers.enumerated() where layer.visible && !layer.molecule.atoms.isEmpty {
            let colors = layer.tint.map { [RGBA](repeating: $0, count: layer.molecule.atoms.count) }
                ?? RenderMetrics.atomColors(for: layer.molecule, options: o)
            var lo = o
            if layer.tint != nil { lo.splitBondColors = true }
            let node = SCNNode()
            node.name = "overlay:\(layer.id.uuidString)"
            node.addChildNode(AtomLayerBuilder.build(molecule: layer.molecule, options: lo, colors: colors, materials: overlayMaterials))
            node.addChildNode(BondLayerBuilder.build(molecule: layer.molecule, options: lo, colors: colors, materials: overlayMaterials))
            node.opacity = CGFloat(max(0, min(1, layer.opacity)))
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
        overlayLayers.filter(\.visible).flatMap { $0.molecule.atoms.map(\.position) }
    }
}
