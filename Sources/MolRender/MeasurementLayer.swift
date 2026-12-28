import SceneKit
import AppKit
import simd
import MolCore

public enum MeasurementLayerBuilder {
    /// Overlay color for measurements (distinct from element/selection colors).
    public static let color = RGBA(0.95, 0.42, 0.05)

    public static func build(molecule: Molecule, options: RenderOptions) -> SCNNode {
        let layer = SCNNode(); layer.name = NodeName.measurements
        guard !options.measurements.isEmpty || !options.pickNumbers.isEmpty else { return layer }
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = color.nsColor
        mat.readsFromDepthBuffer = true
        mat.writesToDepthBuffer = false
        let unit = SCNCylinder(radius: 0.022, height: 1)
        unit.radialSegmentCount = 8
        unit.firstMaterial = mat
        let unit2 = unit.copy() as! SCNCylinder
        let mat2 = mat.copy() as! SCNMaterial
        mat2.diffuse.contents = dihedralSecondColor.nsColor
        unit2.firstMaterial = mat2
        var planes: [String: SCNPlane] = [:]
        let h = max(0.05, options.labelSize)

        func seg(_ p: Vec3, _ q: Vec3, second: Bool = false) -> SCNNode? {
            let len = simd_length(q - p)
            guard len > 1e-6 else { return nil }
            let n = SCNNode(geometry: second ? unit2 : unit)
            let m = (p + q) / 2
            n.simdPosition = SIMD3<Float>(Float(m.x), Float(m.y), Float(m.z))
            n.simdOrientation = RenderMath.orientationFromY(to: q - p)
            n.simdScale = SIMD3<Float>(1, Float(len), 1)
            n.renderingOrder = 50
            return n
        }
        func dashed(_ p: Vec3, _ q: Vec3, into parent: SCNNode) {
            let len = simd_length(q - p)
            guard len > 1e-6 else { return }
            let dash = 0.14, gap = 0.09
            let count = min(300, max(1, Int((len / (dash + gap)).rounded(.up))))
            let dir = (q - p) / len
            var s = 0.0
            for _ in 0..<count {
                let e = min(len, s + dash)
                if let n = seg(p + dir * s, p + dir * e) { parent.addChildNode(n) }
                s += dash + gap
                if s >= len { break }
            }
        }
        func label(_ text: String, at p: Vec3, into parent: SCNNode) {
            let n = LabelLayerBuilder.labelNode(text: text, color: color, background: options.resolvedBackground, height: h, anchorOffset: 0.05, planes: &planes)
            n.simdPosition = SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z))
            parent.addChildNode(n)
        }

        for (mi, m) in options.measurements.enumerated() {
            guard let v = m.value(in: molecule) else { continue }
            let g = SCNNode(); g.name = "measurement:\(mi)"
            let P = m.atoms.map { molecule.atoms[$0].position }
            switch m {
            case .distance:
                dashed(P[0], P[1], into: g)
                label(String(format: "%.3f Å", v), at: (P[0] + P[1]) / 2, into: g)
            case .angle:
                dashed(P[1], P[0], into: g); dashed(P[1], P[2], into: g)
                let u = P[0] - P[1], w = P[2] - P[1]
                let lu = simd_length(u), lw = simd_length(w)
                var anchor = P[1]
                if lu > 1e-6, lw > 1e-6 {
                    let un = u / lu, wn = w / lw
                    let r = min(0.6, 0.5 * min(lu, lw))
                    let steps = 20
                    var prev = P[1] + un * r
                    let ang = acos(max(-1, min(1, simd_dot(un, wn))))
                    var axis = simd_cross(un, wn)
                    axis = simd_length(axis) > 1e-9 ? simd_normalize(axis) : RenderMath.perpendicular(to: un)
                    for k in 1...steps {
                        let d = VecMath.rotate(un, about: .zero, axis: axis, degrees: radToDeg(ang) * Double(k) / Double(steps))
                        let pt = P[1] + d * r
                        if let n = seg(prev, pt) { g.addChildNode(n) }
                        prev = pt
                    }
                    let bis = un + wn
                    let bl = simd_length(bis)
                    anchor = P[1] + (bl > 1e-9 ? bis / bl : RenderMath.perpendicular(to: un)) * (r * 1.25)
                }
                label(String(format: "%.1f°", v), at: anchor, into: g)
            case .dihedral:
                // Two translucent planes hinged on the b–c bond: (a, b, c) and (b, c, d), each drawn as a
                // parallelogram with a solid outline. Coplanar planes mean 0° or 180°; the gap between them is the angle.
                let quad1 = [P[1], P[2], P[2] + (P[0] - P[1]), P[0]]
                let quad2 = [P[1], P[2], P[3], P[1] + (P[3] - P[2])]
                g.addChildNode(planeNode(quad1, color: color))
                g.addChildNode(planeNode(quad2, color: dihedralSecondColor))
                for (qi, q) in [quad1, quad2].enumerated() {
                    for k in 0..<4 { if let n = seg(q[k], q[(k + 1) % 4], second: qi == 1) { g.addChildNode(n) } }
                }
                label(String(format: "%.1f°", v), at: (P[0] + P[1] + P[2] + P[3]) / 4, into: g)
            }
            layer.addChildNode(g)
        }
        // Order badges on the atoms being picked (Modify Bond / Angle / Dihedral).
        for (k, i) in options.pickNumbers.enumerated() where molecule.atoms.indices.contains(i) {
            let n = LabelLayerBuilder.labelNode(text: "\(k + 1)", color: pickNumberColor, background: options.resolvedBackground, height: h * 1.4, anchorOffset: 0.28, planes: &planes)
            let p = molecule.atoms[i].position
            n.simdPosition = SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z))
            n.name = "pickNumber:\(k + 1)"
            layer.addChildNode(n)
        }
        return layer
    }

    /// Second dihedral plane (the first uses `color`).
    public static let dihedralSecondColor = RGBA(0.25, 0.6, 1.0)
    /// Pick-order badges.
    public static let pickNumberColor = RGBA(0.2, 0.85, 1.0)

    /// A flat, translucent, double-sided polygon (convex, given in order).
    static func planeNode(_ pts: [Vec3], color: RGBA) -> SCNNode {
        let v = pts.map { SCNVector3($0.x, $0.y, $0.z) }
        var idx: [Int32] = []
        for k in 1..<(pts.count - 1) { idx += [0, Int32(k), Int32(k + 1)] }
        let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: v)], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1)
        m.transparency = 0.3
        m.isDoubleSided = true
        m.readsFromDepthBuffer = true
        m.writesToDepthBuffer = false
        m.blendMode = .alpha
        geo.firstMaterial = m
        let n = SCNNode(geometry: geo)
        n.name = "dihedralPlane"
        n.renderingOrder = 40
        return n
    }
}

extension Measurement {
    /// Å for distance, degrees for angle/dihedral (dihedral signed, -180...180); nil if an index is out of range.
    public func value(in molecule: Molecule) -> Double? {
        let idx = atoms
        guard idx.allSatisfy({ $0 >= 0 && $0 < molecule.atoms.count }) else { return nil }
        let p = idx.map { molecule.atoms[$0].position }
        switch self {
        case .distance: return VecMath.distance(p[0], p[1])
        case .angle: return VecMath.angle(p[0], p[1], p[2])
        case .dihedral: return VecMath.dihedral(p[0], p[1], p[2], p[3])
        }
    }
}
