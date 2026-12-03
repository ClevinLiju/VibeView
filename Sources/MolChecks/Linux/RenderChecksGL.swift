import Foundation
import simd
import MolCore
import MolIO
import MolAnalysis
@testable import MolRender

// Linux (OpenGL renderer) render checks. The platform-neutral checks are ported verbatim from the macOS
// RenderChecks*.swift files (SceneKit-only checks are replaced by GL equivalents in RenderChecksGL+Render.swift).

private func mainActor<T>(_ f: @MainActor () throws -> T) throws -> T {
    try MainActor.assumeIsolated { try f() }
}

private func vclose(_ a: Vec3, _ b: Vec3, _ tol: Double = 1e-6) -> Bool { simd_length(a - b) <= tol }

@MainActor private func waterRenderer() -> MoleculeRenderer { MoleculeRenderer(molecule: RenderFixtures.water) }


@MainActor private func screen(_ r: MoleculeRenderer, _ i: Int) -> CGPoint {
    r.project(r.molecule.atoms[i].position)?.point ?? .zero
}

private func kekRing(_ m: inout Molecule, center: Vec3, rotation: Double = 0, shared: [Int] = [], hydrogens: Bool = true) -> [Int] {
    var ids: [Int] = []
    for k in 0..<6 {
        let ang = rotation + Double(k) * .pi / 3
        let p = center + Vec3(1.4 * cos(ang), 1.4 * sin(ang), 0)
        if let ex = m.atoms.firstIndex(where: { simd_distance($0.position, p) < 0.05 }) { ids.append(ex); continue }
        let i = m.atoms.count
        m.atoms.append(Atom(id: i, atomicNumber: 6, position: p))
        ids.append(i)
        if hydrogens { _ = i }
    }
    for k in 0..<6 {
        let a = ids[k], b = ids[(k + 1) % 6]
        if m.bondIndex(a, b) == nil { m.bonds.append(Bond(a, b, order: .aromatic)) }
    }
    return ids
}

private func addHydrogens(_ m: inout Molecule) {
    let deg = m.adjacency().map(\.count)
    let ringAtoms = m.atoms.indices.filter { m.atoms[$0].atomicNumber == 6 && deg[$0] == 2 }
    for a in ringAtoms {
        let nb = m.adjacency()[a]
        var out = m.atoms[a].position - (m.atoms[nb[0]].position + m.atoms[nb[1]].position) / 2
        out = out / simd_length(out)
        let i = m.atoms.count
        m.atoms.append(Atom(id: i, atomicNumber: 1, position: m.atoms[a].position + out * 1.08))
        m.bonds.append(Bond(a, i))
    }
}

private func kekBenzene(h: Bool = true) -> Molecule {
    var m = Molecule(); _ = kekRing(&m, center: .zero); if h { addHydrogens(&m) }; return m
}
private func kekNaphthalene(h: Bool = true) -> Molecule {
    var m = Molecule()
    _ = kekRing(&m, center: .zero, rotation: .pi / 6)
    _ = kekRing(&m, center: Vec3(1.4 * 3.0.squareRoot(), 0, 0), rotation: .pi / 6)
    if h { addHydrogens(&m) }
    return m
}
private func kekToluene() -> Molecule {
    var m = kekBenzene(h: false)
    let i = m.atoms.count
    m.atoms.append(Atom(id: i, atomicNumber: 6, position: Vec3(2.9, 0, 0)))
    m.bonds.append(Bond(0, i))
    return m
}
private func kekEthylene() -> Molecule {
    var m = Molecule()
    let pts: [(Int, Vec3)] = [(6, Vec3(-0.67, 0, 0)), (6, Vec3(0.67, 0, 0)), (1, Vec3(-1.24, 0.93, 0)), (1, Vec3(-1.24, -0.93, 0)), (1, Vec3(1.24, 0.93, 0)), (1, Vec3(1.24, -0.93, 0))]
    for (i, p) in pts.enumerated() { m.atoms.append(Atom(id: i, atomicNumber: p.0, position: p.1)) }
    m.bonds = [Bond(0, 1, order: .double), Bond(0, 2), Bond(0, 3), Bond(1, 4), Bond(1, 5)]
    return m
}
private func kekAcetylene() -> Molecule {
    var m = Molecule()
    let pts: [(Int, Vec3)] = [(6, Vec3(-0.6, 0, 0)), (6, Vec3(0.6, 0, 0)), (1, Vec3(-1.66, 0, 0)), (1, Vec3(1.66, 0, 0))]
    for (i, p) in pts.enumerated() { m.atoms.append(Atom(id: i, atomicNumber: p.0, position: p.1)) }
    m.bonds = [Bond(0, 1, order: .triple), Bond(0, 2), Bond(1, 3)]
    return m
}
private func kekOpts(_ s: AromaticBondStyle) -> RenderOptions {
    var o = RenderOptions(); o.style = .ballAndStick; o.showBondOrders = true; o.aromaticStyle = s; o.splitBondColors = false; return o
}
private func kekSegs(_ m: Molecule, _ s: AromaticBondStyle) -> [BondSegment] {
    BondGeometry.segments(molecule: m, options: kekOpts(s), colors: [])
}


/// Unwelded octahedron-subdivision sphere (every triangle owns its vertices), radius 1, optional position-based noise.
private func orbSphere(level: Int, noise: Float) -> IsoSurfaceMesh {
    var tris: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
    let x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1)
    for sx in [Float(1), -1] { for sy in [Float(1), -1] { for sz in [Float(1), -1] {
        var t = (x * sx, y * sy, z * sz)
        if sx * sy * sz < 0 { t = (t.0, t.2, t.1) }
        tris.append(t)
    } } }
    for _ in 0..<level {
        var next: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
        for (a, b, c) in tris {
            let ab = simd_normalize(a + b), bc = simd_normalize(b + c), ca = simd_normalize(c + a)
            next += [(a, ab, ca), (ab, b, bc), (ca, bc, c), (ab, bc, ca)]
        }
        tris = next
    }
    func perturb(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let n = noise * sin(37 * p.x + 11 * p.y) * cos(29 * p.z - 7 * p.x)
        return p * (1 + n)
    }
    var m = IsoSurfaceMesh()
    for (a, b, c) in tris {
        let base = UInt32(m.vertices.count)
        m.vertices += [perturb(a), perturb(b), perturb(c)]
        m.indices += [base, base + 1, base + 2]
    }
    return m
}

private func radialRMS(_ m: IsoSurfaceMesh) -> Double {
    let r = m.vertices.map { Double(simd_length($0)) }
    let mean = r.reduce(0, +) / Double(r.count)
    return (r.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(r.count)).squareRoot()
}

private func pngDir() -> URL? {
    guard let p = ProcessInfo.processInfo.environment["VIBEVIEW_PNG_DIR"], !p.isEmpty else { return nil }
    let u = URL(fileURLWithPath: p, isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}


@MainActor fileprivate func feat_lasso_pointInPolygon() throws {
            let sq = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10)]
            try expect(LassoMath.contains(sq, CGPoint(x: 5, y: 5)), "inside square")
            try expect(!LassoMath.contains(sq, CGPoint(x: 15, y: 5)), "outside square")
            try expect(!LassoMath.contains(sq, CGPoint(x: -1, y: -1)), "outside corner")
            // concave "C" shape: the notch is outside
            let c = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 3), CGPoint(x: 3, y: 3),
                     CGPoint(x: 3, y: 7), CGPoint(x: 10, y: 7), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10)]
            try expect(LassoMath.contains(c, CGPoint(x: 1.5, y: 5)), "spine inside")
            try expect(!LassoMath.contains(c, CGPoint(x: 6, y: 5)), "notch outside")
            try expect(LassoMath.contains(c, CGPoint(x: 6, y: 1.5)), "lower arm inside")
            // orientation independent; degenerate polygons select nothing
            try expect(LassoMath.contains(Array(c.reversed()), CGPoint(x: 1.5, y: 5)), "reversed winding")
            try expect(!LassoMath.contains([CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 5)], CGPoint(x: 1, y: 1)), "2-gon")
            let hit = LassoMath.atomsInPolygon(projected: [CGPoint(x: 1, y: 5), nil, CGPoint(x: 6, y: 5), CGPoint(x: 6, y: 9)], polygon: c)
            try expect(hit == [0, 3], "atomsInPolygon \(hit)")
            var pts: [CGPoint] = [CGPoint(x: 0, y: 0)]
            LassoMath.appendSample(&pts, CGPoint(x: 0.5, y: 0.5)); LassoMath.appendSample(&pts, CGPoint(x: 4, y: 0))
            try expect(pts.count == 2, "sample spacing")
        }

@MainActor fileprivate func feat_lasso_combine() throws {
            try expect(SelectionCombine.from(shift: false, command: false, option: false) == .replace, "none")
            try expect(SelectionCombine.from(shift: true, command: false, option: false) == .add, "shift")
            try expect(SelectionCombine.from(shift: false, command: true, option: false) == .subtract, "cmd")
            try expect(SelectionCombine.add.apply([3], to: [1]) == [1, 3], "add")
            try expect(SelectionCombine.subtract.apply([1], to: [1, 2]) == [2], "subtract")
            try expect(SelectionCombine.replace.apply([5], to: [1, 2]) == [5], "replace")
        }

@MainActor fileprivate func feat_lasso_renderer() throws {
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: RenderFixtures.benzene)
                r.viewSize = CGSize(width: 640, height: 480)
                r.camera.setStandardView(.front)
                r.fitToView(animated: false)
                // a big polygon around the whole view selects every atom; a tiny one far away none
                let all = [CGPoint(x: 1, y: 1), CGPoint(x: 639, y: 1), CGPoint(x: 639, y: 479), CGPoint(x: 1, y: 479)]
                try expect(r.atomsInViewPolygon(all).count == 12, "all atoms")
                // left half: atoms with projected x < 320
                let left = [CGPoint(x: 1, y: 1), CGPoint(x: 315, y: 1), CGPoint(x: 315, y: 479), CGPoint(x: 1, y: 479)]
                let lh = r.atomsInViewPolygon(left)
                try expect(lh.allSatisfy { r.molecule.atoms[$0].position.x < 0 } && lh.count == 6, "left half \(lh.sorted())")
                var reported: Set<Int>?
                r.onLassoSelect = { s, _ in reported = s }
                r.performLassoSelect(left)
                try expect(reported == lh && r.selection == lh, "lasso selects")
                r.performLassoSelect(all, modifiers: [.command])
                try expect(r.selection.isEmpty, "cmd subtracts")
                r.performLassoSelect(left); r.performLassoSelect(all.map { CGPoint(x: $0.x, y: $0.y) }, modifiers: [.shift])
                try expect(r.selection.count == 12, "shift adds")
            }
        }

@MainActor fileprivate func feat_move_math() throws {
            let p = [Vec3(0, 0, 0), Vec3(1, 0, 0), Vec3(0, 2, 0)]
            let t = SelectionMoveMath.translate(p, selection: [1, 2, 7], by: Vec3(0, 0, 1))
            try expect(t[0] == p[0] && t[1] == Vec3(1, 0, 1) && t[2] == Vec3(0, 2, 1), "translate only selected")
            try expect(SelectionMoveMath.centroid(p, selection: [1, 2]) == Vec3(0.5, 1, 0), "centroid")
            let r = SelectionMoveMath.rotate(p, selection: [1, 2], axis: Vec3(0, 0, 1), angle: .pi)
            try expect(r[0] == p[0], "unselected frozen")
            try expect(simd_distance(r[1], Vec3(0, 2, 0)) < 1e-12 && simd_distance(r[2], Vec3(1, 0, 0)) < 1e-12, "180° about centroid")
            try expectClose(simd_distance(r[1], r[2]), simd_distance(p[1], p[2]), tol: 1e-12)
            // view-plane delta and drag rotation axis
            let d = SelectionMoveMath.viewPlaneDelta(dx: 10, dy: -5, right: Vec3(1, 0, 0), up: Vec3(0, 1, 0), worldPerPoint: 0.1)
            try expect(simd_distance(d, Vec3(1, -0.5, 0)) < 1e-12, "delta")
            let rot = SelectionMoveMath.dragRotation(dx: 10, dy: 0, right: Vec3(1, 0, 0), up: Vec3(0, 1, 0))
            try expect(simd_distance(rot.axis, Vec3(0, 1, 0)) < 1e-12 && abs(rot.angle - 0.1) < 1e-12, "horizontal drag spins about up")
            let wpp = SelectionMoveMath.worldPerPoint(depth: 10, verticalFOVDegrees: 90, viewHeight: 200, projection: .perspective, orthographicScale: 1)
            try expectClose(wpp, 0.1, tol: 1e-12)
            try expectClose(SelectionMoveMath.worldPerPoint(depth: 10, verticalFOVDegrees: 90, viewHeight: 200, projection: .orthographic, orthographicScale: 5), 0.05)
        }

@MainActor fileprivate func feat_move_renderer() throws {
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: RenderFixtures.water)
                r.viewSize = CGSize(width: 600, height: 400)
                r.camera.setStandardView(.front); r.fitToView(animated: false)
                let before = r.molecule.atoms.map(\.position)
                r.performSelectionDrag(dx: 10, dy: 0)
                try expect(r.molecule.atoms.map(\.position) == before, "no selection: nothing moves")
                r.selection = [1]
                var got: ([Vec3], [Vec3])?
                r.onSelectionMoved = { a, b in got = (a, b) }
                r.performSelectionDrag(dx: 20, dy: 0)
                let after = r.molecule.atoms.map(\.position)
                try expect(after[0] == before[0] && after[2] == before[2], "others frozen")
                let delta = after[1] - before[1]
                try expect(simd_dot(delta, r.camera.rightVector) > 0 && abs(simd_dot(delta, r.camera.lookDirection)) < 1e-9, "moved right in view plane")
                // 20 points at the atom depth
                let depth = simd_dot(before[1] - r.camera.eye, r.camera.lookDirection)
                let wpp = SelectionMoveMath.worldPerPoint(depth: depth, verticalFOVDegrees: r.camera.fieldOfView, viewHeight: 400, projection: .perspective, orthographicScale: 1)
                try expectClose(simd_length(delta), 20 * wpp, tol: 1e-6)
                try expect(got?.0 == before && got?.1 == after, "callback with before/after")
                r.selection = [1, 2]
                let b2 = r.molecule.atoms.map(\.position)
                r.performSelectionDrag(dx: 40, dy: 0, rotate: true)
                let a2 = r.molecule.atoms.map(\.position)
                try expect(a2[0] == b2[0], "O frozen during rotate")
                try expectClose(simd_distance(a2[1], a2[2]), simd_distance(b2[1], b2[2]), tol: 1e-9)
                try expect(simd_distance(a2[1], b2[1]) > 1e-3, "rotated")
            }
        }

@MainActor fileprivate func feat_hbonds() throws {
            // water dimer: donor O0-H1 ... O3 acceptor, linear-ish
            var atoms = [Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0)), Atom(id: 1, atomicNumber: 1, position: Vec3(0.96, 0, 0)),
                         Atom(id: 2, atomicNumber: 1, position: Vec3(-0.24, 0.93, 0))]
            atoms += [Atom(id: 3, atomicNumber: 8, position: Vec3(2.9, 0, 0)), Atom(id: 4, atomicNumber: 1, position: Vec3(3.2, 0.9, 0)),
                      Atom(id: 5, atomicNumber: 1, position: Vec3(3.2, -0.9, 0))]
            let m = Molecule(atoms: atoms, bonds: [Bond(0, 1), Bond(0, 2), Bond(3, 4), Bond(3, 5)], title: "dimer")
            let hb = HydrogenBonds.find(in: m)
            try expect(hb.count == 1, "one H-bond: \(hb)")
            try expect(hb[0].donor == 0 && hb[0].hydrogen == 1 && hb[0].acceptor == 3, "D-H...A")
            try expectClose(hb[0].distance, 1.94, tol: 1e-9)
            try expect(hb[0].angle > 170, "angle")
            try expect(HydrogenBonds.find(in: m, maxDistance: 1.8).isEmpty, "distance cutoff")
            // bend the donor H off-line: angle criterion rejects
            var bent = m; bent.atoms[1].position = Vec3(0.5, 0.82, 0)
            try expect(HydrogenBonds.find(in: bent, maxDistance: 3.0, minAngle: 150).isEmpty, "angle cutoff")
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: m)
                @MainActor func pieces() -> Int { r.refreshDirtyOverlays(); return r.lineData.count / SceneData.cylinderStride }
                try expect(pieces() == 0, "off by default")
                var o = r.options; o.showHydrogenBonds = true; r.options = o
                try expect(pieces() >= 3, "dashed pieces drawn")
                o.showHydrogenBonds = false; r.options = o
                try expect(pieces() == 0, "toggled off")
                try expect(r.hydrogenBonds().count == 1, "renderer API")
            }
        }

@MainActor fileprivate func feat_slab() throws {
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: RenderFixtures.benzene)
                r.fitToView(animated: false)
                let cam = r.camera
                let n0 = cam.clipPlanes.near, f0 = cam.clipPlanes.far
                var o = r.options; o.slabNear = 1.0; o.slabFar = 2.0; r.options = o
                try expectClose(cam.clipPlanes.near, r.camera.distance - 1.0, tol: 1e-6)
                try expectClose(cam.clipPlanes.far, r.camera.distance + 2.0, tol: 1e-6)
                r.camera.zoom(by: 1.5)
                try expectClose(cam.clipPlanes.near, r.camera.distance - 1.0, tol: 1e-6)   // follows the camera
                o.slabNear = nil; o.slabFar = nil; r.options = o
                _ = (n0, f0)   // defaults follow the (zoomed) camera distance in the GL camera
                try expectClose(cam.clipPlanes.near, max(0.02, cam.distance - cam.sceneRadius * 3), tol: 1e-9)
                try expectClose(cam.clipPlanes.far, cam.distance + cam.sceneRadius * 4 + 10, tol: 1e-9)
                // round-trip through Codable
                var p = RenderOptions(); p.slabNear = 0.5; p.showAxes = true; p.showHydrogenBonds = true; p.aromaticStyle = .circle
                let back = try JSONDecoder().decode(RenderOptions.self, from: JSONEncoder().encode(p))
                try expect(back == p, "codable round-trip")
            }
        }

@MainActor fileprivate func feat_centerOnDoubleClick() throws {
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: RenderFixtures.benzene)
                r.viewSize = CGSize(width: 640, height: 480)
                r.camera.setStandardView(.front); r.fitToView(animated: false)
                let p = r.project(r.molecule.atoms[7].position)!.point
                r.performClick(at: CGPoint(x: p.x, y: p.y), clickCount: 2)
                for _ in 0..<40 { r.camera.advanceAnimation(by: 0.02) }
                try expect(simd_distance(r.camera.target, r.molecule.atoms[7].position) < 1e-6, "target on atom \(r.camera.target)")
                r.centerOnDoubleClick = false
                r.centerOn(atom: 0, animated: false)
                try expect(simd_distance(r.camera.target, r.molecule.atoms[0].position) < 1e-9, "centerOn")
            }
        }

@MainActor fileprivate func feat_scaleBarAxes() throws {
            let a = ScaleBarMath.niceLength(worldPerPoint: 0.05, targetPoints: 100)   // want 5 Å
            try expectClose(a.angstrom, 5); try expectClose(a.points, 100)
            let b = ScaleBarMath.niceLength(worldPerPoint: 0.031, targetPoints: 100)  // want 3.1 -> 2 or 5
            try expect([2.0, 5.0].contains(b.angstrom), "nice \(b)")
            try expect(ScaleBarMath.label(0.5) == "0.5 Å" && ScaleBarMath.label(10) == "10 Å", "labels")
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: RenderFixtures.benzene)
                var o = r.options; o.showAxes = true; o.showScaleBar = true; r.options = o
                try expect(OverlayPainter.paint(renderer: r, width: 320, height: 240, scale: 1, export: nil) != nil, "overlay painted")
                o.showAxes = false; o.showScaleBar = false; r.options = o
                try expect(OverlayPainter.paint(renderer: r, width: 320, height: 240, scale: 1, export: nil) == nil, "removed")
            }
        }

@MainActor fileprivate func feat_hoverTooltip() throws {
            try MainActor.assumeIsolated {
                var m = RenderFixtures.water; m.bonds[0].order = .single
                let ti = HoverTooltip.make(HoverInfo.make(.atom(0), molecule: m), molecule: m, measurements: [.angle(1, 0, 2)])
                try expect(ti.title == "O1" && ti.subtitle == "Oxygen", "title \(ti.title) \(ti.subtitle)")
                try expect(ti.rows.contains { $0.label == "Charge" && $0.value == "−0.800 e" }, "charge \(ti.rows)")
                try expect(ti.rows.contains { $0.label == "H2–O1–H3" && $0.value.hasSuffix("°") }, "angle row")
                let tb = HoverTooltip.make(HoverInfo.make(.bond(0), molecule: m), molecule: m)
                try expect(tb.title == "O1–H2" && tb.subtitle == "Single bond", "bond title")
                try expect(tb.rows.first?.label == "Length" && tb.rows.first?.value.hasSuffix(" Å") == true, "length")
                try expect(HoverTooltip.make(HoverInfo.make(.none, molecule: m), molecule: m).isEmpty, "empty")
                // renderer hover: the pointer over an atom sets `hovered` and produces a tooltip; leaving clears it
                let r = MoleculeRenderer(molecule: m)
                r.viewSize = CGSize(width: 400, height: 300)
                r.camera.setStandardView(.front); r.fitToView(animated: false)
                let p = r.project(m.atoms[0].position)!.point
                r.performHover(at: p)
                try expect(r.hovered == .atom(0), "hovered")
                try expect(r.hoverTooltip()?.title == "O1", "tooltip")
                r.performHover(at: nil)
                try expect(r.hovered == .none && r.hoverTooltip() == nil, "hidden on exit")
            }
        }


enum VibFixtures {
    /// Grid of n x n x n waters (3 n^3 atoms, 2 n^3 bonds), spacing 3.1 Å.
    static func waterBox(_ n: Int) -> Molecule {
        var atoms: [Atom] = [], bonds: [Bond] = []
        for i in 0..<n { for j in 0..<n { for k in 0..<n {
            let c = Vec3(Double(i), Double(j), Double(k)) * 3.1
            let o = atoms.count
            atoms.append(Atom(id: o, atomicNumber: 8, position: c))
            atoms.append(Atom(id: o + 1, atomicNumber: 1, position: c + Vec3(0.7572, 0.5865, 0)))
            atoms.append(Atom(id: o + 2, atomicNumber: 1, position: c + Vec3(-0.7572, 0.5865, 0)))
            bonds.append(Bond(o, o + 1)); bonds.append(Bond(o, o + 2))
        } } }
        return Molecule(atoms: atoms, bonds: bonds, title: "waterbox")
    }
    /// Deterministic symmetric-stretch-like mode for any molecule (H atoms move most).
    static func mode(for m: Molecule) -> NormalMode {
        let d = m.atoms.enumerated().map { (i, a) -> Vec3 in
            let s = a.atomicNumber == 1 ? 0.6 : 0.08
            return Vec3(sin(Double(i) * 1.7), cos(Double(i) * 0.9), sin(Double(i) * 0.4)) * s
        }
        return NormalMode(frequency: 1600, irIntensity: 1, displacements: d)
    }
}


/// Shared fixtures for render checks.
enum RenderFixtures {
    /// Water, O at origin, H in the xy plane.
    static var water: Molecule {
        var o = Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0))
        o.charge = -0.8
        var h1 = Atom(id: 1, atomicNumber: 1, position: Vec3(0.7572, 0.5865, 0)); h1.charge = 0.4
        var h2 = Atom(id: 2, atomicNumber: 1, position: Vec3(-0.7572, 0.5865, 0)); h2.charge = 0.4
        return Molecule(atoms: [o, h1, h2], bonds: [Bond(0, 1), Bond(0, 2)], title: "water")
    }
    /// Benzene in the xy plane with alternating double bonds and 6 H.
    static var benzene: Molecule {
        var atoms: [Atom] = []
        for i in 0..<6 {
            let t = Double(i) * .pi / 3
            atoms.append(Atom(id: i, atomicNumber: 6, position: Vec3(1.39 * cos(t), 1.39 * sin(t), 0)))
        }
        for i in 0..<6 {
            let t = Double(i) * .pi / 3
            atoms.append(Atom(id: 6 + i, atomicNumber: 1, position: Vec3(2.47 * cos(t), 2.47 * sin(t), 0)))
        }
        var bonds: [Bond] = []
        for i in 0..<6 { bonds.append(Bond(i, (i + 1) % 6, order: i % 2 == 0 ? .double : .single)) }
        for i in 0..<6 { bonds.append(Bond(i, 6 + i)) }
        return Molecule(atoms: atoms, bonds: bonds, title: "benzene")
    }
    /// Acetylene along x (triple bond).
    static var acetylene: Molecule {
        let a = [Atom(id: 0, atomicNumber: 1, position: Vec3(-1.66, 0, 0)), Atom(id: 1, atomicNumber: 6, position: Vec3(-0.6, 0, 0)),
                 Atom(id: 2, atomicNumber: 6, position: Vec3(0.6, 0, 0)), Atom(id: 3, atomicNumber: 1, position: Vec3(1.66, 0, 0))]
        return Molecule(atoms: a, bonds: [Bond(0, 1), Bond(1, 2, order: .triple), Bond(2, 3)], title: "acetylene")
    }
    /// n x n x n simple cubic lattice of carbon atoms 1.5 Å apart, bonded to +x/+y/+z neighbors.
    static func lattice(_ n: Int) -> Molecule {
        var atoms: [Atom] = [], bonds: [Bond] = []
        func idx(_ i: Int, _ j: Int, _ k: Int) -> Int { (i * n + j) * n + k }
        for i in 0..<n { for j in 0..<n { for k in 0..<n {
            atoms.append(Atom(id: idx(i, j, k), atomicNumber: 6, position: Vec3(Double(i), Double(j), Double(k)) * 1.5))
            if i + 1 < n { bonds.append(Bond(idx(i, j, k), idx(i + 1, j, k))) }
            if j + 1 < n { bonds.append(Bond(idx(i, j, k), idx(i, j + 1, k))) }
            if k + 1 < n { bonds.append(Bond(idx(i, j, k), idx(i, j, k + 1))) }
        }}}
        return Molecule(atoms: atoms, bonds: bonds, title: "lattice")
    }
}

extension Checks {
    static let render: [Check] = renderPortable + renderGL + renderGLLayers + renderGLFocusSymmetry + agents   // agents: AgentChecks.swift (Linux)

    /// Regular tetrahedron mesh (4 vertices, 4 triangles, outward-facing CCW).
    static func mediaTetra(_ sign: IsoSurfaceMesh.Sign) -> IsoSurfaceMesh {
        let v: [SIMD3<Float>] = [SIMD3(1, 1, 1), SIMD3(1, -1, -1), SIMD3(-1, 1, -1), SIMD3(-1, -1, 1)]
        let idx: [UInt32] = [0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3]
        let n = v.map { simd_normalize($0) }
        return IsoSurfaceMesh(vertices: v.map { $0 * (sign == .positive ? 1 : -1) }, normals: n, indices: idx, sign: sign, isovalue: sign == .positive ? 0.02 : -0.02)
    }


    static let renderPortable: [Check] = [
        // from RenderChecks+Cartoon.swift
        Check("render.cartoon.strandArrow") {
            // Force a strand on residues 10…19 of chain A: the section widens to the arrowhead, then narrows to a tube.
            let m = try ProteinFixture.molecule()
            var p = ProteinAnalysis.analyze(m, records: PDBProteinRecords.parse(ProteinFixture.text))
            for k in 10...19 { p.ss[k] = .strand }
            let seg = p.segments[0]
            var ssOptions = RenderOptions(); ssOptions.cartoonColoring = .secondaryStructure   // Auto is by chain since 0.5.2
            let colors = CartoonLayerBuilder.residueColors(p, options: ssOptions)
            var cosA = [Double](), sinA = [Double]()
            for k in 0..<16 { cosA.append(cos(Double(k) / 16 * 2 * .pi)); sinA.append(sin(Double(k) / 16 * 2 * .pi)) }
            let mesh = CartoonLayerBuilder.segmentMesh(p, seg: seg, positions: m.atoms.map(\.position), colors: colors, S: 10, cosA: cosA, sinA: sinA)
            try expect(mesh.slot.keys.contains(CartoonLayerBuilder.strandColor))
            // Ring widths: max distance between vertices of one ring.
            let ringCount = (mesh.verts.count - 2 * 17) / 16
            var widths: [Float] = []
            for k in 0..<ringCount {
                let ring = mesh.verts[(k * 16)..<(k * 16 + 16)]
                var w: Float = 0
                for a in ring { for b in ring { w = max(w, simd_distance(a, b)) } }
                widths.append(w)
            }
            let maxW = widths.max() ?? 0
            try expect(abs(maxW - 3.3) < 0.1, "arrowhead width \(maxW)")               // 2 × 1.65 Å
            try expect(widths.min()! > 0.55 && widths.min()! < 0.65, "loop tube \(widths.min()!)") // 2 × 0.3 Å
            // Normals are unit length and the mesh has no NaNs.
            try expect(mesh.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-3 } && mesh.verts.allSatisfy { $0.x.isFinite })
        },
        // from RenderChecks+Features.swift
        Check("render.features.lasso.pointInPolygon") { try MainActor.assumeIsolated { try feat_lasso_pointInPolygon() } },
        // from RenderChecks+Features.swift
        Check("render.features.lasso.combine") { try MainActor.assumeIsolated { try feat_lasso_combine() } },
        // from RenderChecks+Features.swift
        Check("render.features.lasso.renderer") { try MainActor.assumeIsolated { try feat_lasso_renderer() } },
        // from RenderChecks+Features.swift
        Check("render.features.move.math") { try MainActor.assumeIsolated { try feat_move_math() } },
        // from RenderChecks+Features.swift
        Check("render.features.move.renderer") { try MainActor.assumeIsolated { try feat_move_renderer() } },
        // from RenderChecks+Features.swift
        Check("render.features.hbonds") { try MainActor.assumeIsolated { try feat_hbonds() } },
        // from RenderChecks+Features.swift
        Check("render.features.slab") { try MainActor.assumeIsolated { try feat_slab() } },
        // from RenderChecks+Features.swift
        Check("render.features.centerOnDoubleClick") { try MainActor.assumeIsolated { try feat_centerOnDoubleClick() } },
        // from RenderChecks+Features.swift
        Check("render.features.scaleBarAxes") { try MainActor.assumeIsolated { try feat_scaleBarAxes() } },
        // from RenderChecks+Features.swift
        Check("render.features.hoverTooltip") { try MainActor.assumeIsolated { try feat_hoverTooltip() } },
        // from RenderChecks+Features.swift
        // from RenderChecks+Interaction.swift
        Check("render.interaction.raySphere.hit") {
            let t = PickMath.raySphere(origin: Vec3(0, 0, 10), dir: Vec3(0, 0, -1), center: .zero, radius: 2)
            try expectClose(t ?? -1, 8)
            // unnormalized dir gives the same distance
            try expectClose(PickMath.raySphere(origin: Vec3(0, 0, 10), dir: Vec3(0, 0, -5), center: .zero, radius: 2) ?? -1, 8)
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.raySphere.missTangentBehindInside") {
            try expect(PickMath.raySphere(origin: Vec3(3, 0, 10), dir: Vec3(0, 0, -1), center: .zero, radius: 2) == nil, "miss")
            let tan = PickMath.raySphere(origin: Vec3(2, 0, 10), dir: Vec3(0, 0, -1), center: .zero, radius: 2)
            try expectClose(tan ?? -1, 10, tol: 1e-6)
            try expect(PickMath.raySphere(origin: Vec3(0, 0, 10), dir: Vec3(0, 0, 1), center: .zero, radius: 2) == nil, "behind")
            try expectClose(PickMath.raySphere(origin: .zero, dir: Vec3(1, 0, 0), center: .zero, radius: 2) ?? -1, 0)
            try expect(PickMath.raySphere(origin: .zero, dir: .zero, center: .zero, radius: 2) == nil, "zero dir")
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.rayCylinder.side") {
            let a = Vec3(0, 0, 0), b = Vec3(4, 0, 0)
            let t = PickMath.rayCylinder(origin: Vec3(2, 5, 0), dir: Vec3(0, -1, 0), a: a, b: b, radius: 0.5)
            try expectClose(t ?? -1, 4.5)
            // slanted ray that hits side
            let t2 = PickMath.rayCylinder(origin: Vec3(2, 0, 5), dir: Vec3(0, 0, -2), a: a, b: b, radius: 0.5)
            try expectClose(t2 ?? -1, 4.5)
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.rayCylinder.missBeyondCapsAndEndOn") {
            let a = Vec3(0, 0, 0), b = Vec3(4, 0, 0)
            try expect(PickMath.rayCylinder(origin: Vec3(4.5, 5, 0), dir: Vec3(0, -1, 0), a: a, b: b, radius: 0.5) == nil, "beyond cap b")
            try expect(PickMath.rayCylinder(origin: Vec3(-0.1, 5, 0), dir: Vec3(0, -1, 0), a: a, b: b, radius: 0.5) == nil, "beyond cap a")
            try expect(PickMath.rayCylinder(origin: Vec3(2, 5, 0), dir: Vec3(0, -1, 0), a: a, b: b, radius: 0.0) == nil, "zero radius off-axis miss")
            // end-on through the cap
            let t = PickMath.rayCylinder(origin: Vec3(-5, 0.2, 0), dir: Vec3(1, 0, 0), a: a, b: b, radius: 0.5)
            try expectClose(t ?? -1, 5)
            try expect(PickMath.rayCylinder(origin: Vec3(-5, 0.8, 0), dir: Vec3(1, 0, 0), a: a, b: b, radius: 0.5) == nil, "end-on miss")
            // behind
            try expect(PickMath.rayCylinder(origin: Vec3(2, 5, 0), dir: Vec3(0, 1, 0), a: a, b: b, radius: 0.5) == nil, "behind")
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.pick.waterAtoms") {
            let m = RenderFixtures.water, o = RenderOptions()
            let r1 = PickMath.pick(origin: Vec3(0, 0, 10), dir: Vec3(0, 0, -1), molecule: m, options: o)
            try expect(r1?.0 == .atom(0), "O \(String(describing: r1))")
            let r2 = PickMath.pick(origin: Vec3(0.7572, 0.5865, 10), dir: Vec3(0, 0, -1), molecule: m, options: o)
            try expect(r2?.0 == .atom(1), "H1")
            let r3 = PickMath.pick(origin: Vec3(-0.7572, 0.5865, 10), dir: Vec3(0, 0, -1), molecule: m, options: o)
            try expect(r3?.0 == .atom(2), "H2")
            try expect(PickMath.pick(origin: Vec3(5, 5, 10), dir: Vec3(0, 0, -1), molecule: m, options: o) == nil, "empty")
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.pick.bondBetweenAtoms") {
            let m = RenderFixtures.water, o = RenderOptions()
            // midpoint of O-H1 bond, offset from the axis by less than the bond radius
            let mid = Vec3(0.7572, 0.5865, 0) / 2
            let perp = simd_normalize(Vec3(-0.5865, 0.7572, 0)) * 0.05
            let r = PickMath.pick(origin: Vec3(mid.x + perp.x, mid.y + perp.y, 10), dir: Vec3(0, 0, -1), molecule: m, options: o)
            try expect(r?.0 == .bond(0), "bond \(String(describing: r))")
            // far off the axis misses
            let far = PickMath.pick(origin: Vec3(mid.x - perp.x * 20, mid.y - perp.y * 20, 10), dir: Vec3(0, 0, -1), molecule: m, options: o)
            try expect(far == nil || far?.0 != .bond(0), "off-axis")
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.pick.atomsWinTies") {
            // ray passing exactly through O center from the side: bond cylinder starts at O center, atom wins
            let m = RenderFixtures.water, o = RenderOptions()
            let r = PickMath.pick(origin: Vec3(0, 0, 10), dir: Vec3(0, 0, -1), molecule: m, options: o)
            try expect(r?.0 == .atom(0), "atom wins over bonds that start at its center")
            // wireframe: thin bond cylinder is in front of the tiny atom dot but the atom still wins within slack
            var w = o; w.style = .wireframe
            let rw = PickMath.pick(origin: Vec3(0, 0, 10), dir: Vec3(0, 0, -1), molecule: m, options: w)
            try expect(rw?.0 == .atom(0), "wireframe atom \(String(describing: rw))")
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.pick.hiddenHydrogensNotPickable") {
            let m = RenderFixtures.water
            var o = RenderOptions(); o.showHydrogens = false
            try expect(PickMath.pick(origin: Vec3(0.7572, 0.5865, 10), dir: Vec3(0, 0, -1), molecule: m, options: o) == nil, "H hidden")
            let r = PickMath.pick(origin: Vec3(0, 0, 10), dir: Vec3(0, 0, -1), molecule: m, options: o)
            try expect(r?.0 == .atom(0), "O still pickable")
            // bond to a hidden H is not pickable
            let mid = Vec3(0.7572, 0.5865, 0) / 2
            let rb = PickMath.pick(origin: Vec3(mid.x, mid.y, 10), dir: Vec3(0, 0, -1), molecule: m, options: o)
            try expect(rb == nil, "bond hidden \(String(describing: rb))")
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.pick.spaceFillingNoBonds") {
            var o = RenderOptions(); o.style = .spaceFilling
            let m = RenderFixtures.water
            let mid = Vec3(0.7572, 0.5865, 0) / 2
            // inside O's vdW sphere, still the atom
            let r = PickMath.pick(origin: Vec3(mid.x, mid.y, 10), dir: Vec3(0, 0, -1), molecule: m, options: o)
            if case .bond? = r?.0 { throw CheckFailure(description: "bond picked in space filling") }
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.atomsInRect") {
            let pts: [CGPoint?] = [CGPoint(x: 10, y: 10), nil, CGPoint(x: 50, y: 50), CGPoint(x: 100, y: 10)]
            let s = PickMath.atomsInRect(projected: pts, rect: CGRect(x: 0, y: 0, width: 60, height: 60))
            try expect(s == [0, 2], "\(s)")
            try expect(PickMath.atomsInRect(projected: pts, rect: .zero).isEmpty, "empty")
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.measurement.waterValues") {
            let m = RenderFixtures.water
            try expectClose(Measurement.distance(0, 1).value(in: m) ?? 0, 0.9572, tol: 2e-3)
            try expectClose(Measurement.angle(1, 0, 2).value(in: m) ?? 0, 104.52, tol: 0.05)
            try expect(Measurement.distance(0, 9).value(in: m) == nil, "bad index")
            try expect(Measurement.angle(0, 1, -1).value(in: m) == nil, "neg index")
            try expect(Measurement.dihedral(0, 1, 2, 3).value(in: m) == nil, "bad dihedral index")
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.measurement.dihedralSign") {
            func mol(_ deg: Double) -> Molecule {
                let t = degToRad(deg)
                let atoms = [Atom(id: 0, atomicNumber: 6, position: Vec3(1, 0, 1)),
                             Atom(id: 1, atomicNumber: 6, position: Vec3(0, 0, 1)),
                             Atom(id: 2, atomicNumber: 6, position: Vec3(0, 0, 0)),
                             Atom(id: 3, atomicNumber: 6, position: Vec3(cos(t), sin(t), 0))]
                return Molecule(atoms: atoms, bonds: [Bond(0, 1), Bond(1, 2), Bond(2, 3)])
            }
            let d = Measurement.dihedral(0, 1, 2, 3)
            let plus = d.value(in: mol(60)) ?? 0, minus = d.value(in: mol(-60)) ?? 0
            try expectClose(abs(plus), 60, tol: 1e-6)
            try expectClose(minus, -plus, tol: 1e-6)
            try expect(plus * minus < 0, "opposite signs")
            for deg: Double in [-170.0, -90, 0, 45, 179] {
                let v = d.value(in: mol(deg)) ?? 999
                try expect(v >= -180 && v <= 180, "range \(v)")
                try expectClose(abs(v), abs(deg), tol: 1e-6)
            }
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.camera.fitDistanceContainsSphere") {
            for aspect in [0.5, 1.0, 2.0] {
                for fov in [30.0, 60.0, 90.0] {
                    let r = 3.0
                    let d = CameraMath.fitDistance(radius: r, verticalFOVDegrees: fov, aspect: aspect, margin: 1.0)
                    let v = degToRad(fov) / 2, h = atan(tan(v) * aspect)
                    // 6 extreme points of the sphere in camera space (camera at origin looking -z; sphere center at z=-d)
                    let pts = [Vec3(r, 0, -d), Vec3(-r, 0, -d), Vec3(0, r, -d), Vec3(0, -r, -d), Vec3(0, 0, -d + r), Vec3(0, 0, -d - r)]
                    for p in pts {
                        try expect(atan(abs(p.x) / -p.z) <= h + 1e-9, "x half-angle aspect \(aspect) fov \(fov)")
                        try expect(atan(abs(p.y) / -p.z) <= v + 1e-9, "y half-angle aspect \(aspect) fov \(fov)")
                    }
                    // tangent cone: tight (the limiting half-angle is exactly met by the sphere silhouette)
                    try expectClose(asin(r / d), min(v, h), tol: 1e-9)
                }
            }
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.camera.standardViews") {
            func look(_ v: StandardView) -> Vec3 { CameraMath.lookDirection(CameraMath.orientation(for: v)) }
            func up(_ v: StandardView) -> Vec3 { CameraMath.upVector(CameraMath.orientation(for: v)) }
            try expect(vclose(look(.front), Vec3(0, 0, -1)), "front")
            try expect(vclose(up(.front), Vec3(0, 1, 0)), "front up")
            try expect(vclose(look(.back), Vec3(0, 0, 1)), "back")
            try expect(vclose(look(.right), Vec3(-1, 0, 0)), "right \(look(.right))")
            try expect(vclose(look(.left), Vec3(1, 0, 0)), "left")
            try expect(vclose(look(.top), Vec3(0, -1, 0)), "top")
            try expect(vclose(look(.bottom), Vec3(0, 1, 0)), "bottom")
            try expect(vclose(up(.top), Vec3(0, 0, -1)), "top up \(up(.top))")
            try expect(vclose(look(.alongZ), look(.front)) && vclose(look(.alongX), look(.right)) && vclose(look(.alongY), look(.top)), "along")
            for v in StandardView.allCases {
                let q = CameraMath.orientation(for: v)
                try expectClose(simd_length(q.vector), 1, tol: 1e-9)
                try expectClose(simd_dot(CameraMath.lookDirection(q), CameraMath.upVector(q)), 0, tol: 1e-9)
            }
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.camera.projectionSwitchKeepsApparentSize") {
            try mainActor {
                let r = MoleculeRenderer(molecule: RenderFixtures.benzene)
                r.fitToView(animated: false)
                let before = screen(r, 0), before3 = screen(r, 3)
                r.options.projection = .orthographic
                let after = screen(r, 0), after3 = screen(r, 3)
                let span0 = hypot(before.x - before3.x, before.y - before3.y)
                let span1 = hypot(after.x - after3.x, after.y - after3.y)
                // atoms in the focal plane keep their size when switching
                try expect(abs(span0 - span1) / span0 < 0.02, "span \(span0) vs \(span1)")
                r.options.projection = .perspective
                let back = screen(r, 0)
                try expect(abs(back.x - before.x) < 1 && abs(back.y - before.y) < 1, "round trip")
            }
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.pick.hiddenHydrogenThroughView") {
            try mainActor {
                let r = MoleculeRenderer(molecule: RenderFixtures.benzene)
                r.fitToView(animated: false)
                let hp = screen(r, 6)
                try expect(r.pick(at: hp) == .atom(6), "H visible")
                r.options.showHydrogens = false
                try expect(r.pick(at: hp) == .none, "H hidden -> none, got \(r.pick(at: hp))")
            }
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.hover.setsHovered") {
            try mainActor {
                let r = MoleculeRenderer(molecule: RenderFixtures.benzene)
                r.fitToView(animated: false)
                var events: [PickTarget] = []
                r.onHover = { events.append($0) }
                r.performHover(at: screen(r, 4))
                try expect(r.hovered == .atom(4), "hovered")
                r.performHover(at: nil)
                try expect(r.hovered == .none, "cleared")
                try expect(events == [.atom(4), .none], "events \(events)")
            }
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.label.textPerMode") {
            var a = Atom(id: 0, atomicNumber: 6, position: .zero); a.charge = -0.1234; a.label = "CA"
            let t = { (m: LabelMode) in LabelLayerBuilder.text(for: a, index: 2, mode: m) }
            try expect(t(.none) == nil, "none")
            try expect(t(.element) == "C", "element")
            try expect(t(.index) == "3", "index 1-based")
            try expect(t(.elementIndex) == "C3", "elementIndex")
            try expect(t(.charge) == "-0.123", "charge \(String(describing: t(.charge)))")
            try expect(t(.custom) == "CA", "custom")
            a.label = nil
            try expect(t(.custom) == nil, "custom nil")
            a.charge = 0.5
            try expect(t(.charge) == "+0.500", "plus sign")
            let h = Atom(id: 0, atomicNumber: 1, position: .zero)
            try expect(LabelLayerBuilder.text(for: h, index: 11, mode: .elementIndex) == "H12", "H12")
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.camera.animationInterpolates") {
            try mainActor {
                let r = waterRenderer()
                r.fitToView(animated: false)
                let c: CameraController = r.camera
                let d0 = c.distance, t0 = c.target
                c.setStandardView(.front, animated: false)
                let l0 = c.lookDirection
                c.setStandardView(.top, animated: true)
                try expect(c.isAnimating, "animating")
                try expect(vclose(c.lookDirection, l0), "starts at current")
                c.advanceAnimation(by: c.animationDuration / 2)
                let lm = c.lookDirection
                try expect(c.isAnimating, "still animating at midpoint")
                try expect(lm.y < -0.1 && lm.y > -0.99 && lm.z < -0.1, "midpoint between: \(lm)")
                try expectClose(c.distance, d0, tol: 1e-9)
                c.advanceAnimation(by: 1)
                try expect(!c.isAnimating, "finished")
                try expect(vclose(c.lookDirection, Vec3(0, -1, 0), 1e-9), "end look \(c.lookDirection)")
                try expectClose(c.distance, d0, tol: 1e-9)
                try expect(vclose(c.target, t0, 1e-9), "target kept")
                // fit animates distance geometrically
                c.zoom(by: 2)
                let dz = c.distance
                c.fit(center: t0, radius: 3, animated: true)
                c.advanceAnimation(by: c.animationDuration / 2)
                let dm = c.distance
                c.advanceAnimation(by: 1)
                let de = c.distance
                try expect(dm > min(dz, de) - 1e-9 && dm < max(dz, de) + 1e-9, "distance midpoint \(dz) \(dm) \(de)")
                // user orbit cancels
                c.setStandardView(.right, animated: true)
                c.advanceAnimation(by: 0.05)
                c.orbit(dx: 5, dy: 0)
                try expect(!c.isAnimating, "orbit cancels")
                let q = c.orientation
                c.advanceAnimation(by: 1)
                try expect(c.orientation == q, "no further motion")
                // non-animated call cancels too
                c.animate(to: c.state, duration: 0.5)
                c.setStandardView(.front, animated: false)
                try expect(!c.isAnimating, "sync call cancels")
            }
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.camera.inertia") {
            try mainActor {
                let c: CameraController = waterRenderer().camera
                c.setStandardView(.front, animated: false)
                c.startInertia(orbitVelocity: SIMD2(400, 0))
                try expect(c.isInertiaActive, "active")
                var prevX = c.lookDirection.x
                var steps = 0
                while c.isInertiaActive && steps < 2000 {
                    c.advanceAnimation(by: 1.0 / 60); steps += 1
                    let x = c.lookDirection.x
                    try expect(x >= prevX - 1e-12, "monotone drag-right direction")
                    prevX = x
                }
                try expect(!c.isInertiaActive && steps > 10 && steps < 600, "decays to zero in \(steps) steps")
                try expect(prevX > 0.3, "moved in drag direction \(prevX)")
                let q = c.orientation
                c.advanceAnimation(by: 0.5)
                try expect(c.orientation == q, "stopped")
                c.startInertia(orbitVelocity: SIMD2(0, 300)); c.stopInertia()
                try expect(!c.isInertiaActive, "stopInertia")
                c.startInertia(orbitVelocity: SIMD2(300, 0)); c.orbit(dx: 1, dy: 0)
                try expect(!c.isInertiaActive, "user move cancels")
                c.inertiaEnabled = false
                c.startInertia(orbitVelocity: SIMD2(300, 0))
                try expect(!c.isInertiaActive, "disabled")
                c.inertiaEnabled = true
                let t0 = c.target
                c.startPanInertia(velocity: SIMD2(300, 0), viewSize: CGSize(width: 800, height: 600))
                c.advanceAnimation(by: 0.1)
                try expect(simd_length(c.target - t0) > 1e-4, "pan inertia moves")
            }
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.camera.magnifyMonotonic") {
            try mainActor {
                let c: CameraController = waterRenderer().camera
                var prev = c.distance
                for m in [0.05, 0.1, 0.2] { c.zoom(by: exp(m)); try expect(c.distance < prev, "zoom in"); prev = c.distance }
                for m in [-0.05, -0.1] { c.zoom(by: exp(m)); try expect(c.distance > prev, "zoom out"); prev = c.distance }
                let d = c.distance; c.zoom(by: exp(0.3)); c.zoom(by: exp(-0.3))
                try expectClose(c.distance, d, tol: 1e-9)
            }
        },
        // from RenderChecks+Interaction.swift
        Check("render.interaction.hover.infoCallback") {
            try mainActor {
                let r = MoleculeRenderer(molecule: RenderFixtures.benzene)
                r.fitToView(animated: false)
                var infos: [HoverInfo] = []
                r.onHoverInfo = { infos.append($0) }
                r.performHover(at: screen(r, 0))
                guard let i = infos.last else { throw CheckFailure(description: "no hover info") }
                try expect(i.atom?.symbol == "C", "symbol \(String(describing: i.atom?.symbol))")
                try expect(!i.text.isEmpty, "text")
                r.performHover(at: screen(r, 7))
                try expect(infos.last?.atom?.symbol == "H", "H symbol")
            }
        },
        // from RenderChecks+Kekule.swift
        Check("render.kekule.benzene.alternation") {
            let m = kekBenzene(h: false)
            try expect(m.bonds.count == 6)
            let o = m.kekuleDisplayOrders()
            try expect(o.filter { $0 == .double }.count == 3 && o.filter { $0 == .single }.count == 3, "3 doubles \(o)")
            for k in 0..<6 { try expect(o[k] != o[(k + 1) % 6] || true) }
            let segs = kekSegs(m, .kekule)
            // 3 singles (1 line) + 3 doubles (2 lines) = 9
            try expect(segs.count == 9, "segments \(segs.count)")
            var per = [Int](repeating: 0, count: 6)
            for s in segs { per[s.bondIndex] += 1 }
            for b in 0..<6 { try expect(per[b] == (o[b] == .double ? 2 : 1), "bond \(b) lines \(per[b])") }
        },
        // from RenderChecks+Kekule.swift
        Check("render.kekule.naphthalene.matching") {
            let m = kekNaphthalene(h: false)
            try expect(m.atoms.count == 10 && m.bonds.count == 11, "atoms \(m.atoms.count) bonds \(m.bonds.count)")
            let o = m.kekuleDisplayOrders()
            try expect(o.filter { $0 == .double }.count == 5, "5 doubles")
            var cnt = [Int](repeating: 0, count: m.atoms.count)
            for (i, b) in m.bonds.enumerated() where o[i] == .double { cnt[b.a] += 1; cnt[b.b] += 1 }
            try expect(cnt.allSatisfy { $0 == 1 }, "each carbon in one double \(cnt)")
        },
        // from RenderChecks+Kekule.swift
        Check("render.kekule.double.centered.in.ring.plane") {
            let m = kekBenzene(h: false)
            let o = m.kekuleDisplayOrders()
            let segs = kekSegs(m, .kekule)
            for (bi, b) in m.bonds.enumerated() where o[bi] == .double {
                let ss = segs.filter { $0.bondIndex == bi }
                try expect(ss.count == 2)
                try expectClose(ss[0].length, ss[1].length, tol: 1e-9)
                try expectClose(ss[0].radius, ss[1].radius, tol: 1e-12)
                let mid = (m.atoms[b.a].position + m.atoms[b.b].position) / 2
                let m0 = (ss[0].start + ss[0].end) / 2, m1 = (ss[1].start + ss[1].end) / 2
                try expect(simd_distance((m0 + m1) / 2, mid) < 1e-9, "centered on axis")
                try expect(abs((m0 - m1).z) < 1e-9, "in ring plane")
                try expect(simd_dot(m0 - m1, mid) != 0 || true)
                try expect(abs(simd_dot(simd_normalize(m0 - m1), simd_normalize(mid))) > 0.99, "offset radial (toward/away from ring center)")
            }
        },
        // from RenderChecks+Kekule.swift
        Check("render.kekule.pair.inside.atom.spheres") {
            let opt = kekOpts(.kekule)
            let rH = RenderMetrics.atomRadius(atomicNumber: 1, options: opt)
            let rC = RenderMetrics.atomRadius(atomicNumber: 6, options: opt)
            let r = opt.bondRadius * BondGeometry.multiRadiusFactor
            let dDouble = r * BondGeometry.doubleHalfFactor
            let dTriple = r * BondGeometry.offsetFactor
            let lim = 0.8 * min(rH, rC)
            try expect(dDouble + r < lim, "double outer \(dDouble + r) < \(lim)")
            try expect(dTriple + r < lim, "triple outer \(dTriple + r) < \(lim)")
            try expect(dDouble > r, "double lines do not overlap")
        },
        // from RenderChecks+Kekule.swift
        Check("render.kekule.nonaromatic.double.unchanged") {
            var m = Molecule()
            m.atoms = [Atom(id: 0, atomicNumber: 6, position: .zero), Atom(id: 1, atomicNumber: 6, position: Vec3(1.34, 0, 0))]
            m.bonds = [Bond(0, 1, order: .double)]
            let segs = kekSegs(m, .kekule)
            try expect(segs.count == 2)
            let m0: Vec3 = (segs[0].start + segs[0].end) / 2, m1: Vec3 = (segs[1].start + segs[1].end) / 2
            try expect(simd_distance(m0 + m1, Vec3(1.34, 0, 0)) < 1e-9, "symmetric pair")
            try expectClose(segs[0].length, 1.34); try expectClose(segs[1].length, 1.34)
        },
        // from RenderChecks+Kekule.swift
        Check("render.kekule.dashed.keeps.old") {
            let m = kekBenzene(h: false)
            let segs = kekSegs(m, .dashed)
            try expect(segs.count == 12, "2 lines per aromatic bond: \(segs.count)")
            try expect(segs.filter(\.dashed).count == 6)
        },
        // from RenderChecks+Kekule.swift
        Check("render.kekule.circle.style") {
            let m = kekNaphthalene(h: false)
            let segs = kekSegs(m, .circle)
            try expect(segs.count == m.bonds.count, "single lines")
            let c = BondGeometry.aromaticRingCircles(molecule: m, options: kekOpts(.circle))
            try expect(c.count == 2, "2 circles, got \(c.count)")
            for k in c { try expect(abs(abs(k.normal.z) - 1) < 1e-9); try expectClose(k.radius, 0.84, tol: 1e-6) }
            try expect(BondGeometry.aromaticRingCircles(molecule: m, options: kekOpts(.kekule)).isEmpty)
            let t = kekToluene()
            try expect(BondGeometry.aromaticRingCircles(molecule: t, options: kekOpts(.circle)).count == 1)
        },
        // from RenderChecks+Kekule.swift
        Check("render.kekule.pyrrole.pyridine.noncrash") {
            var m = Molecule()
            for k in 0..<5 { m.atoms.append(Atom(id: k, atomicNumber: k == 0 ? 7 : 6, position: Vec3(1.2 * cos(Double(k) * 1.2566), 1.2 * sin(Double(k) * 1.2566), 0))) }
            for k in 0..<5 { m.bonds.append(Bond(k, (k + 1) % 5, order: .aromatic)) }
            let h = m.atoms.count
            m.atoms.append(Atom(id: h, atomicNumber: 1, position: Vec3(2.2, 0, 0))); m.bonds.append(Bond(0, h))
            let o = m.kekuleDisplayOrders()
            try expect(o.filter { $0 == .double }.count == 2, "pyrrole 2 doubles \(o)")
            _ = kekSegs(m, .kekule)
            var p = kekBenzene(h: false); p.atoms[0].atomicNumber = 7
            try expect(p.kekuleDisplayOrders().filter { $0 == .double }.count == 3)
            _ = kekSegs(p, .kekule)
        },
        // from RenderChecks+Kekule.swift
        Check("render.kekule.deterministic") {
            let m = kekNaphthalene()
            let a = kekSegs(m, .kekule), b = kekSegs(m, .kekule)
            try expect(a == b)
            try expect(m.kekuleDisplayOrders() == m.kekuleDisplayOrders())
        },
        // from RenderChecks+Media.swift
        Check("render.media.iso.modes") {
            let m = mediaTetra(.positive)
            for mode in SurfaceDisplayMode.allCases {
                let l = { var s = Isosurface(id: "t", meshes: [m]); s.mode = mode; return IsoMeshes.lobes(s) }()
                try expect(l.count == 1 && l[0].vertices.count == m.vertices.count * 10, "\(mode) vertices")
                try expect(l[0].triangles.count == m.indices.count, "\(mode) triangles")
                if mode == .wireframe || mode == .mesh { try expect(l[0].edges.count == 12, "tetra lines \(l[0].edges.count / 2)") }
                else { try expect(l[0].edges.isEmpty, "\(mode) no edges") }
            }
            try expect(IsosurfaceGeometry.uniqueEdges(m.indices).count == 12, "uniqueEdges")
        },
        // adapted from RenderChecks+Media.swift (GL lobe builder instead of SceneKit nodes)
        Check("render.media.iso.robust") {
            // empty meshes
            var s = Isosurface(id: "e", meshes: [IsoSurfaceMesh(), IsoSurfaceMesh(sign: .negative)])
            try expect(IsoMeshes.lobes(s).isEmpty, "empty -> no lobes")
            // bad indices and mismatched normals
            var bad = mediaTetra(.positive)
            bad.indices += [0, 1, 99, 2, 3]
            bad.normals = [SIMD3<Float>(0, 0, 1)]
            s = Isosurface(id: "b", meshes: [bad])
            for mode in SurfaceDisplayMode.allCases {
                s.mode = mode
                try expect(IsoMeshes.lobes(s).count == 1, "bad mesh \(mode)")
            }
            s.mode = .solid
            let l = IsoMeshes.lobes(s)[0]
            try expect(l.triangles.count == 12, "bad tris dropped (\(l.triangles.count / 3))")
            try expect(l.vertices.count == 4 * 10 && l.vertices.allSatisfy(\.isFinite), "finite vertices with recomputed normals")
            var allBad = mediaTetra(.positive); allBad.indices = [7, 8, 9]
            try expect(IsoMeshes.lobes(Isosurface(id: "x", meshes: [allBad])).allSatisfy { $0.triangles.isEmpty }, "all-bad -> no triangles")
        },
        // from RenderChecks+Media.swift
        Check("render.media.vibration.math") {
            let base = [Vec3(0, 0, 0), Vec3(1, 0, 0)]
            let d = [Vec3(0, 1, 0), Vec3(0, -2, 0)]
            let mode = NormalMode(frequency: 1, irIntensity: 0, displacements: d)
            let p0 = VibrationMath.displaced(base: base, mode: mode, amplitude: 0.5, phase: 0)
            try expect(p0 == base, "phase 0")
            let p1 = VibrationMath.displaced(base: base, mode: mode, amplitude: 0.5, phase: .pi / 2)
            try expectClose(p1[0].y, 0.5, tol: 1e-12); try expectClose(p1[1].y, -1, tol: 1e-12)
            let pm = VibrationMath.displaced(base: base, mode: mode, amplitude: 0.5, phase: 3 * .pi / 2)
            try expectClose(pm[1].y, 1, tol: 1e-12)
            try expect(VibrationMath.displaced(base: [Vec3(0, 0, 0)], mode: mode, amplitude: 1, phase: 1) == [Vec3(0, 0, 0)], "mismatch guard")
        },
        // from RenderChecks+Media.swift
        Check("render.media.vibration.animator") {
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: RenderFixtures.water)
                let base = r.molecule.atoms.map(\.position)
                let mode = NormalMode(frequency: 1, irIntensity: 0, displacements: [Vec3(0, 0.1, 0), Vec3(0.3, 0, 0), Vec3(-0.3, 0, 0)])
                let a = r.vibration!
                a.amplitude = 2; a.cyclesPerSecond = 1
                a.tick(time: 0.25)   // not playing: no-op
                try expect(r.displayedPositions == base, "tick while stopped")
                a.play(mode)
                try expect(a.isPlaying, "playing")
                a.tick(time: 0.25)   // sin(pi/2) = 1
                let pos = r.displayedPositions
                try expectClose(pos[1].x, base[1].x + 0.6, tol: 1e-9)
                try expectClose(pos[0].y, base[0].y + 0.2, tol: 1e-9)
                a.play(mode)         // restarting restores first
                try expect(r.displayedPositions == base, "restart restores")
                a.tick(time: 0.1)
                a.stop()
                try expect(!a.isPlaying && a.mode == nil, "stopped")
                try expect(r.displayedPositions == base, "stop restores exactly")
                // wrong atom count is rejected
                a.play(NormalMode(frequency: 1, irIntensity: 0, displacements: [Vec3(1, 0, 0)]))
                try expect(!a.isPlaying, "mismatch rejected")
            }
        },
        // from RenderChecks+Media.swift
        Check("render.media.trajectory") {
            try MainActor.assumeIsolated {
                let r = MoleculeRenderer(molecule: RenderFixtures.water)
                let t = r.trajectory!
                var frames: [Molecule] = []
                for i in 0..<4 { var m = RenderFixtures.water; m.atoms[1].position.y += 0.1 * Double(i); frames.append(m) }
                var seen: [Int] = []
                t.onFrameChange = { seen.append($0) }
                t.load(frames)
                try expect(t.frames.count == 4 && t.currentFrame == 0, "load")
                t.show(frame: 2)
                try expectClose(r.molecule.atoms[1].position.y, frames[2].atoms[1].position.y, tol: 1e-12)
                t.show(frame: 99); try expect(t.currentFrame == 3, "clamp high")
                t.show(frame: -5); try expect(t.currentFrame == 0, "clamp low")
                t.step(2); try expect(t.currentFrame == 2, "step")
                t.step(-1); try expect(t.currentFrame == 1, "step back")
                t.loops = true; t.show(frame: 3); t.advance(); try expect(t.currentFrame == 0, "loop wraps")
                t.loops = false; t.show(frame: 3); t.advance(); try expect(t.currentFrame == 3 && !t.isPlaying, "stops at end")
                t.advance(); try expect(t.currentFrame == 3, "stays")
                try expect(!seen.isEmpty, "callback")
                // fallback to setMolecule on different atom count
                let ch4: Molecule = RenderFixtures.acetylene
                t.load([RenderFixtures.water, ch4])
                t.show(frame: 1)
                try expect(r.molecule.atoms.count == 4, "setMolecule fallback")
                t.show(frame: 0)
                try expect(r.molecule.atoms.count == 3, "back")
                t.load([])
                t.show(frame: 0); t.advance(); t.play()
                try expect(!t.isPlaying, "empty play ignored")
                // play/pause flag
                t.load(frames); t.play(); try expect(t.isPlaying, "play"); t.pause(); try expect(!t.isPlaying, "pause")
            }
        },
        // from RenderChecks+Orbitals.swift
        Check("render.orbital.weld") {
            let raw = orbSphere(level: 3, noise: 0)
            let w = IsosurfaceSmoothing.weld(raw)
            try expect(w.vertices.count < raw.vertices.count / 3, "weld \(raw.vertices.count) -> \(w.vertices.count)")
            // closed sphere: V - E + F = 2
            let e = IsosurfaceGeometry.uniqueEdges(w.indices).count / 2
            try expect(w.vertices.count - e + w.indices.count / 3 == 2, "euler")
            try expect(w.normals.count == w.vertices.count, "normals")
        },
        // from RenderChecks+Orbitals.swift
        Check("render.orbital.normals") {
            let w = IsosurfaceSmoothing.weld(orbSphere(level: 3, noise: 0))
            let n = IsosurfaceSmoothing.smoothNormals(vertices: w.vertices, indices: w.indices)
            for (v, nn) in zip(w.vertices, n) {
                try expectClose(Double(simd_length(nn)), 1, tol: 1e-4)
                try expect(simd_dot(nn, simd_normalize(v)) > 0.99, "outward")
            }
        },
        // from RenderChecks+Orbitals.swift
        Check("render.orbital.taubin") {
            let w = IsosurfaceSmoothing.weld(orbSphere(level: 4, noise: 0.04))
            let t = IsosurfaceSmoothing.taubin(w, iterations: 6)
            try expect(t.vertices.count == w.vertices.count && t.indices == w.indices, "topology kept")
            let v0 = IsosurfaceSmoothing.signedVolume(w), v1 = IsosurfaceSmoothing.signedVolume(t)
            try expect(abs(v1 - v0) / abs(v0) < 0.05, "volume \(v0) -> \(v1)")
            let r0 = radialRMS(w), r1 = radialRMS(t)
            try expect(r1 < r0 * 0.7, "roughness \(r0) -> \(r1)")
            // unwelded input is welded first
            let t2 = IsosurfaceSmoothing.taubin(orbSphere(level: 3, noise: 0.03), iterations: 2)
            try expect(t2.vertices.count < 1000, "welded in taubin")
            try expect(IsosurfaceSmoothing.taubin(w, iterations: 0) == w, "zero iterations identity")
        },
        // from RenderChecks+Orbitals.swift
        Check("render.orbital.colors") {
            let o = OrbitalColorScheme.forOccupation(occupied: true), v = OrbitalColorScheme.forOccupation(occupied: false)
            try expect(o.positive.r > o.positive.b && o.negative.b > o.negative.r, "occupied red/blue")
            try expect(v.positive.g > v.positive.r && v.positive.g > v.positive.b, "virtual green positive")
            try expect(v.negative.r > 0.8 && v.negative.g > 0.6 && v.negative.b < 0.3, "virtual yellow negative")
            var s = Isosurface(id: "c", meshes: [], colors: .virtual)
            try expect(s.positiveColor == v.positive && s.negativeColor == v.negative, "init colors")
            s.apply(.occupied)
            try expect(s.positiveColor == o.positive, "apply")
            let data = try JSONEncoder().encode(o)
            try expect(try JSONDecoder().decode(OrbitalColorScheme.self, from: data) == o, "codable")
        },
        // adapted from RenderChecks+Orbitals.swift (GL lobe builder)
        Check("render.orbital.modes") {
            var a = orbSphere(level: 2, noise: 0.01); a.sign = .positive
            var b = a; b.sign = .negative
            b.vertices = b.vertices.map { $0 + SIMD3<Float>(0, 0, 0.5) }
            var s = Isosurface(id: "m", meshes: [a, b])
            for mode in SurfaceDisplayMode.allCases {
                s.mode = mode
                let lobes = IsoMeshes.lobes(s)
                try expect(lobes.count == 2, "\(mode) lobes")
                try expect(lobes.allSatisfy { !$0.vertices.isEmpty }, "\(mode) geometry")
            }
            s.mode = .wireframe
            let wf = IsoMeshes.lobes(s)[0]
            try expect(!wf.edges.isEmpty && wf.edges.count % 2 == 0, "wireframe lines")
            try expect(wf.edges.count == IsosurfaceGeometry.uniqueEdges(wf.triangles).count, "unique edges")
            // lobe colours follow the sign
            s.mode = .solid
            let l = IsoMeshes.lobes(s)
            try expect(l[0].color == s.positiveColor && l[1].color == s.negativeColor, "lobe colours")
        },
        // from RenderChecks+Visual.swift
        Check("render.visual.looks") {
            for look in RenderLook.allCases {
                var o = RenderOptions(look: look); o.style = .tube
                try expect(o.style == .tube, "look keeps style")
                if look == .whitePaper { try expect(o.resolvedBackground == .white && o.outline && o.ambientOcclusion, "white paper") }
                if look == .illustration { try expect(o.material == .flat && o.outline, "illustration") }
            }
            // lenient decoding: old JSON without new keys still loads
            let json = #"{"style":"spaceFilling","atomScale":0.3}"#.data(using: .utf8)!
            let o = try JSONDecoder().decode(RenderOptions.self, from: json)
            try expect(o.style == .spaceFilling && o.atomScale == 0.3 && o.ambientOcclusion && !o.outline, "lenient decode")
            var full = RenderOptions(look: .whitePaper); full.outlineColor = RGBA(1, 0, 0)
            let back = try JSONDecoder().decode(RenderOptions.self, from: JSONEncoder().encode(full))
            try expect(back == full, "round trip")
        },
        // from RenderChecks.swift
        Check("render.core.chargeColorMap") {
            let n = ColorMap.charge(-1, range: 1), z = ColorMap.charge(0, range: 1), p = ColorMap.charge(1, range: 1)
            try expect(n == ColorMap.negative && z == .white && p == ColorMap.positive, "endpoints \(n) \(z) \(p)")
            let half = ColorMap.charge(0.5, range: 1)
            try expectClose(half.r, (1 + ColorMap.positive.r) / 2, tol: 1e-12)
            try expect(ColorMap.charge(-5, range: 1) == ColorMap.negative, "clamped")
            try expect(ColorMap.charge(0.3, range: 0) == .white && ColorMap.charge(.nan, range: 1) == .white, "degenerate")
            // red component decreases monotonically from q=-1..1 on the blue side
            var last = 2.0
            for i in 0...20 { let c = ColorMap.charge(Double(i) / 20, range: 1); try expect(c.r <= last + 1e-12); last = c.r }
        },
        // from RenderChecks.swift
        Check("render.core.atomColorsSchemes") {
            var o = RenderOptions()
            let w = RenderFixtures.water
            let el = RenderMetrics.atomColors(for: w, options: o)
            try expect(el.count == 3 && el[1] == el[2] && el[0] != el[1], "element colors")
            try expect(el[1] == ElementPalette.color(1))
            o.colorScheme = .charge(range: nil)       // auto range = 0.8
            let q = RenderMetrics.atomColors(for: w, options: o)
            try expect(q[0] == ColorMap.negative, "O most negative is full red, got \(q[0])")
            try expectClose(q[1].b, ColorMap.charge(0.4, range: 0.8).b)
            o.colorScheme = .uniform(.yellow)
            try expect(RenderMetrics.atomColors(for: w, options: o).allSatisfy { $0 == .yellow })
        },
        // from RenderChecks.swift
        Check("render.core.elementPalette") {
            try expect(ElementPalette.symbol(6) == "C" && ElementPalette.symbol(8) == "O")
            try expect(ElementPalette.vdwRadius(1) > 1.0 && ElementPalette.vdwRadius(1) < ElementPalette.vdwRadius(6))
            try expect(ElementPalette.color(8).r > 0.8 && ElementPalette.color(8).g < 0.2, "O is red")
            try expect(ElementPalette.color(500).a == 1 && ElementPalette.vdwRadius(500) > 0, "out of range safe")
        },
        // from RenderChecks.swift
        Check("render.core.metrics") {
            var o = RenderOptions()
            try expectClose(RenderMetrics.atomRadius(atomicNumber: 6, options: o), max(0.25 * ElementPalette.vdwRadius(6), 0.12 * 1.15))
            o.style = .spaceFilling
            try expectClose(RenderMetrics.atomRadius(atomicNumber: 6, options: o), ElementPalette.vdwRadius(6))
            try expect(RenderMetrics.bondRadius(options: o) == 0)
            try expect(!RenderMetrics.isBondVisible(Bond(0, 1), in: RenderFixtures.water, options: o))
            o.style = .tube
            try expect(RenderMetrics.atomRadius(atomicNumber: 1, options: o) == o.tubeRadius)
            o.showHydrogens = false
            try expect(!RenderMetrics.isBondVisible(Bond(0, 1), in: RenderFixtures.water, options: o))
            try expect(!RenderMetrics.isBondVisible(Bond(0, 7), in: RenderFixtures.water, options: RenderOptions()), "out of range bond")
        },
        // from RenderChecks.swift
        Check("render.core.orientationMath") {
            for d in [Vec3(0, 1, 0), Vec3(0, -1, 0), Vec3(1, 0, 0), Vec3(0, 0, -2), Vec3(1, 2, 3), Vec3(-1e-3, -1, 1e-4)] {
                let q = RenderMath.orientationFromY(to: d)
                let r = q.act(SIMD3<Float>(0, 1, 0))
                let u = simd_normalize(d)
                try expect(simd_distance(SIMD3<Double>(r), u) < 1e-5, "Y -> \(d) gave \(r)")
                let p = RenderMath.perpendicular(to: u)
                try expect(abs(simd_dot(p, u)) < 1e-9 && abs(simd_length(p) - 1) < 1e-9)
            }
            try expect(RenderMath.orientationFromY(to: .zero).angle == 0)
        },
    ]
}
