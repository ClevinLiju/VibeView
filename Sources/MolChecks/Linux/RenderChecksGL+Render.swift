import Foundation
import simd
import MolCore
import MolIO
import MolAnalysis
@testable import MolRender

// OpenGL backend checks (Linux): offscreen EGL rendering, picking, framing, export formats, isosurfaces, cartoon,
// vibration and animation export. Set VIBEVIEW_RENDER_DIR=/some/dir to also write a gallery of PNGs for inspection.

private func glDir() -> URL? {
    guard let p = ProcessInfo.processInfo.environment["VIBEVIEW_RENDER_DIR"], !p.isEmpty else { return nil }
    let u = URL(fileURLWithPath: p, isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

private func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-glcheck-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

private func opts(_ w: Int, _ h: Int, ss: Int = 1) -> ImageExportOptions {
    var o = ImageExportOptions.pixels(width: w, height: h, dpi: 72)
    o.supersampling = ss
    return o
}

/// Pixel statistics of a render against the background colour.
private struct PixelStats {
    var foreground = 0          // pixels differing from the background by > 24 (sum of |dRGB|)
    var bbox = (minX: Int.max, minY: Int.max, maxX: -1, maxY: -1)
    var reddish = 0, transparent = 0
    var centroid = SIMD2<Double>(0, 0)
    init(_ img: RGBAImage, background bg: RGBA) {
        let b = SIMD3<Int>(Int(bg.r * 255), Int(bg.g * 255), Int(bg.b * 255))
        var sum = SIMD2<Double>(0, 0)
        for y in 0..<img.height { for x in 0..<img.width {
            let p = img.pixel(x, y)
            if p.w < 8 { transparent += 1; continue }
            let d = abs(Int(p.x) - b.x) + abs(Int(p.y) - b.y) + abs(Int(p.z) - b.z)
            if d > 24 {
                foreground += 1
                bbox = (min(bbox.minX, x), min(bbox.minY, y), max(bbox.maxX, x), max(bbox.maxY, y))
                sum += SIMD2(Double(x), Double(y))
                if Int(p.x) > Int(p.y) + 60 && Int(p.x) > Int(p.z) + 60 { reddish += 1 }
            }
        } }
        if foreground > 0 { centroid = sum / Double(foreground) }
    }
}

@MainActor private func waterRendererGL(_ w: Int = 320, _ h: Int = 240) -> MoleculeRenderer {
    let r = MoleculeRenderer(molecule: RenderFixtures.water)
    r.viewSize = CGSize(width: w, height: h)
    r.camera.setStandardView(.front)
    r.fitToView(animated: false)
    return r
}

/// HOMO lobes of formaldehyde from the ORCA molden test file.
private func formaldehydeHOMO() throws -> (Molecule, [IsoSurfaceMesh]) {
    guard let wf = try MoldenFile.read(url: testDataURL("io/orca/h2co_tddft.molden.input")).wavefunction else {
        throw CheckFailure(description: "no wavefunction")
    }
    let pos = WavefunctionSurfaces.atomPositions(wf)
    var mol = Molecule(atoms: pos.enumerated().map { Atom(id: $0.offset, atomicNumber: wf.atomicNumbers[$0.offset], position: $0.element) })
    mol.perceiveBonds()
    let spec = GridSpec.automatic(around: pos, padding: 4, spacing: 0.2)
    let grid = WavefunctionSurfaces.orbitalGrid(wf, mo: wf.homoIndex!, spin: .alpha, grid: spec)
    return (mol, MarchingCubes.orbitalLobes(grid: grid, isovalue: 0.04))
}

extension Checks {
    static let renderGL: [Check] = [
        Check("render.gl.matrices") {
            // perspective * view maps the target to the screen centre and points in front to NDC z in (-1, 1)
            try MainActor.assumeIsolated {
                let r = waterRendererGL()
                let c = r.camera.target
                let p = r.project(c)!
                try expectClose(Double(p.point.x), 160, tol: 1e-6); try expectClose(Double(p.point.y), 120, tol: 1e-6)
                try expect(p.depth > -1 && p.depth < 1, "depth \(p.depth)")
                // +x world is to the right and +y up in the front view
                let px = r.project(c + Vec3(1, 0, 0))!.point, py = r.project(c + Vec3(0, 1, 0))!.point
                try expect(px.x > 160 && abs(px.y - 120) < 1e-6, "x right \(px)")
                try expect(py.y < 120 && abs(py.x - 160) < 1e-6, "y up \(py)")
                // unproject inverts project at the reference depth
                let a = r.molecule.atoms[1].position
                let back = r.unproject(r.project(a)!.point, atDepthOf: a)
                try expect(simd_distance(back, a) < 1e-4, "unproject \(back)")
                // matrix inverse
                let m = r.camera.projectionMatrix(aspect: 4.0 / 3) * r.camera.viewMatrix()
                let id = m * m.inverse
                for i in 0..<16 { try expectClose(Double(id.m[i]), i % 5 == 0 ? 1 : 0, tol: 1e-4) }
                // orthographic: the same point stays at the centre, scale equals the ortho half height
                r.options.projection = .orthographic
                try expect(r.camera.projection == .orthographic)
                let q = r.project(c)!
                try expectClose(Double(q.point.x), 160, tol: 1e-6)
                let up = r.project(c + Vec3(0, r.camera.orthographicScale, 0))!.point
                try expectClose(Double(up.y), 0, tol: 1e-3)
            }
        },
        Check("render.gl.pickAndFit") {
            try MainActor.assumeIsolated {
                let r = waterRendererGL(640, 480)
                for i in 0..<3 {
                    let p = r.project(r.molecule.atoms[i].position)!.point
                    try expect(r.pick(at: p) == .atom(i), "pick atom \(i): \(r.pick(at: p))")
                }
                // bond midpoint (outside both spheres in ball-and-stick) picks the bond
                let a = r.molecule.atoms[0].position, b = r.molecule.atoms[1].position
                var mid = r.project((a + b) / 2)!.point
                let ta = r.pick(at: mid)
                try expect(ta == .bond(0) || ta == .atom(0) || ta == .atom(1), "near bond \(ta)")
                mid = r.project(a + (b - a) * 0.6)!.point
                try expect(r.pick(at: CGPoint(x: 2, y: 2)) == .none, "corner misses")
                // fit: every atom is inside the view with a margin
                r.camera.orbit(dx: 123, dy: -77)
                r.fitToView(animated: false)
                for at in r.molecule.atoms {
                    let p = r.project(at.position)!.point
                    try expect(p.x > 20 && p.x < 620 && p.y > 20 && p.y < 460, "in view \(p)")
                }
                // click selection semantics (front view: no atom hides another)
                r.camera.setStandardView(.front); r.fitToView(animated: false)
                let p0 = r.project(r.molecule.atoms[0].position)!.point, p1 = r.project(r.molecule.atoms[1].position)!.point
                r.performClick(at: p0); try expect(r.selection == [0])
                r.performClick(at: p1, modifiers: [.shift]); try expect(r.selection == [0, 1], "shift \(r.selection) pick \(r.pick(at: p1)) p0 \(p0) p1 \(p1)")
                r.performClick(at: p0, modifiers: [.command]); try expect(r.selection == [1])
                r.performClick(at: CGPoint(x: 2, y: 2)); try expect(r.selection.isEmpty)
                // box select everything
                r.performBoxSelect(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 639, y: 479))
                try expect(r.selection == [0, 1, 2], "box \(r.selection)")
                // pointer drag orbits, wheel zooms
                let q0 = r.camera.orientation
                r.pointerDown(at: CGPoint(x: 100, y: 100), button: 1, modifiers: [])
                r.pointerDragged(to: CGPoint(x: 140, y: 100), modifiers: [])
                r.pointerUp(at: CGPoint(x: 140, y: 100), modifiers: [], clickCount: 1)
                try expect(simd_length(r.camera.orientation.vector - q0.vector) > 1e-3, "orbit drag")
                let d0 = r.camera.distance
                r.scroll(dx: 0, dy: -3, precise: false, modifiers: [])
                try expect(r.camera.distance < d0, "wheel zooms in")
                r.camera.cancelMotion()
            }
        },
        Check("render.gl.offscreen.water") {
            try MainActor.assumeIsolated {
                let r = waterRendererGL()
                let img = try r.renderImage(opts(320, 240))
                try expect(img.width == 320 && img.height == 240 && img.pixels.count == 320 * 240 * 4)
                let bg = r.options.resolvedBackground
                let st = PixelStats(img, background: bg)
                try expect(st.foreground > 3000, "molecule drawn (\(st.foreground) px)")
                try expect(st.transparent == 0, "opaque background")
                // the corners are the background colour
                let c = img.pixel(0, 0)
                try expect(abs(Int(c.x) - Int(bg.r * 255)) <= 2 && abs(Int(c.z) - Int(bg.b * 255)) <= 2, "background \(c)")
                // centred: the centroid of the drawn pixels is near the middle; O (red) is below the Hs in the front view
                try expect(abs(st.centroid.x - 160) < 25 && abs(st.centroid.y - 120) < 40, "centroid \(st.centroid)")
                try expect(st.reddish > 200, "oxygen is red (\(st.reddish))")
                let oy = r.project(r.molecule.atoms[0].position)!.point
                let po = img.pixel(Int(oy.x), Int(oy.y))
                try expect(po.x > po.y + 60, "red pixel at the projected O: \(po)")
                let ph = r.project(r.molecule.atoms[1].position)!.point
                let hp = img.pixel(Int(ph.x), Int(ph.y))
                try expect(hp.x > 180 && hp.y > 180 && hp.z > 180, "white-ish H \(hp)")
                // transparent background
                var t = opts(160, 120); t.transparentBackground = true
                let ti = try r.renderImage(t)
                try expect(ti.pixel(0, 0).w == 0, "transparent corner")
                let ctr = r.project(r.molecule.atoms[0].position)!.point
                try expect(ti.pixel(Int(ctr.x / 2), Int(ctr.y / 2)).w == 255, "opaque atom")
            }
        },
        Check("render.gl.offscreen.stylesAndLooks") {
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: RenderFixtures.benzene)
                r.viewSize = CGSize(width: 300, height: 300)
                r.camera.setStandardView(.front); r.fitToView(animated: false)
                var counts: [String: Int] = [:]
                for style in RenderStyle.allCases where style != .cartoon {
                    var o = r.options; o.style = style; r.options = o
                    let img = try r.renderImage(opts(200, 200))
                    if let d = glDir() { try img.write(to: d.appendingPathComponent("style_\(style.rawValue).png"), format: .png) }
                    let st = PixelStats(img, background: r.options.resolvedBackground)
                    counts[style.rawValue] = st.foreground
                    try expect(st.foreground > 300, "\(style) drawn (\(st.foreground))")
                }
                try expect(counts["spaceFilling"]! > counts["ballAndStick"]!, "space filling covers more \(counts)")
                try expect(counts["ballAndStick"]! > counts["wireframe"]!, "wireframe thinnest \(counts)")
                var o = r.options; o.style = .ballAndStick; r.options = o
                for look in RenderLook.allCases {
                    var e = opts(200, 200); e.look = look
                    let img = try r.renderImage(e)
                    let st = PixelStats(img, background: RenderOptions(look: look).resolvedBackground)
                    try expect(st.foreground > 300, "\(look) drawn")
                }
                try expect(r.options.style == .ballAndStick && r.options == o, "look restored after export")
                // AO, shadows, depth cueing and outline all render (no GL errors, image still has content)
                for f in 0..<4 {
                    var p = o
                    switch f { case 0: p.ambientOcclusion = true; case 1: p.shadows = true; case 2: p.depthCueing = true; default: p.outline = true }
                    r.options = p
                    try expect(PixelStats(try r.renderImage(opts(200, 200)), background: p.resolvedBackground).foreground > 300, "feature \(f)")
                }
                r.options = o
            }
        },
        Check("render.gl.export.formats") {
            try MainActor.assumeIsolated {
                let r = waterRendererGL()
                let dir = tempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                for ext in ["png", "jpg", "tiff"] {
                    let u = dir.appendingPathComponent("w.\(ext)")
                    var e = opts(240, 180, ss: 2); e.dpi = 144
                    try r.exportImage(to: u, options: e)
                    let d = try Data(contentsOf: u)
                    try expect(d.count > 500, "\(ext) size \(d.count)")
                    let magic = [UInt8](d.prefix(4))
                    switch ext {
                    case "png": try expect(magic == [0x89, 0x50, 0x4E, 0x47], "png magic")
                    case "jpg": try expect(magic[0] == 0xFF && magic[1] == 0xD8, "jpeg magic")
                    default: try expect(magic == [0x49, 0x49, 0x2A, 0] || magic == [0x4D, 0x4D, 0, 0x2A], "tiff magic \(magic)")
                    }
                }
                // 240x180 pt at 144 dpi = 480x360 px (PNG IHDR)
                let png = [UInt8](try Data(contentsOf: dir.appendingPathComponent("w.png")))
                let w = Int(png[16]) << 24 | Int(png[17]) << 16 | Int(png[18]) << 8 | Int(png[19])
                let h = Int(png[20]) << 24 | Int(png[21]) << 16 | Int(png[22]) << 8 | Int(png[23])
                try expect(w == 480 && h == 360, "png size \(w)x\(h)")
                do { try r.exportImage(to: dir.appendingPathComponent("w.heic"), options: opts(10, 10)); throw CheckFailure(description: "heic should fail") }
                catch is RenderExportError {}
                // a narrower export widens the field of view: nothing visible in the live view is cropped
                r.viewSize = CGSize(width: 800, height: 300)
                r.fitToView(animated: false)
                let tall = try r.renderImage(opts(150, 300))
                let st = PixelStats(tall, background: r.options.resolvedBackground)
                try expect(st.bbox.minX > 0 && st.bbox.maxX < 149, "not cropped \(st.bbox)")
            }
        },
        Check("render.gl.overlayLabels") {
            try MainActor.assumeIsolated {
                let r = waterRendererGL()
                let plain = try r.renderImage(opts(320, 240))
                var o = r.options; o.labelMode = .elementIndex; o.measurements = [.distance(0, 1), .angle(1, 0, 2)]; o.showAxes = true; o.showScaleBar = true
                r.options = o
                let lab = try r.renderImage(opts(320, 240))
                var diff = 0
                for i in stride(from: 0, to: plain.pixels.count, by: 4) where abs(Int(plain.pixels[i]) - Int(lab.pixels[i])) > 40 { diff += 1 }
                try expect(diff > 300, "labels/measurements visible (\(diff) px)")
                // axis triad sits bottom-left: content there with the overlay, none without
                func corner(_ img: RGBAImage) -> Int {
                    var n = 0
                    for y in 180..<235 { for x in 10..<80 { let p = img.pixel(x, y); if abs(Int(p.x) - Int(plain.pixel(0, 0).x)) > 40 || abs(Int(p.z) - Int(plain.pixel(0, 0).z)) > 40 { n += 1 } } }
                    return n
                }
                try expect(corner(plain) == 0 && corner(lab) > 20, "axes bottom-left \(corner(plain)) \(corner(lab))")
                try expect(r.measurementValues().count == 2 && abs(r.measurementValues()[0] - 0.9572) < 2e-3)
            }
        },
        Check("render.gl.isosurface") {
            let (mol, lobes) = try formaldehydeHOMO()
            try expect(lobes.count >= 2, "lobes \(lobes.count)")
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: mol)
                r.viewSize = CGSize(width: 400, height: 300)
                r.camera.setStandardView(.front); r.camera.orbit(dx: 70, dy: 45)
                r.fitToView(animated: false)
                let bare = PixelStats(try r.renderImage(opts(400, 300)), background: r.options.resolvedBackground)
                var last = 0
                for mode in SurfaceDisplayMode.allCases {
                    var s = Isosurface(id: "homo", meshes: lobes, colors: .forOccupation(occupied: true))
                    s.mode = mode
                    r.setIsosurface(s)
                    let st = PixelStats(try r.renderImage(opts(400, 300)), background: r.options.resolvedBackground)
                    try expect(st.foreground > bare.foreground + 200, "\(mode) adds pixels (\(st.foreground) vs \(bare.foreground))")
                    if mode == .solid { last = st.foreground }
                }
                try expect(r.boundingSphere().radius > 1.5, "bounds include lobes")
                r.removeAllIsosurfaces()
                let after = PixelStats(try r.renderImage(opts(400, 300)), background: r.options.resolvedBackground)
                try expect(after.foreground < last, "removed")
            }
        },
        Check("render.gl.cartoon") {
            let m = try ProteinFixture.molecule()
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: m)
                r.proteinRecords = PDBProteinRecords.parse(ProteinFixture.text)
                r.viewSize = CGSize(width: 400, height: 400)
                var o = r.options; o.style = .cartoon; r.options = o
                r.fitToView(animated: false)
                let st = r.cartoonStats
                try expect(st.segments == 2 && st.residues == 287 && st.triangles > 1000, "\(st)")
                try expect(!r.cartoonMesh.isEmpty && r.cartoonMesh.vertices.count % 10 == 0, "mesh")
                try expect(r.cartoonMesh.indices.allSatisfy { Int($0) < r.cartoonMesh.vertices.count / 10 }, "indices in range")
                let px = PixelStats(try r.renderImage(opts(300, 300)), background: r.options.resolvedBackground)
                // 0.5.2 fits leave more room (margin 1.4) and waters are drawn, so the ribbons cover less of the frame.
                try expect(px.foreground > 300 * 300 / 16, "cartoon covers the view (\(px.foreground))")
                // back to ball and stick drops the mesh
                o.style = .ballAndStick; r.options = o
                try expect(r.cartoonMesh.isEmpty, "mesh dropped")
            }
        },
        Check("render.gl.vibrationAndArrows") {
            try MainActor.assumeIsolated {
                let r = waterRendererGL()
                let mode = NormalMode(frequency: 1600, irIntensity: 1, displacements: [Vec3(0, -0.07, 0), Vec3(0.55, 0.42, 0), Vec3(-0.55, 0.42, 0)])
                let base = try r.renderImage(opts(240, 180))
                r.vibration.amplitude = 1
                r.vibration.play(mode)
                try expect(r.needsFrames, "animating")
                r.vibration.tick(time: 0.25)              // sin = 1: full displacement
                try expect(!r.needsFrames || r.camera.needsFrames, "held pose")
                let d = r.displayedPositions
                try expect(simd_distance(d[1], r.molecule.atoms[1].position + mode.displacements[1]) < 1e-6, "displaced H")
                let moved = try r.renderImage(opts(240, 180))
                var diff = 0
                for i in stride(from: 0, to: base.pixels.count, by: 4) where abs(Int(base.pixels[i + 2]) - Int(moved.pixels[i + 2])) > 40 { diff += 1 }
                try expect(diff > 100, "GPU displacement visible (\(diff))")
                // picking follows the displaced pose
                let p = r.project(d[1])!.point
                try expect(r.pick(at: p) == .atom(1), "pick displaced atom")
                r.vibration.stop()
                try expect(r.displayedPositions == r.molecule.atoms.map(\.position), "stop restores")
                r.showDisplacementArrows(mode, scale: 2)
                try expect(r.arrowData.shafts.count == 3 * SceneData.cylinderStride && r.arrowData.heads.count == 3 * SceneData.cylinderStride, "3 arrows")
                let arrows = try r.renderImage(opts(240, 180))
                var green = 0
                for i in stride(from: 0, to: arrows.pixels.count, by: 4) where Int(arrows.pixels[i + 1]) > Int(arrows.pixels[i]) + 50 && Int(arrows.pixels[i + 1]) > Int(arrows.pixels[i + 2]) + 30 { green += 1 }
                try expect(green > 50, "green arrows drawn (\(green))")
                r.showDisplacementArrows(nil)
                try expect(r.arrowData.shafts.isEmpty)
            }
        },
        Check("render.gl.animationExport") {
            guard AnimationExporter.ffmpegURL() != nil else { print("  (skipped: ffmpeg not installed)"); return }
            try MainActor.assumeIsolated {
                let r = waterRendererGL()
                let dir = tempDir()
                defer { try? FileManager.default.removeItem(at: dir) }
                let start = r.camera.state
                let gif = dir.appendingPathComponent("spin.gif"), mp4 = dir.appendingPathComponent("spin.mp4")
                try AnimationExporter.exportSpin(renderer: r, url: gif, format: .gif, frameCount: 6, fps: 12, options: opts(120, 90))
                try AnimationExporter.exportSpin(renderer: r, url: mp4, format: .mp4, frameCount: 6, fps: 12, options: opts(121, 91))
                let g = [UInt8](try Data(contentsOf: gif)), v = [UInt8](try Data(contentsOf: mp4))
                try expect(g.starts(with: Array("GIF8".utf8)), "gif magic")
                try expect(v.count > 200 && Array(v[4..<8]) == Array("ftyp".utf8), "mp4 ftyp")
                try expect(simd_distance(r.camera.state.target, start.target) < 1e-9 && r.camera.state.orientation == start.orientation, "camera restored")
                let mode = NormalMode(frequency: 1600, irIntensity: 1, displacements: [Vec3(0, -0.07, 0), Vec3(0.55, 0.42, 0), Vec3(-0.55, 0.42, 0)])
                try AnimationExporter.exportVibration(renderer: r, mode: mode, url: dir.appendingPathComponent("vib.gif"), format: .gif,
                                                      framesPerCycle: 4, options: opts(100, 80))
                try expect(!r.vibration.isPlaying, "vibration restored")
            }
        },
        Check("render.gl.releaseAndReuse") {
            // the shared offscreen context survives many renders and different sizes; supersampling keeps output size
            try MainActor.assumeIsolated {
                let r = waterRendererGL()
                for (w, h, ss) in [(64, 48, 1), (333, 211, 2), (50, 400, 3)] {
                    let img = try r.renderImage(opts(w, h, ss: ss))
                    try expect(img.width == w && img.height == h, "size \(w)x\(h)")
                }
                // anti-aliasing: supersampled edges have intermediate values
                let img = try r.renderImage(opts(200, 150, ss: 2))
                var levels = Set<UInt8>()
                for x in 0..<200 { levels.insert(img.pixel(x, 75).y) }
                try expect(levels.count > 12, "smooth edges (\(levels.count) levels)")
            }
        },
        Check("render.gl.gallery") {
            // Opt-in: VIBEVIEW_RENDER_DIR=/tmp/renders vibeview-check render.gl.gallery
            guard let dir = glDir() else { return }
            try MainActor.assumeIsolated {
                @MainActor func save(_ r: MoleculeRenderer, _ name: String, _ w: Int = 800, _ h: Int = 600, look: RenderLook? = nil, transparent: Bool = false) throws {
                    var e = ImageExportOptions.pixels(width: w, height: h, dpi: 144); e.look = look; e.transparentBackground = transparent
                    try r.exportImage(to: dir.appendingPathComponent(name), options: e)
                }
                let b = MoleculeRenderer(molecule: RenderFixtures.benzene)
                b.viewSize = CGSize(width: 800, height: 600)
                b.camera.setStandardView(.front); b.camera.orbit(dx: 40, dy: 60); b.fitToView(animated: false)
                try save(b, "benzene_ballstick.png")
                var o = b.options; o.ambientOcclusion = true; b.options = o
                try save(b, "benzene_ao.png")
                o.ambientOcclusion = false; o.shadows = true; b.options = o
                try save(b, "benzene_shadows.png")
                o.shadows = false; o.style = .spaceFilling; b.options = o
                try save(b, "benzene_spacefill.png")
                o.ambientOcclusion = true; b.options = o
                try save(b, "benzene_spacefill_ao.png")
                o.ambientOcclusion = false; o.style = .ballAndStick; o.labelMode = .elementIndex
                o.measurements = [.distance(0, 1), .angle(0, 1, 2), .dihedral(6, 0, 1, 7)]; o.showAxes = true; o.showScaleBar = true
                b.options = o
                try save(b, "benzene_labels.png")
                o.labelMode = .none; o.measurements = []; o.showAxes = false; o.showScaleBar = false; b.options = o
                try save(b, "benzene_whitepaper.png", look: .whitePaper)
                for look in RenderLook.allCases { try save(b, "benzene_look_\(look).png", 400, 300, look: look) }
                b.selection = [0, 1]; b.performHover(at: b.project(b.molecule.atoms[3].position)?.point)
                try save(b, "benzene_selection.png")
                b.selection = []
                o.theme = .dark; b.options = o
                try save(b, "benzene_dark.png")
                o.theme = .light; o.style = .tube; b.options = o
                try save(b, "benzene_tube.png", transparent: true)
                o.style = .wireframe; b.options = o
                try save(b, "benzene_wire.png")

                let p = MoleculeRenderer(molecule: try ProteinFixture.molecule())
                p.proteinRecords = PDBProteinRecords.parse(ProteinFixture.text)
                p.viewSize = CGSize(width: 800, height: 600)
                var po = p.options; po.style = .cartoon; p.options = po
                p.fitToView(animated: false)
                try save(p, "4hhb_cartoon.png")
                po.ambientOcclusion = true; po.shadows = true; p.options = po
                try save(p, "4hhb_cartoon_ao_shadows.png")

                let (mol, lobes) = try formaldehydeHOMO()
                let r = MoleculeRenderer(molecule: mol)
                r.viewSize = CGSize(width: 800, height: 600)
                for mode in SurfaceDisplayMode.allCases {
                    var s = Isosurface(id: "homo", meshes: lobes, colors: .forOccupation(occupied: true))
                    s.mode = mode
                    r.setIsosurface(s)
                    r.camera.setStandardView(.front); r.camera.orbit(dx: 70, dy: 45); r.fitToView(animated: false)
                    try save(r, "orbital_homo_\(mode.rawValue).png")
                }
                let cube = try CubeFile.read(url: testDataURL("io/cube_water_homo.cube"))
                let cr = MoleculeRenderer(molecule: cube.molecule)
                cr.viewSize = CGSize(width: 800, height: 600)
                cr.setIsosurface(Isosurface(id: "cube", meshes: MarchingCubes.orbitalLobes(grid: cube.grids[0], isovalue: 0.05), colors: .forOccupation(occupied: true)))
                cr.fitToView(animated: false)
                try save(cr, "cube_water_homo.png")
                let w = waterRendererGL(800, 600)
                w.options.projection = .orthographic
                w.fitToView(animated: false)
                try save(w, "water_ortho.png")
            }
        },
    ]
}
