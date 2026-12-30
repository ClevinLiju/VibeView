import Foundation
import MolAnalysis
import MolSIMD

// render.rayTrace: ray-traced picture export (macOS 6c6b59a, File ▸ Export Image ▸ Ray-traced and
// `export image … raytrace`). The front end (windows/renderer/src/raytrace.js) sends the scene the 3D view shows; the
// tracer (RayTracer.swift) runs on all cores off the request task, reports `request.progress` and is cancellable.
//
//   render.rayTrace {
//     width, height, samples (1–256, default 16), aoRays? (default 2 × samples, 0 = no ambient occlusion),
//     aoDistance? (Å, 3.5), shadows? (true), background? [r, g, b, a] sRGB 0…1 (a = 0: transparent),
//     specular? (0.35), shininess? (48), flat? (false),
//     camera: {origin: [x,y,z], forward: [x,y,z], up: [x,y,z], fovY? (degrees, 35) | tanHalfFovY?,
//              orthographic? (false), orthoHalfHeight? (Å)},
//     clip?: {normal: [x,y,z], constant} (what has normal·p + constant < 0 is cut away),
//     spheresB64?   float32 × 8 per sphere:   cx, cy, cz, radius, r, g, b, alpha
//     cylindersB64? float32 × 11 per cylinder: ax, ay, az, bx, by, bz, radius, r, g, b, alpha
//     meshes?: [{positionsB64 (float32 xyz), normalsB64? (float32 xyz), colorsB64? (float32 rgb per vertex),
//                indicesB64? (uint32, triangles; none = consecutive triples), color? [r, g, b], alpha? (1)}]
//   }
//   -> {width, height, rgbaB64 (RGBA bytes, straight alpha, top row first), samples, primitives, seconds}
//
// Colours are sRGB 0…1.

extension Engine {
    static let rayTraceMaxPixels = 8192 * 8192

    func renderRayTrace(_ p: Params) async throws -> JSON {
        let w = p.optInt("width") ?? 1600, h = p.optInt("height") ?? 1200
        guard (1...16384).contains(w), (1...16384).contains(h), w * h <= Engine.rayTraceMaxPixels else {
            throw RPCError.badRequest("width and height must be 1–16384 pixels (at most \(Engine.rayTraceMaxPixels / 1_000_000) megapixels)")
        }
        let samples = p.optInt("samples") ?? 16
        guard (1...256).contains(samples) else { throw RPCError.badRequest("samples must be 1–256") }
        guard p.optObject("camera") != nil else { throw RPCError.badRequest("missing object parameter 'camera'") }
        let input = AsyncCapture(Unchecked(p))
        let t0 = Date()
        let out: RayTraceOutput = try await withProgress { prog in
            try await Offload.run(input) { box, cancelled -> RayTraceOutput? in
                let p = box.value.value
                let job: (RayTraceScene, RayTraceCamera, RayTraceSettings)
                do { job = try Engine.rayTraceJob(p) } catch let e as RPCError { return RayTraceOutput(problem: e.message) } catch {
                    return RayTraceOutput(problem: "\(error)")
                }
                guard !job.0.isEmpty else { return RayTraceOutput(problem: "nothing to ray-trace: the scene is empty") }
                guard let img = RayTracer.render(job.0, camera: job.1, settings: job.2, progress: prog,
                                                 cancelled: { cancelled() || prog.isCancelled }) else { return nil }
                return RayTraceOutput(image: img, primitives: job.0.primitiveCount)
            }
        }
        try Task.checkCancellation()
        if let problem = out.problem { throw RPCError.badRequest(problem) }
        guard let img = out.image else { throw CancellationError() }
        return [
            "width": .number(Double(img.width)), "height": .number(Double(img.height)),
            "rgbaB64": .string(Data(img.rgba).base64EncodedString()),
            "samples": .number(Double(samples)), "primitives": .number(Double(out.primitives)),
            "seconds": .number((Date().timeIntervalSince(t0) * 1000).rounded() / 1000),
        ]
    }

    struct RayTraceOutput: Sendable {
        var image: RayTraceImage?
        var problem: String?
        var primitives = 0
    }

    /// Scene, camera and settings from the request (run inside the worker: no SIMD value crosses an async boundary).
    static func rayTraceJob(_ p: Params) throws -> (RayTraceScene, RayTraceCamera, RayTraceSettings) {
        func floats(_ key: String, stride: Int) throws -> [Float] {
            guard let s = p.optString(key) else { return [] }
            guard let f = Binary.decodeFloat32(s), f.count % stride == 0 else {
                throw RPCError.badRequest("\(key) must be base64 float32, \(stride) per item")
            }
            return f
        }
        func f3(_ j: JSON?, _ name: String) throws -> SIMD3<Float> {
            guard let a = j?.arrayValue, a.count >= 3, let x = a[0].doubleValue, let y = a[1].doubleValue, let z = a[2].doubleValue,
                  x.isFinite, y.isFinite, z.isFinite else { throw RPCError.badRequest("\(name) must be [x, y, z]") }
            return SIMD3(Float(x), Float(y), Float(z))
        }
        var scene = RayTraceScene()
        let sp = try floats("spheresB64", stride: 8)
        scene.spheres.reserveCapacity(sp.count / 8)
        var k = 0
        while k + 8 <= sp.count {
            if sp[k + 3] > 0 { scene.addSphere(SIMD3(sp[k], sp[k + 1], sp[k + 2]), sp[k + 3], SIMD3(sp[k + 4], sp[k + 5], sp[k + 6]), alpha: sp[k + 7]) }
            k += 8
        }
        let cy = try floats("cylindersB64", stride: 11)
        scene.cylinders.reserveCapacity(cy.count / 11)
        k = 0
        while k + 11 <= cy.count {
            let a = SIMD3(cy[k], cy[k + 1], cy[k + 2]), b = SIMD3(cy[k + 3], cy[k + 4], cy[k + 5])
            if cy[k + 6] > 0 && a != b { scene.addCylinder(a, b, cy[k + 6], SIMD3(cy[k + 7], cy[k + 8], cy[k + 9]), alpha: cy[k + 10]) }
            k += 11
        }
        for (mi, m) in (p["meshes"]?.arrayValue ?? []).enumerated() {
            let mp = Params(m)
            guard let ps = mp.optString("positionsB64").flatMap(Binary.decodeFloat32), ps.count % 3 == 0 else {
                throw RPCError.badRequest("meshes[\(mi)].positionsB64 must be base64 float32 xyz")
            }
            let nv = ps.count / 3
            let ns = mp.optString("normalsB64").flatMap(Binary.decodeFloat32).flatMap { $0.count == ps.count ? $0 : nil }
            let cs = mp.optString("colorsB64").flatMap(Binary.decodeFloat32).flatMap { $0.count == ps.count ? $0 : nil }
            var idx: [Int]
            if let s = mp.optString("indicesB64") {
                guard let d = Data(base64Encoded: s), d.count % 4 == 0 else { throw RPCError.badRequest("meshes[\(mi)].indicesB64 must be base64 uint32") }
                idx = d.withUnsafeBytes { raw in (0..<(d.count / 4)).map { Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) } }
            } else { idx = Array(0..<nv) }
            let base = mp["color"] != nil ? try f3(mp["color"], "meshes[\(mi)].color") : SIMD3<Float>(0.7, 0.7, 0.7)
            let alpha = Float(max(0, min(1, mp.optDouble("alpha") ?? 1)))
            func v(_ a: [Float], _ i: Int) -> SIMD3<Float> { SIMD3(a[3 * i], a[3 * i + 1], a[3 * i + 2]) }
            scene.triangles.reserveCapacity(scene.triangles.count + idx.count / 3)
            var t = 0
            while t + 2 < idx.count {
                let i0 = idx[t], i1 = idx[t + 1], i2 = idx[t + 2]
                t += 3
                guard i0 < nv, i1 < nv, i2 < nv else { continue }
                let nrm = ns.map { (norm(v($0, i0)), norm(v($0, i1)), norm(v($0, i2))) }
                let col = cs.map { (v($0, i0), v($0, i1), v($0, i2)) } ?? (base, base, base)
                scene.addTriangle(v(ps, i0), v(ps, i1), v(ps, i2), normals: nrm.flatMap { $0.0.x.isFinite && $0.1.x.isFinite && $0.2.x.isFinite ? $0 : nil },
                                  colors: col, alpha: alpha)
            }
        }

        let c = try p.object("camera")
        let fwd = try f3(c["forward"], "camera.forward"), up = try f3(c["up"], "camera.up")
        guard simd_length(fwd) > 0, simd_length(simd_cross(fwd, up)) > 1e-6 else { throw RPCError.badRequest("camera.forward and camera.up must be independent") }
        let tanHalf = c.optDouble("tanHalfFovY") ?? tan((c.optDouble("fovY") ?? 35) * .pi / 360)
        var camera = RayTraceCamera(origin: try f3(c["origin"], "camera.origin"), forward: fwd, up: up, tanHalfFovY: Float(tanHalf))
        camera.orthographic = c.bool("orthographic", default: false)
        camera.orthoHalfHeight = Float(c.optDouble("orthoHalfHeight") ?? 10)

        var st = RayTraceSettings()
        st.width = p.optInt("width") ?? 1600; st.height = p.optInt("height") ?? 1200
        st.samplesPerPixel = max(1, min(256, p.optInt("samples") ?? 16))
        st.aoRays = max(0, min(1024, p.optInt("aoRays") ?? max(16, st.samplesPerPixel * 2)))
        st.aoDistance = Float(max(0.1, p.optDouble("aoDistance") ?? 3.5))
        st.shadows = p.bool("shadows", default: true)
        if let bg = p["background"]?.arrayValue, bg.count >= 3 {
            let comps = bg.map { Float(max(0, min(1, $0.doubleValue ?? 0))) }
            st.background = SIMD4(comps[0], comps[1], comps[2], comps.count > 3 ? comps[3] : 1)
        }
        st.specular = Float(max(0, p.optDouble("specular") ?? 0.35))
        st.shininess = Float(max(1, p.optDouble("shininess") ?? 48))
        st.flat = p.bool("flat", default: false)
        if let c = p.optObject("clip") {
            guard let k = c.optDouble("constant"), k.isFinite else { throw RPCError.badRequest("clip: {normal, constant}") }
            let n = try f3(c["normal"], "clip.normal")
            guard n != .zero else { throw RPCError.badRequest("clip.normal must not be zero") }
            st.clip = (n, Float(k))
        }
        return (scene, camera, st)
    }

    private static func norm(_ v: SIMD3<Float>) -> SIMD3<Float> { v / (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot() }
}
