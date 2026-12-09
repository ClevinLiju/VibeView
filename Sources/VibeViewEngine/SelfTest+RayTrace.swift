import Foundation
import MolAnalysis

// `--selftest` checks for the ray tracer behind File ▸ Export ▸ Image ▸ Ray-traced (RayTracer.swift,
// Methods+RayTrace.swift): the macOS render.raytrace checks (MolChecks/RenderChecks+RayTrace.swift, 6c6b59a) on the
// engine's tracer, the render.rayTrace request, and `export image … raytrace` on the console.

extension SelfTest {
    static func runRayTrace(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String) async {
        func camera() -> RayTraceCamera {
            RayTraceCamera(origin: SIMD3(0, 0, 10), forward: SIMD3(0, 0, -1), up: SIMD3(0, 1, 0), tanHalfFovY: Float(tan(30.0 * .pi / 180)))
        }

        // Sphere and background (render.raytrace.sphereAndBackground).
        do {
            var scene = RayTraceScene()
            scene.addSphere(.zero, 1.5, SIMD3(1, 0, 0))
            var st = RayTraceSettings(); st.width = 64; st.height = 48; st.samplesPerPixel = 4; st.aoRays = 8
            st.background = SIMD4(0, 0, 1, 1)
            let p = RayTracer.render(scene, camera: camera(), settings: st)
            let c = p?.pixel(32, 24) ?? .zero, corner = p?.pixel(1, 1) ?? .zero
            check("raytrace sphere and background", p?.width == 64 && p?.height == 48 && c.x > 120 && c.y < 60 && c.z < 60 && c.w == 255
                  && corner.z > 240 && corner.x < 10, "centre \(c), corner \(corner)")
            st.background = SIMD4(0, 0, 0, 0)
            let t = RayTracer.render(scene, camera: camera(), settings: st)
            check("raytrace transparent background", t?.pixel(1, 1).w == 0 && t?.pixel(32, 24).w == 255, "")
        }

        // A bond over a plate casts a shadow; a half-transparent sphere tints what is behind it
        // (render.raytrace.cylinderShadowAndTransparency).
        do {
            var scene = RayTraceScene()
            scene.addCylinder(SIMD3(-2, 0, 1), SIMD3(2, 0, 1), 0.4, SIMD3(1, 1, 1))
            let a = SIMD3<Float>(-6, -6, 0), b = SIMD3<Float>(6, -6, 0), c = SIMD3<Float>(6, 6, 0), d = SIMD3<Float>(-6, 6, 0)
            let g = SIMD3<Float>(0.8, 0.8, 0.8)
            scene.addTriangle(a, b, c, colors: (g, g, g)); scene.addTriangle(a, c, d, colors: (g, g, g))
            var st = RayTraceSettings(); st.width = 80; st.height = 80; st.samplesPerPixel = 4; st.aoRays = 0
            let lit = RayTracer.render(scene, camera: camera(), settings: st)
            st.shadows = false
            let flat = RayTracer.render(scene, camera: camera(), settings: st)
            var darker = 0
            if let lit, let flat {
                for y in stride(from: 0, to: 80, by: 2) { for x in stride(from: 0, to: 80, by: 2) where flat.pixel(x, y).x - lit.pixel(x, y).x > 40 { darker += 1 } }
            }
            check("raytrace cylinder shadow", darker > 10, "shadow pixels: \(darker)")
            var s2 = scene
            s2.addSphere(SIMD3(0, 0, 3), 1.2, SIMD3(1, 0, 0), alpha: 0.5)
            st.shadows = true
            let mix = RayTracer.render(s2, camera: camera(), settings: st)?.pixel(40, 40) ?? .zero
            check("raytrace transparency", mix.x > mix.y + 30 && mix.y > 40, "red tint over a light bond: \(mix)")
        }

        // Cancelling returns nil; progress reaches 100 % (render.raytrace.cancel).
        do {
            var scene = RayTraceScene()
            for i in 0..<50 { scene.addSphere(SIMD3(Float(i % 10) - 5, Float(i / 10) - 2, 0), 0.6, SIMD3(0.5, 0.5, 0.5)) }
            var st = RayTraceSettings(); st.width = 200; st.height = 200
            let p = GridProgress(); p.cancel()
            let cancelled = RayTracer.render(scene, camera: camera(), settings: st, progress: p) == nil
            st.width = 40; st.height = 30; st.samplesPerPixel = 1; st.aoRays = 4
            let q = GridProgress()
            let done = RayTracer.render(scene, camera: camera(), settings: st, progress: q) != nil
            check("raytrace cancel and progress", cancelled && done && q.fraction == 1, "")
        }

        // The request: acetic-acid-like spheres + a bond + a two-triangle mesh, seen from +z.
        let spheres: [Float] = [0, 0, 0, 1.0, 0.56, 0.56, 0.56, 1, 1.5, 0, 0, 0.7, 1, 0.05, 0.05, 1]
        let cyl: [Float] = [0, 0, 0, 1.5, 0, 0, 0.15, 0.6, 0.6, 0.6, 1]
        let quad: [Float] = [-4, -4, -2, 4, -4, -2, 4, 4, -2, -4, 4, -2]
        var idx = [UInt32](arrayLiteral: 0, 1, 2, 0, 2, 3)
        let idxB64 = idx.withUnsafeMutableBufferPointer { Data(buffer: $0) }.base64EncodedString()
        let camJ: JSON = ["origin": [0, 0, 12], "forward": [0, 0, -1], "up": [0, 1, 0], "fovY": 35]
        let req: JSON = [
            "width": 120, "height": 80, "samples": 2, "aoRays": 4, "background": [1, 1, 1, 1], "camera": camJ,
            "spheresB64": .string(Binary.float32(spheres)), "cylindersB64": .string(Binary.float32(cyl)),
            "meshes": [["positionsB64": .string(Binary.float32(quad)), "indicesB64": .string(idxB64), "color": [0.2, 0.4, 1.0], "alpha": 0.5]],
        ]
        let r = await call("render.rayTrace", req)
        let res = r["result"]
        let px = (res?["rgbaB64"]?.stringValue).flatMap { Data(base64Encoded: $0) }.map { [UInt8]($0) } ?? []
        func at(_ x: Int, _ y: Int) -> [Int] { px.count == 120 * 80 * 4 ? (0..<4).map { Int(px[(y * 120 + x) * 4 + $0]) } : [] }
        let centre = at(60, 40), corner = at(30, 10), red = at(78, 40)
        check("render.rayTrace", res?["width"]?.intValue == 120 && res?["height"]?.intValue == 80 && px.count == 120 * 80 * 4
              && res?["primitives"]?.intValue == 5 && centre.count == 4 && centre[3] == 255 && centre[0] < 230
              && red.count == 4 && red[0] > red[1] + 40,
              "centre \(centre), oxygen \(red), corner \(corner) \(err(r))")
        check("render.rayTrace half-transparent mesh over the background", corner.count == 4 && corner[2] > corner[0] + 20 && corner[0] > 60,
              "corner \(corner)")

        // Transparent background and orthographic camera.
        var tr = req.objectValue ?? [:]
        tr["background"] = [0, 0, 0, 0]
        tr["meshes"] = nil
        tr["camera"] = ["origin": [0, 0, 12], "forward": [0, 0, -1], "up": [0, 1, 0], "orthographic": true, "orthoHalfHeight": 3]
        let t = await call("render.rayTrace", .object(tr))
        let tp = (t["result"]?["rgbaB64"]?.stringValue).flatMap { Data(base64Encoded: $0) }.map { [UInt8]($0) } ?? []
        check("render.rayTrace transparent, orthographic", tp.count == 120 * 80 * 4 && tp[3] == 0 && tp[(40 * 120 + 60) * 4 + 3] == 255, err(t))

        // Bad requests.
        var bad = req.objectValue ?? [:]; bad["samples"] = 300
        let b1 = await call("render.rayTrace", .object(bad))
        check("render.rayTrace rejects samples > 256", b1["error"]?["code"]?.stringValue == "bad_request", err(b1))
        var noCam = req.objectValue ?? [:]; noCam["camera"] = nil
        let b2 = await call("render.rayTrace", .object(noCam))
        check("render.rayTrace needs a camera", b2["error"]?["code"]?.stringValue == "bad_request", err(b2))
        let empty = await call("render.rayTrace", ["width": 10, "height": 10, "camera": camJ])
        check("render.rayTrace refuses an empty scene", empty["error"]?["code"]?.stringValue == "bad_request", err(empty))

        // Console: export image … raytrace [samples N] (ImageExportRequest) goes to the front end with the flags.
        let w = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "water.xyz"])
        let wId = w["result"]?["docId"]?.stringValue ?? ""
        let dir = FileManager.default.temporaryDirectory
        let png = dir.appendingPathComponent("vibeview-rt-\(UUID().uuidString).png").path
        let c = await call("command.execute", ["docId": .string(wId), "line": .string("export image \"\(png)\" width 900 raytrace samples 4")])
        let e = c["result"]?["view"]?["exportImage"]
        let msg = (c["result"]?["results"]?.arrayValue?.first?["messages"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined()
        check("console export image raytrace", e?["raytrace"]?.boolValue == true && e?["samples"]?.intValue == 4 && e?["width"]?.intValue == 900
              && msg.contains("ray tracing"), msg + err(c))
        let c2 = await call("command.execute", ["docId": .string(wId), "line": .string("export image \"\(png)\" samples 999")])
        check("console export image raytrace samples range", c2["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == false, err(c2))
        _ = await call("doc.close", ["docId": .string(wId)])
    }
}
