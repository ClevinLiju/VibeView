import Foundation
import simd
import MolCore

// Platform-neutral part of the symmetry-element overlay: the model, colours, titles and the shapes to draw.
// The SceneKit renderer (SymmetryLayer.swift) and the OpenGL renderer (GL/GLFocusSymmetry.swift) both draw
// `SymmetryOverlay.shapes()`.

/// Symmetry elements drawn over the structure: rotation axes as rods, mirror planes as translucent sheets,
/// improper axes as dashed rods with a small disc, the inversion centre as a sphere.
public struct SymmetryOverlay: Sendable, Equatable {
    public var center: Vec3
    /// Half-size of axes and planes (Å).
    public var radius: Double
    public var elements: [SymmetryElement]
    /// Indices into `elements` to draw.
    public var shown: Set<Int>
    public init(center: Vec3, radius: Double, elements: [SymmetryElement], shown: Set<Int>) {
        self.center = center; self.radius = radius; self.elements = elements; self.shown = shown
    }

    public static let axisColor = RGBA(0.98, 0.62, 0.18)
    public static let planeColor = RGBA(0.33, 0.62, 0.98)
    public static let improperColor = RGBA(0.75, 0.45, 0.95)
    public static let inversionColor = RGBA(0.95, 0.35, 0.55)

    /// Colour of an element in lists and in the view.
    public static func color(of e: SymmetryElement) -> RGBA {
        switch e {
        case .rotation: return axisColor
        case .reflection: return planeColor
        case .improperRotation: return improperColor
        case .inversion, .identity: return inversionColor
        }
    }

    /// Overlay for a detected point group: centred on the centre of mass, sized to the structure, each element
    /// re-fitted to the atoms by least squares (`Symmetry.refined`) so it sits right on a nearly symmetric structure.
    public static func make(molecule m: Molecule, result r: PointGroupResult, shown: Set<Int>) -> SymmetryOverlay? {
        guard !shown.isEmpty, !m.atoms.isEmpty else { return nil }
        let pos = m.atoms.map(\.position)
        let c = Geometry.centerOfMass(pos, masses: m.atoms.map { Elements.element($0.atomicNumber).mass })
        let radius = (pos.map { simd_distance($0, c) }.max() ?? 1) + 0.8
        return SymmetryOverlay(center: c, radius: radius, elements: r.elements.map { Symmetry.refined($0, molecule: m, center: c) },
                               shown: shown)
    }

    /// Elements worth listing (identity left out), with their index in `elements`.
    public static func listed(_ elements: [SymmetryElement]) -> [(index: Int, element: SymmetryElement)] {
        elements.enumerated().filter { if case .identity = $0.element { return false }; return true }.map { ($0.offset, $0.element) }
    }

    // MARK: Shapes

    /// One drawable piece of the overlay. Alphas: 1 = opaque.
    public enum Shape: Sendable, Equatable {
        /// Solid cylinder between two points.
        case rod(start: Vec3, end: Vec3, radius: Double, color: RGBA, alpha: Double)
        case sphere(center: Vec3, radius: Double, color: RGBA, alpha: Double)
        /// Flat disc through `center` perpendicular to `normal` (thickness `height`).
        case disc(center: Vec3, normal: Vec3, radius: Double, height: Double, color: RGBA, alpha: Double)
        /// Torus rim around `normal`.
        case ring(center: Vec3, normal: Vec3, radius: Double, pipeRadius: Double, color: RGBA, alpha: Double)
    }

    /// The pieces to draw for the shown elements (same sizes on macOS and Linux).
    public func shapes() -> [Shape] {
        var out: [Shape] = []
        let c = center
        for (k, e) in elements.enumerated() where shown.contains(k) {
            switch e {
            case .identity: continue
            case .inversion:
                out.append(.sphere(center: c, radius: 0.18, color: Self.inversionColor, alpha: 1))
            case .rotation(let axis, let order):
                out += Self.rod(c, axis, length: 2 * radius + 1.0, radius: order >= 3 ? 0.07 : 0.05, color: Self.axisColor, dashed: false)
            case .improperRotation(let axis, _):
                out += Self.rod(c, axis, length: 2 * radius + 1.6, radius: 0.045, color: Self.improperColor, dashed: true)
                out.append(.disc(center: c, normal: Self.unit(axis), radius: 0.6, height: 0.02, color: Self.improperColor, alpha: 0.35))
            case .reflection(let normal):
                // A round disc (the plane through the centre) with a crisp rim so it reads at any angle.
                let r = radius + 0.4
                let n = Self.unit(normal)
                out.append(.disc(center: c, normal: n, radius: r, height: 0.005, color: Self.planeColor, alpha: 0.22))
                out.append(.ring(center: c, normal: n, radius: r, pipeRadius: 0.025, color: Self.planeColor, alpha: 0.9))
            }
        }
        return out
    }

    static func unit(_ v: Vec3) -> Vec3 { simd_length(v) > 1e-12 ? simd_normalize(v) : Vec3(0, 0, 1) }

    /// An axis rod through `c`: solid with spherical end caps, or dashed (0.3 Å dashes, 0.2 Å gaps).
    static func rod(_ c: Vec3, _ axis: Vec3, length: Double, radius: Double, color: RGBA, dashed: Bool) -> [Shape] {
        let u = unit(axis)
        if !dashed {
            var out: [Shape] = [.rod(start: c - u * (length / 2), end: c + u * (length / 2), radius: radius, color: color, alpha: 1)]
            for sgn in [-1.0, 1.0] { out.append(.sphere(center: c + u * (sgn * length / 2), radius: radius * 1.8, color: color, alpha: 1)) }
            return out
        }
        var out: [Shape] = []
        let dash = 0.3, gap = 0.2
        var t = -length / 2
        while t < length / 2 {
            let l = min(dash, length / 2 - t)
            out.append(.rod(start: c + u * t, end: c + u * (t + l), radius: radius, color: color, alpha: 1))
            t += dash + gap
        }
        return out
    }
}

public extension SymmetryElement {
    /// "C3 axis", "σ mirror plane", "S4 improper axis", "i inversion centre", relative to the principal axis.
    func title(principal: Vec3?) -> String {
        switch self {
        case .identity: return "E identity"
        case .inversion: return "i  inversion centre"
        case .rotation(_, let order): return order == 0 ? "C∞ axis" : "C\(order) axis"
        case .improperRotation(_, let order): return "S\(order) improper axis"
        case .reflection(let n):
            guard let p = principal, simd_length(p) > 1e-9 else { return "σ mirror plane" }
            let c = abs(simd_dot(simd_normalize(n), simd_normalize(p)))
            if c > 0.98 { return "σh mirror plane" }
            if c < 0.05 { return "σv mirror plane" }
            return "σ mirror plane"
        }
    }
}
