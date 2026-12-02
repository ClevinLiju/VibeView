import Foundation
import SceneKit
import simd
import MolCore

// SymmetryOverlay (model, colours, titles, shapes) lives in SymmetryOverlayModel.swift, shared with the OpenGL renderer.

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
        for shape in s.shapes() {
            switch shape {
            case let .rod(start, end, radius, color, alpha):
                let d = end - start
                let len = simd_length(d)
                guard len > 1e-9 else { continue }
                let g = SCNCylinder(radius: CGFloat(radius), height: CGFloat(len))
                g.firstMaterial = material(color, alpha: alpha)
                let n = SCNNode(geometry: g)
                orient(n, along: d, at: (start + end) / 2)
                layer.addChildNode(n)
            case let .sphere(center, radius, color, alpha):
                let g = SCNSphere(radius: CGFloat(radius))
                g.firstMaterial = material(color, alpha: alpha)
                let n = SCNNode(geometry: g); n.simdPosition = SIMD3<Float>(center)
                layer.addChildNode(n)
            case let .disc(center, normal, radius, height, color, alpha):
                let disc = SCNCylinder(radius: CGFloat(radius), height: CGFloat(height))
                if radius > 1 { disc.radialSegmentCount = 96 }
                disc.firstMaterial = material(color, alpha: alpha)
                let dn = SCNNode(geometry: disc)
                orient(dn, along: normal, at: center)
                if radius > 1 { dn.renderingOrder = 50 }
                layer.addChildNode(dn)
            case let .ring(center, normal, radius, pipeRadius, color, alpha):
                let rim = SCNTorus(ringRadius: CGFloat(radius), pipeRadius: CGFloat(pipeRadius))
                rim.ringSegmentCount = 96
                rim.firstMaterial = material(color, alpha: alpha)
                let rn = SCNNode(geometry: rim)
                orient(rn, along: normal, at: center)
                layer.addChildNode(rn)
            }
        }
    }

    private func orient(_ n: SCNNode, along axis: Vec3, at c: Vec3) {
        let u = simd_normalize(axis)
        n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: SIMD3<Float>(u))
        n.simdPosition = SIMD3<Float>(c)
    }
}
