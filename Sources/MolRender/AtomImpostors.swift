import SceneKit
import simd
import MolCore

/// Atoms of big structures drawn as GPU sphere impostors instead of tessellated spheres.
///
/// Each atom is a small camera-facing dome of 31 vertices (a centre, two raised rings and an outer rim that
/// circumscribes the sphere's outline). All of an atom's vertices store the atom centre as their position;
/// the geometry shader modifier turns the dome toward the camera every frame, and the surface modifier
/// discards the pixels outside the sphere's outline and gives every remaining pixel the exact sphere normal.
/// The dome's raised centre keeps the depth close to the real sphere, so overlapping atoms (space filling)
/// intersect along a curve rather than a straight cut. Compared with the merged mesh spheres this is
/// roughly 3–10× fewer vertices, perfectly round at any zoom, and builds faster.
///
/// Vertex attributes: `position` = atom centre (model space), `normal` = placeholder (rewritten in the shader),
/// `texcoord0` = (u, v) dome offset in units of the radius, `texcoord1` = (height toward the camera, radius).
enum AtomImpostors {
    /// Radii of the raised rings (fractions of the sphere radius; their vertices lie on the sphere) and the
    /// number of vertices per ring. Two rings keep the dome within a few per cent of the sphere's depth.
    static let rings: [Float] = [0.5, 0.84]
    static let sides = 10

    struct Template {
        let uv: [SIMD2<Float>]
        let height: [Float]
        let indices: [UInt32]
        var count: Int { uv.count }
    }

    /// Index of the first rim vertex (the rim is the last ring, at height 0).
    static var rimStart: Int { 1 + rings.count * sides }

    static let template: Template = {
        var uv: [SIMD2<Float>] = [SIMD2(0, 0)]
        var h: [Float] = [1]
        let k = sides
        // Rings alternate their angular offset so the triangles between them stay well shaped.
        for (n, rho) in rings.enumerated() {
            for i in 0..<k {
                let a = 2 * Float.pi * (Float(i) + (n % 2 == 1 ? 0.5 : 0)) / Float(k)
                uv.append(SIMD2(cos(a), sin(a)) * rho); h.append((1 - rho * rho).squareRoot())
            }
        }
        // Outer rim: a polygon whose edges just clear the unit circle (with a little room for perspective).
        let rim = 1.0 / cos(Float.pi / Float(k)) * 1.04
        let rimOffset: Float = rings.count % 2 == 1 ? 0.5 : 0
        for i in 0..<k {
            let a = 2 * Float.pi * (Float(i) + rimOffset) / Float(k)
            uv.append(SIMD2(cos(a), sin(a)) * rim); h.append(0)
        }
        var idx: [UInt32] = []
        for i in 0..<k { idx += [0, UInt32(1 + i), UInt32(1 + (i + 1) % k)] }
        // Band between ring r (inner) and ring r+1 (outer, offset by half a step relative to it).
        for r in 0..<rings.count {
            let inner = 1 + r * k, outer = 1 + (r + 1) * k
            let outerAhead = (r % 2 == 0)   // outer vertex i sits half a step after inner vertex i
            for i in 0..<k {
                let a = UInt32(inner + i), b = UInt32(inner + (i + 1) % k)
                if outerAhead {
                    let o = UInt32(outer + i), prev = UInt32(outer + (i + k - 1) % k)
                    idx += [a, o, b, a, prev, o]
                } else {
                    let o = UInt32(outer + i), next = UInt32(outer + (i + 1) % k)
                    idx += [a, o, next, a, next, b]
                }
            }
        }
        return Template(uv: uv, height: h, indices: idx)
    }()

    static let geometryModifier = """
    #pragma varyings
    float2 impUV;
    float3 impX;
    float3 impY;
    float3 impZ;
    #pragma body
    float2 impOff = _geometry.texcoords[0];
    float2 impHR = _geometry.texcoords[1];
    float4 impC = scn_node.modelViewTransform * float4(_geometry.position.xyz, 1.0);
    bool impOrtho = scn_frame.projectionTransform[2][3] == 0.0;
    float3 impZv = impOrtho ? float3(0.0, 0.0, 1.0) : normalize(-impC.xyz);
    float3 impUp = abs(impZv.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
    float3 impXv = normalize(cross(impUp, impZv));
    float3 impYv = cross(impZv, impXv);
    float3 impP = impC.xyz + (impXv * impOff.x + impYv * impOff.y + impZv * impHR.x) * impHR.y;
    _geometry.position = scn_node.inverseModelViewTransform * float4(impP, 1.0);
    _geometry.normal = normalize((scn_node.inverseModelViewTransform * float4(impZv, 0.0)).xyz);
    out.impUV = impOff;
    out.impX = impXv;
    out.impY = impYv;
    out.impZ = impZv;
    """

    static let surfaceModifier = """
    #pragma varyings
    float2 impUV;
    float3 impX;
    float3 impY;
    float3 impZ;
    #pragma body
    float2 impUVf = in.impUV;
    float impD2 = dot(impUVf, impUVf);
    if (impD2 > 1.0) { discard_fragment(); }
    _surface.normal = normalize(in.impX * impUVf.x + in.impY * impUVf.y + in.impZ * sqrt(max(0.0, 1.0 - impD2)));
    """

    /// The shared material for `color` with the impostor shader modifiers.
    static func material(_ base: SCNMaterial) -> SCNMaterial {
        let m = base.copy() as! SCNMaterial
        m.shaderModifiers = [.geometry: geometryModifier, .surface: surfaceModifier]
        m.isDoubleSided = true
        m.name = "vibeview.impostor"
        return m
    }

    static func isImpostor(_ node: SCNNode) -> Bool { node.geometry?.firstMaterial?.name == "vibeview.impostor" }

    /// Packed centre positions: every template vertex of an atom carries the atom centre.
    static func centreSource(_ slice: ArraySlice<Int>, molecule: Molecule) -> SCNGeometrySource {
        let V = template.count
        return MergedGeometry.source(count: slice.count * V, .vertex) { out in
            var o = 0
            for i in slice {
                let c = SIMD3<Float>(molecule.atoms[i].position)
                for _ in 0..<V { out[o] = c.x; out[o + 1] = c.y; out[o + 2] = c.z; o += 3 }
            }
        }
    }

    static func texSource(_ values: [Float], channel: Int) -> SCNGeometrySource {
        let d = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return SCNGeometrySource(data: d, semantic: .texcoord, vectorCount: values.count / 2, usesFloatComponents: true,
                                 componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8)
    }

    static func build(_ layer: SCNNode, idx: [Int], molecule: Molecule, options: RenderOptions, colors: [RGBA], materials: MaterialLibrary) {
        let t = template, V = t.count
        let chunk = MergedGeometry.atomChunk
        var n = 0, start = 0
        while start < idx.count {
            let end = min(idx.count, start + chunk)
            let slice = idx[start..<end]
            var uv = [Float](); uv.reserveCapacity(slice.count * V * 2)
            var hr = [Float](); hr.reserveCapacity(slice.count * V * 2)
            for i in slice {
                let r = Float(AtomLayerBuilder.radius(of: molecule.atoms[i], options: options))
                for v in 0..<V { uv.append(t.uv[v].x); uv.append(t.uv[v].y); hr.append(t.height[v]); hr.append(r) }
            }
            let normals = MergedGeometry.source(count: slice.count * V, .normal) { out in
                for k in 0..<(slice.count * V) { out[3 * k] = 0; out[3 * k + 1] = 0; out[3 * k + 2] = 1 }
            }
            let colorOf = slice.map { i in i < colors.count ? colors[i] : ElementPalette.color(molecule.atoms[i].atomicNumber) }
            let node = MergedGeometry.assembleTemplated(MergedGeometry.atomPrefix + "\(n)",
                sources: [centreSource(slice, molecule: molecule), normals, texSource(uv, channel: 0), texSource(hr, channel: 1)],
                colors: colorOf, tpl: t.indices, stride: V, materials: materials)
            node.geometry?.materials = node.geometry?.materials.map { materials.impostorMaterial(for: $0) } ?? []
            // The shader moves vertices away from the stored centres: keep SceneKit from culling a chunk early.
            if let g = node.geometry {
                let (lo, hi) = g.boundingBox
                let pad = CGFloat(3.0)
                g.boundingBox = (SCNVector3(lo.x - pad, lo.y - pad, lo.z - pad), SCNVector3(hi.x + pad, hi.y + pad, hi.z + pad))
            }
            layer.addChildNode(node)
            n += 1; start = end
        }
    }

    /// Moves the atoms in place (new centres only; radii, colours and the template stay).
    static func update(_ layer: SCNNode, idx: [Int], molecule: Molecule) -> Bool {
        let children = layer.childNodes
        let chunk = MergedGeometry.atomChunk, V = template.count
        guard children.count == (idx.count + chunk - 1) / chunk else { return false }
        var start = 0
        for (n, node) in children.enumerated() {
            let end = min(idx.count, start + chunk)
            guard node.name == MergedGeometry.atomPrefix + "\(n)", isImpostor(node),
                  MergedGeometry.vertexCount(node) == (end - start) * V else { return false }
            start = end
        }
        start = 0
        for node in children {
            let end = min(idx.count, start + chunk)
            guard let old = node.geometry else { return false }
            let others = old.sources.filter { $0.semantic != .vertex }
            let g = SCNGeometry(sources: [centreSource(idx[start..<end], molecule: molecule)] + others, elements: old.elements)
            g.materials = old.materials
            let (lo, hi) = g.boundingBox
            let pad = CGFloat(3.0)
            g.boundingBox = (SCNVector3(lo.x - pad, lo.y - pad, lo.z - pad), SCNVector3(hi.x + pad, hi.y + pad, hi.z + pad))
            node.geometry = g
            start = end
        }
        return true
    }
}

extension MaterialLibrary {
    /// Impostor copy of a cached material (kept with the material, so a preset change rebuilds both).
    func impostorMaterial(for base: SCNMaterial) -> SCNMaterial {
        if let m = base.value(forKey: "vibeviewImpostor") as? SCNMaterial { return m }
        let m = AtomImpostors.material(base)
        base.setValue(m, forKey: "vibeviewImpostor")
        return m
    }
}
