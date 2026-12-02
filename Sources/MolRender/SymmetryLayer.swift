import Foundation
import SceneKit
import simd
import MolCore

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
}

extension MoleculeRenderer {
    func rebuildSymmetryLayer() {
        let layer = SCNNode(); layer.name = "vibeview.symmetry"
        defer { replace(&symmetryLayer, with: layer) }
        guard let s = symmetryOverlay else { return }
        func material(_ c: RGBA, alpha: Double) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = c.withAlpha(alpha).nsColor
            m.isDoubleSided = true
            m.writesToDepthBuffer = alpha > 0.9
            m.blendMode = .alpha
            return m
        }
        for (k, e) in s.elements.enumerated() {
            guard s.shown.contains(k) else { continue }
            let on = true
            let a = on ? 1.0 : 0.25
            switch e {
            case .identity: continue
            case .inversion:
                let g = SCNSphere(radius: 0.18)
                g.firstMaterial = material(SymmetryOverlay.inversionColor, alpha: a)
                let n = SCNNode(geometry: g); n.simdPosition = SIMD3<Float>(s.center)
                layer.addChildNode(n)
            case .rotation(let axis, let order):
                layer.addChildNode(rod(s.center, axis, length: 2 * s.radius + 1.0, radius: order >= 3 ? 0.07 : 0.05,
                                       material(SymmetryOverlay.axisColor, alpha: a), dashed: false))
            case .improperRotation(let axis, _):
                layer.addChildNode(rod(s.center, axis, length: 2 * s.radius + 1.6, radius: 0.045,
                                       material(SymmetryOverlay.improperColor, alpha: a), dashed: true))
                let disc = SCNCylinder(radius: 0.6, height: 0.02)
                disc.firstMaterial = material(SymmetryOverlay.improperColor, alpha: 0.35 * a)
                let dn = SCNNode(geometry: disc)
                orient(dn, along: axis, at: s.center)
                layer.addChildNode(dn)
            case .reflection(let normal):
                // A round disc (the plane through the centre) with a crisp rim so it reads at any angle.
                let r = s.radius + 0.4
                let disc = SCNCylinder(radius: CGFloat(r), height: 0.005)
                disc.radialSegmentCount = 96
                disc.firstMaterial = material(SymmetryOverlay.planeColor, alpha: on ? 0.22 : 0.08)
                let dn = SCNNode(geometry: disc)
                orient(dn, along: normal, at: s.center)
                dn.renderingOrder = 50
                layer.addChildNode(dn)
                let rim = SCNTorus(ringRadius: CGFloat(r), pipeRadius: 0.025)
                rim.ringSegmentCount = 96
                rim.firstMaterial = material(SymmetryOverlay.planeColor, alpha: 0.9)
                let rn = SCNNode(geometry: rim)
                orient(rn, along: normal, at: s.center)
                layer.addChildNode(rn)
            }
        }
    }

    private func orient(_ n: SCNNode, along axis: Vec3, at c: Vec3) {
        let u = simd_normalize(axis)
        n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: SIMD3<Float>(u))
        n.simdPosition = SIMD3<Float>(c)
    }

    private func rod(_ c: Vec3, _ axis: Vec3, length: Double, radius: Double, _ m: SCNMaterial, dashed: Bool) -> SCNNode {
        let u = simd_normalize(axis)
        let holder = SCNNode()
        if !dashed {
            let g = SCNCylinder(radius: radius, height: length)
            g.firstMaterial = m
            let n = SCNNode(geometry: g)
            orient(n, along: u, at: c)
            holder.addChildNode(n)
            // end caps
            for sgn in [-1.0, 1.0] {
                let cap = SCNSphere(radius: radius * 1.8)
                cap.firstMaterial = m
                let cn = SCNNode(geometry: cap)
                cn.simdPosition = SIMD3<Float>(c + u * (sgn * length / 2))
                holder.addChildNode(cn)
            }
        } else {
            let dash = 0.3, gap = 0.2
            var t = -length / 2
            while t < length / 2 {
                let l = min(dash, length / 2 - t)
                let g = SCNCylinder(radius: radius, height: l)
                g.firstMaterial = m
                let n = SCNNode(geometry: g)
                orient(n, along: u, at: c + u * (t + l / 2))
                holder.addChildNode(n)
                t += dash + gap
            }
        }
        return holder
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
