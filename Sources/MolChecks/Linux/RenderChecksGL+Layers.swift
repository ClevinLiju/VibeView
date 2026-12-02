import Foundation
import simd
import MolCore
@testable import MolRender

// OpenGL overlay layers (GL/GLLayers.swift): extra molecules drawn over the structure with a tint and an opacity,
// a translucent main structure, framing, and overlays never picked.
// VIBEVIEW_RENDER_DIR=/some/dir also writes the renders as PNGs.

@MainActor private func layerRenderer() -> MoleculeRenderer {
    let r = MoleculeRenderer(molecule: RenderFixtures.benzene)
    r.viewSize = CGSize(width: 360, height: 240)
    var o = r.options
    o.ambientOcclusion = false; o.shadows = false; o.outline = false; o.depthCueing = false
    r.options = o
    r.camera.setStandardView(.front)
    return r
}

private func layerOpts() -> ImageExportOptions { ImageExportOptions.pixels(width: 360, height: 240, dpi: 72) }

private func saveLayerPNG(_ img: RGBAImage, _ name: String) {
    guard let p = ProcessInfo.processInfo.environment["VIBEVIEW_RENDER_DIR"], !p.isEmpty else { return }
    let dir = URL(fileURLWithPath: p, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? img.write(to: dir.appendingPathComponent("layers-\(name).png"), format: .png)
}

private func colorDistance(_ p: SIMD4<UInt8>, _ c: RGBA) -> Int {
    abs(Int(p.x) - Int(c.r * 255)) + abs(Int(p.y) - Int(c.g * 255)) + abs(Int(p.z) - Int(c.b * 255))
}

extension Checks {
    static let renderGLLayers: [Check] = [
        Check("render.gl.layers.overlayDrawnTintedNotPicked") {
            try MainActor.assumeIsolated {
                let r = layerRenderer()
                var shifted = RenderFixtures.benzene
                for i in shifted.atoms.indices { shifted.atoms[i].position += Vec3(4.5, 0, 0) }
                let r0 = r.boundingSphere().radius
                let orange = RGBA(0.95, 0.55, 0.15)
                r.overlayLayers = [OverlayLayer(molecule: shifted, opacity: 1, tint: orange)]
                try expect(r.drawnLayerAtomCounts == [shifted.atoms.count], "layer instances \(r.drawnLayerAtomCounts)")
                try expect(r.boundingSphere().radius > r0 + 1.5, "framing includes the layer")
                r.fitToView(animated: false)
                let img = try r.renderImage(layerOpts())
                saveLayerPNG(img, "opaque")
                let bg = r.options.resolvedBackground
                // A carbon of the layer is orange (tint), one of the structure is not.
                let lc = r.project(shifted.atoms[0].position)!.point
                let lp = img.pixel(Int(lc.x), Int(lc.y))
                try expect(Int(lp.x) > Int(lp.z) + 60 && Int(lp.y) > Int(lp.z) + 15, "tinted layer atom \(lp)")
                let mc = r.project(r.molecule.atoms[0].position)!.point
                let mp = img.pixel(Int(mc.x), Int(mc.y))
                try expect(abs(Int(mp.x) - Int(mp.z)) < 40, "structure keeps element colours \(mp)")
                // Overlays are display only.
                if case .atom = r.pick(at: lc) { try expect(false, "layer atom picked") }
                if case .atom = r.pick(at: mc) {} else { try expect(false, "structure atom still picked") }
                try expect(r.atomsInViewRect(CGRect(x: lc.x - 3, y: lc.y - 3, width: 6, height: 6)).isEmpty, "box selection ignores layers")

                // Translucent layer: between the background and the opaque tint.
                r.overlayLayers[0].opacity = 0.35
                try expect(r.drawnLayerOpacities == [0.35])
                let ti = try r.renderImage(layerOpts())
                saveLayerPNG(ti, "translucent")
                let tp = ti.pixel(Int(lc.x), Int(lc.y))
                let dOpaque = colorDistance(lp, bg), dTrans = colorDistance(tp, bg)
                try expect(dTrans > 20 && dTrans < dOpaque - 30, "translucent layer \(tp) vs opaque \(lp) on \(bg)")
                // Element colours when the tint is cleared.
                r.overlayLayers[0].opacity = 1
                r.overlayLayers[0].tint = nil
                let ei = try r.renderImage(layerOpts())
                let ep = ei.pixel(Int(lc.x), Int(lc.y))
                try expect(abs(Int(ep.x) - Int(ep.z)) < 40, "element-coloured layer \(ep)")
                // Hidden: nothing drawn there.
                r.overlayLayers[0].visible = false
                try expect(r.drawnLayerAtomCounts.isEmpty)
                let hi = try r.renderImage(layerOpts())
                try expect(colorDistance(hi.pixel(Int(lc.x), Int(lc.y)), bg) < 12, "hidden layer not drawn")
            }
        },
        Check("render.gl.layers.translucentStructure") {
            try MainActor.assumeIsolated {
                let r = layerRenderer()
                r.fitToView(animated: false)
                let bg = r.options.resolvedBackground
                let c = r.project(r.molecule.atoms[0].position)!.point
                let full = try r.renderImage(layerOpts()).pixel(Int(c.x), Int(c.y))
                r.primaryOpacity = 0.25
                let img = try r.renderImage(layerOpts())
                saveLayerPNG(img, "primary25")
                let faded = img.pixel(Int(c.x), Int(c.y))
                try expect(colorDistance(faded, bg) < colorDistance(full, bg) - 30, "faded \(faded) vs \(full) on \(bg)")
                try expect(colorDistance(faded, bg) > 8, "still visible \(faded)")
                // An opaque layer behind shows through the translucent structure.
                var behind = RenderFixtures.benzene
                for i in behind.atoms.indices { behind.atoms[i].position += Vec3(0, 0, -3) }
                r.overlayLayers = [OverlayLayer(molecule: behind, opacity: 1, tint: RGBA(0.1, 0.65, 0.7))]
                let both = try r.renderImage(layerOpts())
                saveLayerPNG(both, "primary25-over-layer")
                let p = both.pixel(Int(c.x), Int(c.y))
                try expect(Int(p.z) > Int(p.x) + 25, "teal layer seen through the structure \(p)")
                // Opaque again: the structure hides the layer behind it.
                r.primaryOpacity = 1
                let op = try r.renderImage(layerOpts()).pixel(Int(c.x), Int(c.y))
                try expect(abs(Int(op.x) - Int(full.x)) < 12 && abs(Int(op.z) - Int(full.z)) < 12, "opaque structure in front \(op) vs \(full)")
            }
        },
        Check("render.gl.layers.sharedContextAndRelease") {
            try MainActor.assumeIsolated {
                // Two renderers through the shared offscreen context: each draws its own layers.
                let a = layerRenderer(), b = layerRenderer()
                var shifted = RenderFixtures.benzene
                for i in shifted.atoms.indices { shifted.atoms[i].position += Vec3(4.5, 0, 0) }
                a.overlayLayers = [OverlayLayer(molecule: shifted, opacity: 1, tint: RGBA(0.95, 0.55, 0.15))]
                a.fitToView(animated: false); b.camera.setState(a.camera.state, animated: false)
                let lc = a.project(shifted.atoms[0].position)!.point
                let ia = try a.renderImage(layerOpts()), ib = try b.renderImage(layerOpts())
                let bg = b.options.resolvedBackground
                try expect(colorDistance(ia.pixel(Int(lc.x), Int(lc.y)), bg) > 60, "a draws its layer")
                try expect(colorDistance(ib.pixel(Int(lc.x), Int(lc.y)), bg) < 12, "b has no layer")
                let ia2 = try a.renderImage(layerOpts())
                try expect(colorDistance(ia2.pixel(Int(lc.x), Int(lc.y)), bg) > 60, "a's layer re-uploaded after b")
                a.overlayLayers = []
                try expect(a.drawnLayerAtomCounts.isEmpty)
                let ia3 = try a.renderImage(layerOpts())
                try expect(colorDistance(ia3.pixel(Int(lc.x), Int(lc.y)), bg) < 12, "layer removed")
            }
        },
    ]
}
