import Foundation
import MolCore

/// An extra molecule drawn over the main one (conformers, optimisation frames, docking poses…), with its own
/// opacity and an optional single tint colour. Overlays are display-only: they are not picked or edited.
/// Platform-neutral (the SceneKit renderer draws it in OverlayLayers.swift, the OpenGL one in GL/GLLayers.swift).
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

    /// Opacity clamped to 0…1.
    public var clampedOpacity: Double { max(0, min(1, opacity)) }

    /// Display options for overlays: the main structure's options, but never cartoon (overlays are drawn as
    /// ball-and-stick then) and without the cartoon atom mask.
    public static func baseOptions(_ options: RenderOptions) -> RenderOptions {
        var o = options
        if o.style == .cartoon { o.style = .ballAndStick }
        o.atomMask = .none
        return o
    }

    /// Options for this layer (a tint splits bond colours so bonds take the tint too).
    public func renderOptions(base: RenderOptions) -> RenderOptions {
        var lo = base
        if tint != nil { lo.splitBondColors = true }
        return lo
    }

    /// Per-atom colours: the tint for every atom, or the element colours.
    public func atomColors(options: RenderOptions) -> [RGBA] {
        tint.map { [RGBA](repeating: $0, count: molecule.atoms.count) } ?? RenderMetrics.atomColors(for: molecule, options: options)
    }

    /// Layers that are drawn (visible, with atoms).
    public static func drawn(_ layers: [OverlayLayer]) -> [OverlayLayer] {
        layers.filter { $0.visible && !$0.molecule.atoms.isEmpty }
    }

    /// Positions of every visible overlay atom (for framing the view).
    public static func positions(_ layers: [OverlayLayer]) -> [Vec3] {
        layers.filter(\.visible).flatMap { $0.molecule.atoms.map(\.position) }
    }
}
