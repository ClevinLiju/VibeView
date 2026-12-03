import Foundation
import simd
import MolCore
import MolIO
import MolAnalysis
@testable import MolRender

// 0.5.2 on the OpenGL renderer: Auto chain colours, water spheres, residue focus with polar contacts, residue hover
// names, symmetry elements drawn in 3D, camera framing.

private func onMain<T>(_ f: @MainActor () throws -> T) throws -> T { try MainActor.assumeIsolated { try f() } }

@MainActor private func proteinRenderer() throws -> MoleculeRenderer {
    let p = MoleculeRenderer(molecule: try ProteinFixture.molecule())
    p.proteinRecords = PDBProteinRecords.parse(ProteinFixture.text)
    p.viewSize = CGSize(width: 800, height: 600)
    var o = p.options; o.style = .cartoon; p.options = o
    return p
}

private func ammonia() -> Molecule {
    var m = Molecule()
    m.atoms.append(Atom(id: 0, atomicNumber: 7, position: Vec3(0, 0, 0.38)))
    for k in 0..<3 {
        let a = Double(k) * 2 * .pi / 3
        m.atoms.append(Atom(id: k + 1, atomicNumber: 1, position: Vec3(0.94 * cos(a), 0.94 * sin(a), 0)))
        m.bonds.append(Bond(0, k + 1))
    }
    return m
}

extension Checks {
    static let renderGLFocusSymmetry: [Check] = [
        Check("render.gl.protein.autoChainColours") {
            try onMain {
                let p = try proteinRenderer()
                let prot = p.proteinStructure()
                try expect(prot.chains.count >= 2, "two chains")
                try expect(CartoonLayerBuilder.effectiveColoring(prot, options: p.options) == .chain, "Auto is by chain")
                let m = p.molecule
                let colors = p.currentColors
                // Heme carbons take their chain's colour; heme nitrogens keep the element colour.
                guard let fe = m.atoms.firstIndex(where: { $0.atomicNumber == 26 }),
                      let tag = p.residueTag(of: fe) else { throw CheckFailure(description: "no heme iron") }
                let heme = ResidueContext(molecule: m, records: p.proteinRecords, protein: prot).residueAtoms(of: fe)
                let k = prot.chains.firstIndex(of: tag.chain) ?? -1
                try expect(k >= 0, "heme chain \(tag.chain)")
                let chainC = CartoonLayerBuilder.chainColors[k % CartoonLayerBuilder.chainColors.count]
                let hc = heme.filter { m.atoms[$0].atomicNumber == 6 }
                try expect(!hc.isEmpty && hc.allSatisfy { colors[$0] == chainC }, "heme carbons in the chain colour")
                let hn = heme.filter { m.atoms[$0].atomicNumber == 7 }
                try expect(hn.allSatisfy { colors[$0] == ElementPalette.color(7) }, "heme N keeps the element colour")
            }
        },
        Check("render.gl.protein.waterSpheres") {
            try onMain {
                let p = try proteinRenderer()
                let prot = p.proteinStructure()
                let m = p.molecule
                let waters = m.atoms.indices.filter { prot.waterAtoms[$0] }
                try expect(!waters.isEmpty, "fixture has water")
                let st = p.options.atomMask.state
                let oxygens = waters.filter { m.atoms[$0].atomicNumber == 8 }
                try expect(oxygens.allSatisfy { st[$0] == 0 }, "water oxygens drawn")
                try expect(waters.filter { m.atoms[$0].atomicNumber == 1 }.allSatisfy { st[$0] == 1 }, "water H hidden")
                try expect(p.geometry.displayedAtoms.contains(oxygens[0]), "water sphere in the scene data")
                try expect(p.currentColors[oxygens[0]] == CartoonLayerBuilder.waterColor, "water colour")
                var o = p.options; o.cartoonHidesWater = true; p.options = o
                try expect(oxygens.allSatisfy { p.options.atomMask.state[$0] == 1 }, "Hide water hides them")
            }
        },
        Check("render.gl.protein.focus") {
            try onMain {
                let p = try proteinRenderer()
                let m = p.molecule
                guard let fe = m.atoms.firstIndex(where: { $0.atomicNumber == 26 }) else { throw CheckFailure(description: "no Fe") }
                let lines0 = p.lineData.count
                guard let f = p.focus(onAtom: fe, animated: false) else { throw CheckFailure(description: "no focus") }
                try expect(f.tag.name == "HEM", "focused the heme (\(f.tag.name))")
                try expect(f.center.contains(fe) && f.shown.count > f.center.count, "neighbours shown (\(f.shown.count))")
                try expect(!f.contacts.isEmpty, "polar contacts")
                try expect(f.contacts.allSatisfy { $0.distance >= 2.5 && $0.distance <= 3.5 }, "contact distances")
                let st = p.options.atomMask.state
                try expect(f.shown.filter { m.atoms[$0].atomicNumber != 1 }.allSatisfy { st[$0] == 0 }, "shown heavy atoms drawn")
                p.refreshDirtyOverlays()
                try expect(p.lineData.count > lines0 && p.lineData.count % SceneData.cylinderStride == 0, "contact dashes in the line data")
                // Camera flew in: the view centres on the heme and is much closer than the whole-protein fit.
                let fr = ResidueFocusMath.framing(f, molecule: m)
                try expect(simd_distance(p.camera.target, fr.center) < 1e-6 && fr.radius <= 14, "framed on the focus")
                let want = CameraMath.fitDistance(radius: fr.radius, verticalFOVDegrees: p.camera.fieldOfView, aspect: 800.0 / 600, margin: p.camera.fitMargin)
                try expect(abs(p.camera.distance - want) < 1e-6 && fr.radius >= 4, "focus distance \(p.camera.distance) vs \(want), radius \(fr.radius)")
                // Hover names the residue.
                p.performHover(at: p.project(m.atoms[fe].position)?.point)
                if case .atom(let h) = p.hovered, let t = p.hoverTooltip(), let tag = p.residueTag(of: h) {
                    try expect(t.title == tag.label || (tag.isWater && t.title == "Water"), "tooltip names the residue (\(t.title))")
                } else { throw CheckFailure(description: "hover did not hit an atom") }
                // A ribbon click finds a residue.
                let prot = p.proteinStructure()
                let ca = prot.residues.first { $0.ca >= 0 }!.ca
                p.fitToView(animated: false)
                if let pt = p.project(m.atoms[ca].position)?.point {
                    try expect(p.ribbonResidue(at: pt) != nil, "ribbon residue under a CA")
                }
                let sideChain = f.shown.subtracting(f.center).filter { prot.polymerAtoms[$0] && p.options.atomMask.state[$0] == 0 }
                try expect(!sideChain.isEmpty, "neighbouring side chains drawn while focused")
                p.clearFocus()
                try expect(p.focus == nil && sideChain.allSatisfy { p.options.atomMask.state[$0] != 0 }, "focus cleared")
                _ = p.focus(onAtom: fe, animated: false)
                p.setMolecule(m)
                try expect(p.focus == nil, "a new structure drops the focus")
            }
        },
        Check("render.gl.protein.focusWater") {
            try onMain {
                let p = try proteinRenderer()
                let prot = p.proteinStructure()
                let m = p.molecule
                guard let w = m.atoms.indices.first(where: { prot.waterAtoms[$0] && m.atoms[$0].atomicNumber == 8 }),
                      let f = p.makeFocus(atom: w) else { throw CheckFailure(description: "no water focus") }
                try expect(f.tag.isWater && f.summary.hasPrefix("Water · "), "water focus label \(f.summary)")
                // A water shows only residues it touches.
                let ctx = ResidueContext(molecule: m, records: p.proteinRecords, protein: prot)
                let others = f.shown.subtracting(f.center)
                try expect(others.allSatisfy { j in f.contacts.contains { ctx.residueAtoms(of: $0.b).contains(j) } }, "only contact residues")
            }
        },
        Check("render.gl.symmetry.elements") {
            try onMain {
                let m = ammonia()
                let r = MoleculeRenderer(molecule: m)
                r.viewSize = CGSize(width: 400, height: 300)
                let g = Symmetry.detect(m, tolerance: 0.1)
                try expect(g.schoenflies == "C3v", "NH3 is C3v (\(g.schoenflies))")
                let list = SymmetryOverlay.listed(g.elements)
                try expect(list.count == 4, "C3 + 3 σv listed (\(list.count))")
                let titles = list.map { $0.element.title(principal: g.principalAxis) }
                try expect(titles.filter { $0 == "σv mirror plane" }.count == 3 && titles.contains("C3 axis"), "titles \(titles)")
                r.refreshDirtyOverlays()
                let l0 = r.lineData.count, p0 = r.planeData.indices.count
                guard let ov = SymmetryOverlay.make(molecule: m, result: g, shown: Set(list.map(\.index))) else { throw CheckFailure(description: "overlay") }
                r.symmetryOverlay = ov
                r.refreshDirtyOverlays()
                try expect(r.lineData.count > l0, "axis and rims drawn")
                try expect(r.planeData.indices.count > p0 && r.planeData.indices.allSatisfy { Int($0) < r.planeData.vertices.count / 10 }, "plane discs drawn")
                // The C3 axis passes through N along z.
                guard case .rotation(let axis, 3)? = ov.elements.first(where: { if case .rotation(_, 3) = $0 { return true }; return false }) else {
                    throw CheckFailure(description: "no C3")
                }
                try expect(abs(abs(axis.z) - 1) < 1e-6, "C3 along z")
                r.symmetryOverlay = nil
                r.refreshDirtyOverlays()
                try expect(r.lineData.count == l0 && r.planeData.indices.count == p0, "cleared")
            }
        },
        Check("render.gl.symmetry.refinedNearSymmetric") {
            try onMain {
                var m = ammonia()
                m.atoms[1].position += Vec3(0.03, -0.02, 0.02)   // slightly off C3v
                let g = Symmetry.detect(m, tolerance: 0.1)
                try expect(g.schoenflies == "C3v", "loose detection still C3v (\(g.schoenflies))")
                guard let ov = SymmetryOverlay.make(molecule: m, result: g, shown: [0]) else { throw CheckFailure(description: "overlay") }
                try expect(ov.elements.count == g.elements.count, "every element refined")
                for e in ov.elements {
                    if case .rotation(let a, _) = e { try expect(abs(simd_length(a) - 1) < 1e-9, "unit axis") }
                    if case .reflection(let n) = e { try expect(abs(simd_length(n) - 1) < 1e-9, "unit normal") }
                }
                // Shapes: one solid rod with caps for a Cn axis, disc + rim for a plane.
                let shapes = SymmetryOverlay(center: .zero, radius: 2, elements: [.rotation(axis: Vec3(0, 0, 1), order: 3), .reflection(normal: Vec3(1, 0, 0)), .improperRotation(axis: Vec3(0, 0, 1), order: 4), .inversion],
                                             shown: [0, 1, 2, 3]).shapes()
                let rods = shapes.filter { if case .rod = $0 { return true }; return false }.count
                let discs = shapes.filter { if case .disc = $0 { return true }; return false }.count
                let rings = shapes.filter { if case .ring = $0 { return true }; return false }.count
                let spheres = shapes.filter { if case .sphere = $0 { return true }; return false }.count
                try expect(rods > 2 && discs == 2 && rings == 1 && spheres == 3, "shapes \(rods) \(discs) \(rings) \(spheres)")
            }
        },
        Check("render.gl.camera.fitAspect") {
            try onMain {
                let r = MoleculeRenderer(molecule: ammonia())
                try expect(abs(r.camera.fitMargin - 1.4) < 1e-12, "0.5.2 fit margin")
                r.viewSize = CGSize(width: 300, height: 600)   // narrow view
                r.fitToView(animated: false)
                let s = r.boundingSphere()
                let d = CameraMath.fitDistance(radius: s.radius, verticalFOVDegrees: r.camera.fieldOfView, aspect: 0.5, margin: 1.4)
                try expect(abs(r.camera.distance - d) < 1e-6, "fit uses the real aspect ratio")
                // Every atom projects inside the narrow view.
                for a in r.molecule.atoms {
                    guard let p = r.project(a.position)?.point else { throw CheckFailure(description: "behind camera") }
                    try expect(p.x > 0 && p.x < 300 && p.y > 0 && p.y < 600, "atom inside the view")
                }
            }
        },
        Check("render.gl.protein.loadTime") {
            try onMain {
                let m = try ProteinFixture.molecule()
                let t0 = Date()
                let p = MoleculeRenderer(molecule: m)
                p.proteinRecords = PDBProteinRecords.parse(ProteinFixture.text)
                var o = p.options; o.style = .cartoon; p.options = o
                let dt = Date().timeIntervalSince(t0)
                print(String(format: "    protein cartoon setup %.2f s", dt))
                try expect(dt < 20, "cartoon setup took \(dt) s")
            }
        },
    ]
}
