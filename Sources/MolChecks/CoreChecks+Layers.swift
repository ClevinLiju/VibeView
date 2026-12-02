import Foundation
import simd
@testable import MolCore
import MolBuild
import MolIO
@testable import MolRender

// Layers: alignment of conformers (symmetry-aware graph matching, hydrogens paired by position) and the
// platform-neutral overlay description (MolRender/OverlayLayer.swift).
// VIBEVIEW_LAYER_FIXTURES=/some/dir also writes ibuprofen conformers (ibu_conf1/2.xyz, ibu_reordered.xyz) for UI tests.

private let ibuprofen = "CC(C)Cc1ccc(cc1)C(C)C(=O)O"

/// Ibuprofen and a second conformer: isobutyl and carboxyl turned, moved and rotated as a whole.
private func ibuprofenConformers() throws -> (Molecule, Molecule) {
    var a = try Molecule(smiles: ibuprofen)
    a.title = "ibuprofen"
    var b = a
    // C0-C1-C3-C4 (isobutyl) and C10-C12 bond (carboxyl) torsions.
    GeometryEdit.setDihedral(&b, 0, 1, 3, 4, to: GeometryEdit.dihedral(a, 0, 1, 3, 4) + 35)
    GeometryEdit.setDihedral(&b, 9, 10, 12, 13, to: GeometryEdit.dihedral(a, 9, 10, 12, 13) + 25)
    let R = simd_double3x3(simd_quatd(angle: 1.1, axis: simd_normalize(Vec3(0.3, -1, 0.5))))
    for i in b.atoms.indices { b.atoms[i].position = R * b.atoms[i].position + Vec3(2, 5, -3) }
    b.title = "ibuprofen conformer"
    return (a, b)
}

/// The same molecule with its atoms listed in another order (bonds renumbered).
private func permuted(_ m: Molecule, _ order: [Int]) -> Molecule {
    var out = Molecule(title: m.title)
    var newIndex = [Int](repeating: 0, count: m.atoms.count)
    for (k, old) in order.enumerated() { newIndex[old] = k; var a = m.atoms[old]; a.id = k; out.atoms.append(a) }
    out.bonds = m.bonds.map { Bond(newIndex[$0.a], newIndex[$0.b], order: $0.order) }
    return out
}

extension Checks {
    static let layers: [Check] = [
        Check("align.layers.conformer RMSD is reported and invariant to the rigid motion") {
            let (a, b) = try ibuprofenConformers()
            let r = try MoleculeAlignment.align(b, onto: a, atoms: .heavy)
            try expect(r.method == .order && r.matchedAtoms == 15, "\(r.method) \(r.matchedAtoms)")
            try expect(r.rmsd > 0.05 && r.rmsd < 2, "conformer rmsd \(r.rmsd)")
            // Undo the rigid motion first: same RMSD.
            var c = b
            let back = try MoleculeAlignment.align(b, onto: a, atoms: .heavy)
            c = back.transformed(c)
            let again = try MoleculeAlignment.align(c, onto: a, atoms: .heavy)
            try expect(abs(again.rmsd - r.rmsd) < 1e-6 && again.translation.x.magnitude < 1e-6, "\(again.rmsd) vs \(r.rmsd)")
            // Fitting moves the conformer onto the reference: heavy-atom centroids coincide.
            func centroid(_ m: Molecule) -> Vec3 {
                let h = m.atoms.filter { $0.atomicNumber != 1 }
                return h.map(\.position).reduce(.zero, +) / Double(h.count)
            }
            try expect(simd_distance(centroid(r.transformed(b)), centroid(a)) < 1e-6)
            let all = try MoleculeAlignment.align(b, onto: a, atoms: .all)
            try expect(all.matchedAtoms == a.atoms.count && abs(all.heavyRMSD - all.rmsd) > 1e-4, "all-atom fit \(all.matchedAtoms)")
        },
        Check("align.layers.symmetric groups pair the way that fits best") {
            // Swap the two isobutyl methyls (with their hydrogens) by position: file order then pairs the wrong
            // methyls, the bond graph finds the swap.
            let a = try Molecule(smiles: ibuprofen)
            let adj = a.adjacency()
            let h0 = adj[0].filter { a.atoms[$0].atomicNumber == 1 }, h2 = adj[2].filter { a.atoms[$0].atomicNumber == 1 }
            try expect(h0.count == 3 && h2.count == 3, "methyl hydrogens")
            var b = a
            for (x, y) in [(0, 2)] + Array(zip(h0, h2)) {
                let t = b.atoms[x].position; b.atoms[x].position = b.atoms[y].position; b.atoms[y].position = t
            }
            let byOrder = MoleculeAlignment.fit(b, a, Dictionary(uniqueKeysWithValues: a.atoms.indices.filter { a.atoms[$0].atomicNumber != 1 }.map { ($0, $0) }), method: .order)
            try expect(byOrder.rmsd > 0.3, "order pairing is off \(byOrder.rmsd)")
            let r = try MoleculeAlignment.align(b, onto: a, atoms: .heavy)
            try expect(r.method == .connectivity && r.rmsd < 1e-6 && r.mapping[0] == 2, "\(r.method) \(r.rmsd) \(String(describing: r.mapping[0]))")
            let all = try MoleculeAlignment.align(b, onto: a, atoms: .all)
            try expect(all.rmsd < 1e-6 && all.matchedAtoms == a.atoms.count, "all atoms \(all.rmsd)")
        },
        Check("align.layers.reordered conformer with shuffled hydrogens") {
            let (a, b) = try ibuprofenConformers()
            // Heavy atoms reversed, hydrogens shuffled deterministically.
            let heavy = b.atoms.indices.filter { b.atoms[$0].atomicNumber != 1 }
            var hs = b.atoms.indices.filter { b.atoms[$0].atomicNumber == 1 }
            var seed: UInt64 = 7
            for i in stride(from: hs.count - 1, to: 0, by: -1) {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                hs.swapAt(i, Int(seed >> 33) % (i + 1))
            }
            let shuffled = permuted(b, hs + heavy.reversed())
            let ref = try MoleculeAlignment.align(b, onto: a, atoms: .all)
            let r = try MoleculeAlignment.align(shuffled, onto: a, atoms: .all)
            try expect(r.method == .connectivity && r.matchedAtoms == a.atoms.count, "\(r.method) \(r.matchedAtoms)")
            try expect(abs(r.rmsd - ref.rmsd) < 1e-3, "same RMSD as in file order: \(r.rmsd) vs \(ref.rmsd)")
            let heavyFit = try MoleculeAlignment.align(shuffled, onto: a, atoms: .heavy)
            let heavyRef = try MoleculeAlignment.align(b, onto: a, atoms: .heavy)
            try expect(abs(heavyFit.rmsd - heavyRef.rmsd) < 1e-6, "heavy \(heavyFit.rmsd) vs \(heavyRef.rmsd)")
            if let dir = ProcessInfo.processInfo.environment["VIBEVIEW_LAYER_FIXTURES"], !dir.isEmpty {
                let u = URL(fileURLWithPath: dir, isDirectory: true)
                try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
                var s = shuffled; s.title = "ibuprofen, atoms reordered"
                try XYZFormat.write(a).write(to: u.appendingPathComponent("ibu_conf1.xyz"), atomically: true, encoding: .utf8)
                try XYZFormat.write(b).write(to: u.appendingPathComponent("ibu_conf2.xyz"), atomically: true, encoding: .utf8)
                try XYZFormat.write(s).write(to: u.appendingPathComponent("ibu_reordered.xyz"), atomically: true, encoding: .utf8)
            }
        },
        Check("render.layers.overlayLayer description") {
            let m = RenderFixtures.water
            var base = RenderOptions()
            base.style = .cartoon
            base.atomMask = AtomVisibilityMask(state: [1, 1, 1])
            let o = OverlayLayer.baseOptions(base)
            try expect(o.style == .ballAndStick && o.atomMask.state.isEmpty, "cartoon → ball and stick, no mask")
            var plain = RenderOptions(); plain.style = .tube
            try expect(OverlayLayer.baseOptions(plain).style == .tube)
            let teal = RGBA(0.1, 0.65, 0.7)
            var l = OverlayLayer(molecule: m, opacity: 1.4, tint: teal)
            try expect(l.clampedOpacity == 1 && l.atomColors(options: o) == [teal, teal, teal])
            try expect(l.renderOptions(base: plain).splitBondColors, "a tint colours the bonds")
            l.tint = nil
            try expect(l.atomColors(options: o) == RenderMetrics.atomColors(for: m, options: o), "element colours")
            try expect(l.renderOptions(base: plain).splitBondColors == plain.splitBondColors)
            var hidden = l; hidden.visible = false
            var empty = l; empty.molecule = Molecule()
            try expect(OverlayLayer.drawn([l, hidden, empty]).count == 1)
            try expect(OverlayLayer.positions([l, hidden]) == m.atoms.map(\.position))
        },
    ]
}
