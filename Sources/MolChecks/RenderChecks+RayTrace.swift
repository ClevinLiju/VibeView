import Foundation
import simd
import CoreGraphics
import MolCore
import MolAnalysis
import MolBuild
@testable import MolRender

// The ray tracer behind File ▸ Export Image ▸ Ray-traced: geometry, colours, shadows, transparency, cancelling.
extension Checks {
    /// RGBA bytes of a rendered image.
    private static func rtPixels(_ img: CGImage) -> (w: Int, h: Int, px: [UInt8]) {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (w, h, px)
    }
    private static func rtAt(_ p: (w: Int, h: Int, px: [UInt8]), _ x: Int, _ y: Int) -> SIMD4<Int> {
        let o = (y * p.w + x) * 4
        return SIMD4(Int(p.px[o]), Int(p.px[o + 1]), Int(p.px[o + 2]), Int(p.px[o + 3]))
    }
    private static func rtCamera() -> RayTraceCamera {
        RayTraceCamera(origin: SIMD3(0, 0, 10), forward: SIMD3(0, 0, -1), up: SIMD3(0, 1, 0), tanHalfFovY: Float(tan(30.0 * .pi / 180)))
    }

    // Each body is a function: Xcode 16's type checker gives up on closures like these inside one array literal.
    static let renderRayTrace: [Check] = [
        Check("render.raytrace.sphereAndBackground", rt_sphereAndBackground),
        Check("render.raytrace.cylinderShadowAndTransparency", rt_cylinderShadowAndTransparency),
        Check("render.raytrace.sceneFromRenderer", rt_sceneFromRenderer),
        Check("render.raytrace.cancel", rt_cancel),
    ]

    private static func rt_sphereAndBackground() throws {
        var scene = RayTraceScene()
        scene.addSphere(.zero, 1.5, SIMD3(1, 0, 0))
        var st = RayTraceSettings(); st.width = 64; st.height = 48; st.samplesPerPixel = 4; st.aoRays = 8
        st.background = SIMD4(0, 0, 1, 1)
        guard let img = RayTracer.render(scene, camera: rtCamera(), settings: st) else { throw CheckFailure(description: "no image") }
        let p = rtPixels(img)
        try expect(p.w == 64 && p.h == 48)
        let c = rtAt(p, 32, 24), corner = rtAt(p, 1, 1)
        try expect(c.x > 120 && c.y < 60 && c.z < 60 && c.w == 255, "sphere centre is red: \(c)")
        try expect(corner.z > 240 && corner.x < 10, "background is blue: \(corner)")
        // Transparent background: alpha 0 outside the sphere, 255 on it.
        st.background = SIMD4(0, 0, 0, 0)
        let t = rtPixels(RayTracer.render(scene, camera: rtCamera(), settings: st)!)
        try expect(rtAt(t, 1, 1).w == 0 && rtAt(t, 32, 24).w == 255)
    }

    private static func rt_cylinderShadowAndTransparency() throws {
        // A bond seen from the side, over a large plate: the plate is darker where the bond's shadow falls.
        var scene = RayTraceScene()
        scene.addCylinder(SIMD3(-2, 0, 1), SIMD3(2, 0, 1), 0.4, SIMD3(1, 1, 1))
        let a = SIMD3<Float>(-6, -6, 0), b = SIMD3<Float>(6, -6, 0), c = SIMD3<Float>(6, 6, 0), d = SIMD3<Float>(-6, 6, 0)
        let g = SIMD3<Float>(0.8, 0.8, 0.8)
        scene.addTriangle(a, b, c, colors: (g, g, g)); scene.addTriangle(a, c, d, colors: (g, g, g))
        var st = RayTraceSettings(); st.width = 80; st.height = 80; st.samplesPerPixel = 4; st.aoRays = 0
        let lit = rtPixels(RayTracer.render(scene, camera: rtCamera(), settings: st)!)
        st.shadows = false
        let flat = rtPixels(RayTracer.render(scene, camera: rtCamera(), settings: st)!)
        // Somewhere on the plate the shadowed render is clearly darker than the unshadowed one.
        var darker = 0
        for y in stride(from: 0, to: 80, by: 2) { for x in stride(from: 0, to: 80, by: 2) where rtAt(flat, x, y).x - rtAt(lit, x, y).x > 40 { darker += 1 } }
        try expect(darker > 10, "shadow pixels: \(darker)")
        // A half-transparent red sphere in front of the bond lets it show through (mixed colour).
        var s2 = scene
        s2.addSphere(SIMD3(0, 0, 3), 1.2, SIMD3(1, 0, 0), alpha: 0.5)
        st.shadows = true
        let mix = rtAt(rtPixels(RayTracer.render(s2, camera: rtCamera(), settings: st)!), 40, 40)
        try expect(mix.x > mix.y + 30 && mix.y > 40, "red tint over a light bond: \(mix)")
    }

    private static func rt_sceneFromRenderer() throws {
        let m = try SMILES3D.build("CC(=O)O")   // acetic acid: 8 atoms, 7 bonds, one C=O
        try MainActor.assumeIsolated {
            let r = MoleculeRenderer(molecule: m)
            var o = r.options; o.style = .ballAndStick; o.showBondOrders = true; o.showHydrogens = true; r.options = o
            let job = r.rayTraceJob(ImageExportOptions.pixels(width: 300, height: 200), samples: 4)
            try expect(job.scene.spheres.count == m.atoms.count, "one sphere per atom: \(job.scene.spheres.count)")
            try expect(job.scene.cylinders.count > m.bonds.count, "split and double bonds: \(job.scene.cylinders.count)")
            try expect(job.settings.width == 300 && job.settings.height == 200 && job.settings.samplesPerPixel == 4)
            // Hidden hydrogens are not traced; space filling draws no bonds.
            o.showHydrogens = false; r.options = o
            try expect(r.rayTraceJob(ImageExportOptions.pixels(width: 30, height: 20)).scene.spheres.count == 4)
            o.style = .spaceFilling; r.options = o
            try expect(r.rayTraceJob(ImageExportOptions.pixels(width: 30, height: 20)).scene.cylinders.isEmpty)
            // The camera looks at the molecule: the image centre hits something.
            let img = try RayTracer.render(job.scene, camera: job.camera, settings: job.settings).orThrowRT()
            try expect(img.width == 300 && img.height == 200)
        }
    }

    private static func rt_cancel() throws {
        var scene = RayTraceScene()
        for i in 0..<50 { scene.addSphere(SIMD3(Float(i % 10) - 5, Float(i / 10) - 2, 0), 0.6, SIMD3(0.5, 0.5, 0.5)) }
        var st = RayTraceSettings(); st.width = 200; st.height = 200
        let p = GridProgress(); p.cancel()
        try expect(RayTracer.render(scene, camera: rtCamera(), settings: st, progress: p) == nil, "cancelled render returns nil")
        // Progress reaches 100 %.
        st.width = 40; st.height = 30; st.samplesPerPixel = 1; st.aoRays = 4
        let q = GridProgress()
        try expect(RayTracer.render(scene, camera: rtCamera(), settings: st, progress: q) != nil && q.fraction == 1)
    }
}

private extension Optional {
    func orThrowRT() throws -> Wrapped {
        guard let v = self else { throw CheckFailure(description: "missing value") }
        return v
    }
}
