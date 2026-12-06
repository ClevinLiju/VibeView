import Foundation
import SceneKit
import simd
import MolCore
import MolAnalysis

/// What a ray-traced export needs, captured on the main actor so the tracing can run elsewhere.
public struct RayTraceJob: Sendable {
    public var scene: RayTraceScene
    public var camera: RayTraceCamera
    public var settings: RayTraceSettings
    /// Parts of the view the ray tracer doesn't draw (labels, measurements…), for a note to the user.
    public var omitted: [String]
}

extension MoleculeRenderer {
    /// Builds the ray-tracing scene for what the view shows: atoms and bonds as exact spheres and cylinders (the same
    /// radii, colours and visibility as the 3D view), the cartoon and visible surfaces as triangles, the unit cell as
    /// thin cylinders, framed like `renderImage`. `samples` is the antialiasing sample count per pixel.
    public func rayTraceJob(_ opts: ImageExportOptions, samples: Int = 16) -> RayTraceJob {
        var o = options
        if let look = opts.look { o.apply(look) }
        let m = molecule
        var scene = RayTraceScene()
        var omitted: [String] = []
        let colors = currentColors
        func f3(_ v: Vec3) -> SIMD3<Float> { SIMD3(Float(v.x), Float(v.y), Float(v.z)) }
        func c3(_ c: RGBA) -> SIMD3<Float> { SIMD3(Float(c.r), Float(c.g), Float(c.b)) }
        let alpha = Float(max(0.05, min(1, primaryOpacity)))

        // Atoms.
        if o.style != .wireframe {
            for (i, a) in m.atoms.enumerated() where RenderMetrics.isAtomVisible(i, in: m, options: o) {
                let r = RenderMetrics.atomRadius(atomicNumber: a.atomicNumber, options: o)
                guard r > 0 else { continue }
                scene.addSphere(f3(a.position), Float(r), c3(i < colors.count ? colors[i] : .white), alpha: alpha)
            }
        }
        // Bonds (split colours, multiple and dashed bonds exactly as drawn).
        let segs = BondGeometry.renderSegments(molecule: m, options: o, colors: colors)
        let wire = o.style == .wireframe
        for s in segs {
            let r = wire ? max(0.03, s.radius * 0.6) : s.radius
            scene.addCylinder(f3(s.start), f3(s.end), Float(r), c3(s.color), alpha: alpha)
            if wire { scene.addSphere(f3(s.start), Float(r), c3(s.color), alpha: alpha); scene.addSphere(f3(s.end), Float(r), c3(s.color), alpha: alpha) }
        }
        // Cartoon: its triangles, read back from the SceneKit geometry.
        if o.style == .cartoon { appendTriangles(of: cartoonLayer, to: &scene, alpha: alpha) }
        // Visible surfaces (orbitals, densities, molecular surfaces).
        for s in isosurfaces.values.sorted(by: { $0.id < $1.id }) where s.visible {
            guard s.mode == .solid || s.mode == .transparent else { omitted.append("mesh and dot surfaces"); continue }
            let a = Float(s.mode == .transparent ? s.transparentOpacity : s.opacity)
            for mesh in s.meshes where !mesh.isEmpty {
                let base = c3(mesh.sign == .positive ? s.positiveColor : s.negativeColor)
                let vc = mesh.vertexColors.flatMap { $0.count == mesh.vertices.count ? $0 : nil }
                let nrm = mesh.normals.count == mesh.vertices.count ? mesh.normals : nil
                let idx = mesh.indices
                var k = 0
                while k + 2 < idx.count {
                    let i0 = Int(idx[k]), i1 = Int(idx[k + 1]), i2 = Int(idx[k + 2])
                    k += 3
                    guard i0 < mesh.vertices.count, i1 < mesh.vertices.count, i2 < mesh.vertices.count else { continue }
                    let col: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) = vc.map {
                        (SIMD3($0[i0].x, $0[i0].y, $0[i0].z), SIMD3($0[i1].x, $0[i1].y, $0[i1].z), SIMD3($0[i2].x, $0[i2].y, $0[i2].z))
                    } ?? (base, base, base)
                    scene.addTriangle(mesh.vertices[i0], mesh.vertices[i1], mesh.vertices[i2],
                                      normals: nrm.map { ($0[i0], $0[i1], $0[i2]) }, colors: col, alpha: a)
                }
            }
        }
        // Unit cell edges.
        if let cell = o.unitCell, o.showUnitCell {
            let c = cell.corners.map(f3), col = c3(o.theme.foreground)
            for (i, j) in UnitCell.edges { scene.addCylinder(c[i], c[j], 0.035, col); }
            for p in c { scene.addSphere(p, 0.035, col) }
        }
        if o.labelMode != .none { omitted.append("labels") }
        if !o.measurements.isEmpty { omitted.append("measurements") }

        // Camera, framed like renderImage (a narrower export widens the view instead of cropping it).
        let size = opts.pixelSize
        let w = max(1, Int(size.width)), h = max(1, Int(size.height))
        let t = cameraNode.simdWorldTransform
        let pos = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        let fwd = -SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        let up = SIMD3<Float>(t.columns.1.x, t.columns.1.y, t.columns.1.z)
        let cam = cameraNode.camera
        let viewAspect = view.bounds.height > 0 ? Float(view.bounds.width / view.bounds.height) : 4.0 / 3.0
        let exportAspect = Float(w) / Float(h)
        var tanHalf = Float(tan((cam?.fieldOfView ?? 60) * .pi / 360))
        if cam?.projectionDirection == .horizontal { tanHalf /= viewAspect }
        var orthoHalf = Float(cam?.orthographicScale ?? 10)
        if exportAspect < viewAspect { let k = viewAspect / exportAspect; tanHalf *= k; orthoHalf *= k }
        var camera = RayTraceCamera(origin: pos, forward: fwd, up: up, tanHalfFovY: tanHalf)
        camera.orthographic = cam?.usesOrthographicProjection ?? false
        camera.orthoHalfHeight = orthoHalf

        var st = RayTraceSettings()
        st.width = w; st.height = h
        st.samplesPerPixel = max(1, min(256, samples))
        st.aoRays = o.ambientOcclusion ? max(16, samples * 2) : 0
        st.aoDistance = Float(max(2.5, o.ambientOcclusionRadius * 2.5))
        let bgc = o.backgroundColor ?? o.theme.background
        st.background = opts.transparentBackground || o.transparentBackground ? SIMD4(0, 0, 0, 0) : SIMD4(Float(bgc.r), Float(bgc.g), Float(bgc.b), 1)
        switch o.material {
        case .matte: st.specular = 0.06; st.shininess = 12
        case .satin: st.specular = 0.2; st.shininess = 24
        case .glossy: st.specular = 0.35; st.shininess = 48
        case .ceramic: st.specular = 0.55; st.shininess = 90
        case .metallic: st.specular = 0.5; st.shininess = 30
        case .flat: st.flat = true; st.specular = 0
        }
        return RayTraceJob(scene: scene, camera: camera, settings: st, omitted: Array(Set(omitted)).sorted())
    }

    /// Triangles of every geometry under `node` (world coordinates, material or vertex colours).
    func appendTriangles(of node: SCNNode, to scene: inout RayTraceScene, alpha: Float) {
        node.enumerateHierarchy { n, _ in
            guard let g = n.geometry, !n.isHidden else { return }
            let world = n.simdWorldTransform
            let normalM = simd_float3x3(SIMD3(world.columns.0.x, world.columns.0.y, world.columns.0.z),
                                        SIMD3(world.columns.1.x, world.columns.1.y, world.columns.1.z),
                                        SIMD3(world.columns.2.x, world.columns.2.y, world.columns.2.z))
            guard let vs = g.sources(for: .vertex).first, let verts = Self.floats3(vs) else { return }
            let normals = g.sources(for: .normal).first.flatMap(Self.floats3)
            let colors = g.sources(for: .color).first.flatMap(Self.floats3)
            let P = verts.map { v -> SIMD3<Float> in let p = world * SIMD4(v, 1); return SIMD3(p.x, p.y, p.z) }
            let N = normals.map { $0.map { simd_normalize(normalM * $0) } }
            for (ei, el) in g.elements.enumerated() where el.primitiveType == .triangles {
                let mat = g.materials.isEmpty ? nil : g.materials[ei % g.materials.count]
                let base = Self.color(mat?.diffuse.contents) ?? SIMD3(0.7, 0.7, 0.7)
                let a = alpha * Float(mat?.transparency ?? 1)
                let idx = Self.indices(el)
                var k = 0
                while k + 2 < idx.count {
                    let i0 = idx[k], i1 = idx[k + 1], i2 = idx[k + 2]
                    k += 3
                    guard i0 < P.count, i1 < P.count, i2 < P.count else { continue }
                    let col = colors.map { c in (c[i0], c[i1], c[i2]) } ?? (base, base, base)
                    scene.addTriangle(P[i0], P[i1], P[i2], normals: N.map { ($0[i0], $0[i1], $0[i2]) }, colors: col, alpha: a)
                }
            }
        }
    }

    static func floats3(_ s: SCNGeometrySource) -> [SIMD3<Float>]? {
        guard s.usesFloatComponents, s.componentsPerVector >= 3 else { return nil }
        let n = s.vectorCount, stride = s.dataStride, off = s.dataOffset, bpc = s.bytesPerComponent
        return s.data.withUnsafeBytes { raw -> [SIMD3<Float>] in
            (0..<n).map { i in
                let b = off + i * stride
                if bpc == 8 {
                    return SIMD3(Float(raw.loadUnaligned(fromByteOffset: b, as: Double.self)),
                                 Float(raw.loadUnaligned(fromByteOffset: b + 8, as: Double.self)),
                                 Float(raw.loadUnaligned(fromByteOffset: b + 16, as: Double.self)))
                }
                return SIMD3(raw.loadUnaligned(fromByteOffset: b, as: Float.self),
                             raw.loadUnaligned(fromByteOffset: b + 4, as: Float.self),
                             raw.loadUnaligned(fromByteOffset: b + 8, as: Float.self))
            }
        }
    }

    static func indices(_ e: SCNGeometryElement) -> [Int] {
        let d = e.data
        let n = e.primitiveCount * 3
        return d.withUnsafeBytes { raw -> [Int] in
            switch e.bytesPerIndex {
            case 1: return (0..<min(n, d.count)).map { Int(raw.load(fromByteOffset: $0, as: UInt8.self)) }
            case 2: return (0..<min(n, d.count / 2)).map { Int(raw.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)) }
            default: return (0..<min(n, d.count / 4)).map { Int(raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
            }
        }
    }

    static func color(_ contents: Any?) -> SIMD3<Float>? {
        guard let c = (contents as? NSColor)?.usingColorSpace(.sRGB) else { return nil }
        return SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent))
    }
}

extension MoleculeRenderer {
    /// Encodes an image like `exportImage` does (format, dpi metadata, compression).
    public nonisolated static func writeImage(_ image: CGImage, to url: URL, options: ImageExportOptions) throws {
        try ImageEncoding.write(image, to: url, format: options.format, dpi: options.dpi, quality: options.compressionQuality)
    }
}
