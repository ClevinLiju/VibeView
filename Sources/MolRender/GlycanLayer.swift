import SceneKit
import AppKit
import simd
import MolCore
import MolAnalysis

/// 3D-SNFG glycan symbols drawn on the cartoon: one shape per monosaccharide at its ring centre, oriented by the ring,
/// in the SNFG colour, with grey sticks for the glycosidic links. Added to the cartoon layer as "glycans".
enum GlycanLayerBuilder {
    static let nodeName = "vibeview.cartoon.glycans"
    static let size = 1.7   // Å, about a ring across

    static func build(_ a: GlycanSymbols.Analysis, materials: MaterialLibrary) -> SCNNode? {
        guard !a.residues.isEmpty else { return nil }
        let root = SCNNode(); root.name = nodeName
        for r in a.residues {
            let c = r.symbol.color
            let mat = materials.material(for: RGBA(c.x, c.y, c.z))
            let g = geometry(r.symbol.shape)
            g.materials = [mat]
            let n = SCNNode(geometry: g)
            n.name = "glycan:\(r.chain)\(r.seq):\(r.symbol.name)"
            // Local y along the ring normal, x towards C1.
            let y = r.normal, x = r.axis, z = simd_normalize(simd_cross(x, y))
            n.simdTransform = simd_float4x4(SIMD4<Float>(SIMD3<Float>(x), 0), SIMD4<Float>(SIMD3<Float>(y), 0),
                                            SIMD4<Float>(SIMD3<Float>(z), 0), SIMD4<Float>(SIMD3<Float>(r.center), 1))
            root.addChildNode(n)
        }
        let grey = materials.material(for: RGBA(0.62, 0.62, 0.64))
        for (i, j) in a.links {
            let p = a.residues[i].center, q = a.residues[j].center
            let d = q - p, len = simd_length(d)
            guard len > 1e-3 else { continue }
            let cyl = SCNCylinder(radius: 0.18, height: CGFloat(len)); cyl.radialSegmentCount = 16; cyl.materials = [grey]
            let n = SCNNode(geometry: cyl)
            n.simdPosition = SIMD3<Float>((p + q) / 2)
            n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: SIMD3<Float>(simd_normalize(d)))
            root.addChildNode(n)
        }
        return root
    }

    static func geometry(_ s: GlycanSymbols.Shape) -> SCNGeometry {
        let h = CGFloat(size)
        switch s {
        case .sphere:
            let g = SCNSphere(radius: h * 0.55); g.segmentCount = 32; return g
        case .cube:
            return SCNBox(width: h, height: h, length: h, chamferRadius: h * 0.06)
        case .cone:
            // SNFG triangle: a cone pointing along the ring plane.
            let g = SCNCone(topRadius: 0, bottomRadius: h * 0.6, height: h * 1.1); g.radialSegmentCount = 24; return g
        case .diamond:
            // Octahedron-like diamond: an extruded rhombus in the ring plane.
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 0, y: h * 0.7)); p.line(to: NSPoint(x: h * 0.7, y: 0))
            p.line(to: NSPoint(x: 0, y: -h * 0.7)); p.line(to: NSPoint(x: -h * 0.7, y: 0)); p.close()
            let g = SCNShape(path: p, extrusionDepth: h * 0.55); g.chamferRadius = h * 0.04
            return rotatedFlat(g)
        case .star:
            let p = NSBezierPath()
            for k in 0..<10 {
                let r = k % 2 == 0 ? h * 0.75 : h * 0.32, a = Double.pi / 2 + Double(k) * Double.pi / 5
                let pt = NSPoint(x: r * CGFloat(cos(a)), y: r * CGFloat(sin(a)))
                if k == 0 { p.move(to: pt) } else { p.line(to: pt) }
            }
            p.close()
            return rotatedFlat(SCNShape(path: p, extrusionDepth: h * 0.4))
        }
    }

    /// SCNShape extrudes along z; lay it in the ring plane (local xz, normal = y).
    static func rotatedFlat(_ g: SCNGeometry) -> SCNGeometry {
        let holder = SCNNode(geometry: g)
        holder.simdOrientation = simd_quatf(angle: -.pi / 2, axis: SIMD3<Float>(1, 0, 0))
        let flat = SCNNode(); flat.addChildNode(holder)
        return flat.flattenedClone().geometry ?? g
    }
}
