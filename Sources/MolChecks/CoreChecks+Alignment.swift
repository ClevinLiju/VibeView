import Foundation
import MolSIMD
import MolCore

// Layer alignment (MolCore/Alignment.swift): Kabsch fit, RMSD, atom matching by file order or through the bond graph,
// symmetric groups paired the way that fits best, hydrogens paired by position. Ported from the macOS checks
// (CoreChecks+Depiction.swift on main) plus shuffled-order and symmetry cases.

/// SMILES with its crude layout made non-planar (deterministic), so fits are fully 3D.
fileprivate func alignSample(_ smiles: String) throws -> Molecule {
    var m = try Molecule(smiles: smiles)
    for i in m.atoms.indices { m.atoms[i].position += Vec3(0.11 * sin(Double(i) * 1.3), 0.07 * cos(Double(i) * 0.7), 0.35 * sin(Double(i) * 2.1)) }
    return m
}

/// `m` with its atoms listed in the order `perm` (new atom k is old atom perm[k]), bonds renumbered, then moved rigidly.
fileprivate func permuted(_ m: Molecule, _ perm: [Int], rotation: simd_double3x3, shift: Vec3) -> Molecule {
    var inv = [Int](repeating: 0, count: perm.count)
    for (k, old) in perm.enumerated() { inv[old] = k }
    var out = Molecule()
    for (k, old) in perm.enumerated() {
        var a = m.atoms[old]
        a.id = k
        a.position = rotation * a.position + shift
        out.atoms.append(a)
    }
    out.bonds = m.bonds.map { Bond(inv[$0.a], inv[$0.b], order: $0.order) }
    return out
}

fileprivate let alignRotation = simd_double3x3(simd_quatd(angle: 0.9, axis: simd_normalize(Vec3(1, 2, 3))))

extension Checks {
    static let alignment: [Check] = [
        Check("align.kabsch recovers a rigid motion (file order)") {
            let m = try alignSample("CC(=O)Nc1ccc(O)cc1")
            let moved = permuted(m, Array(m.atoms.indices), rotation: alignRotation, shift: Vec3(4, -2, 7))
            let r = try MoleculeAlignment.align(moved, onto: m, atoms: .heavy)
            try expect(r.rmsd < 1e-6 && r.method == .order, "rmsd \(r.rmsd) \(r.method)")
            let all = try MoleculeAlignment.align(moved, onto: m, atoms: .all)
            try expect(all.rmsd < 1e-6 && all.mapping.count == m.atoms.count, "\(all.rmsd) \(all.mapping.count)")
            // The returned transform puts every atom on the reference.
            let t = all.transformed(moved)
            try expect(Geometry.rmsd(t.atoms.map(\.position), m.atoms.map(\.position)) < 1e-6)
        },
        Check("align.kabsch RMSD of a known displacement") {
            // Two atoms of four shifted by 0.2 Å along z after an otherwise perfect fit: the fit RMSD is below the
            // unfitted 0.1414 Å and above zero.
            let m = try alignSample("C1CCC1")
            var d = m
            d.atoms[0].position.z += 0.2; d.atoms[2].position.z += 0.2
            let r = try MoleculeAlignment.align(d, onto: m, atoms: .heavy)
            try expect(r.rmsd > 0.01 && r.rmsd < 0.1415, "rmsd \(r.rmsd)")
        },
        Check("align.graph matches shuffled atom order") {
            let m = try alignSample("OCC(C)N")
            let n = m.atoms.count
            // Reverse order (macOS check) and a scrambled order, both rotated.
            let rev = permuted(m, Array((0..<n).reversed()), rotation: alignRotation, shift: Vec3(1, 1, 1))
            let r = try MoleculeAlignment.align(rev, onto: m, atoms: .heavy)
            try expect(r.method == .connectivity && r.rmsd < 1e-6, "\(r.method) \(r.rmsd)")
            let all = try MoleculeAlignment.align(rev, onto: m, atoms: .all)
            try expect(all.rmsd < 1e-6 && all.mapping.count == n, "\(all.rmsd) \(all.mapping.count)")
            var perm = Array(0..<n)
            var seed: UInt64 = 7
            for i in stride(from: n - 1, to: 0, by: -1) {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                perm.swapAt(i, Int(seed >> 33) % (i + 1))
            }
            let shuffled = permuted(m, perm, rotation: alignRotation.transpose, shift: Vec3(-3, 2, 0.5))
            let s = try MoleculeAlignment.align(shuffled, onto: m, atoms: .all)
            try expect(s.rmsd < 1e-6 && s.mapping.count == n, "shuffled all-atom rmsd \(s.rmsd)")
            // Order-only matching can't do it (elements differ position by position, or the fit is poor).
            let orderOnly = try? MoleculeAlignment.align(shuffled, onto: m, atoms: .heavy, matchByConnectivity: false)
            try expect(orderOnly == nil || orderOnly!.rmsd > 0.1, "order-only rmsd \(orderOnly?.rmsd ?? -1)")
        },
        Check("align.symmetric phenyl flip paired by bonds") {
            // Paracetamol with its ring flipped in the file (ortho/meta carbons and their hydrogens swapped): the order
            // mapping misfits, the bond-graph mapping that swaps them back gives RMSD 0.
            let m = try alignSample("CC(=O)Nc1ccc(O)cc1")
            // Heavy atoms: C0 C1 O2 N3 C4 C5 C6 C7 O8 C9 C10; ring C4-C5-C6-C7(-O8)-C9-C10.
            var perm = Array(m.atoms.indices)
            perm.swapAt(5, 10); perm.swapAt(6, 9)
            let hOf: (Int) -> Int? = { c in m.bonds.first { ($0.a == c && m.atoms[$0.b].atomicNumber == 1) || ($0.b == c && m.atoms[$0.a].atomicNumber == 1) }
                .map { $0.a == c ? $0.b : $0.a } }
            for (x, y) in [(5, 10), (6, 9)] { if let hx = hOf(x), let hy = hOf(y) { perm.swapAt(hx, hy) } }
            let flipped = permuted(m, perm, rotation: alignRotation, shift: Vec3(2, 0, -1))
            let ord = try MoleculeAlignment.align(flipped, onto: m, atoms: .heavy, matchByConnectivity: false)
            try expect(ord.rmsd > 0.05, "order mapping should misfit (\(ord.rmsd))")
            let r = try MoleculeAlignment.align(flipped, onto: m, atoms: .heavy)
            try expect(r.method == .connectivity && r.rmsd < 1e-6, "\(r.method) \(r.rmsd)")
            let all = try MoleculeAlignment.align(flipped, onto: m, atoms: .all)
            try expect(all.rmsd < 1e-6 && all.mapping.count == m.atoms.count, "all-atom \(all.rmsd)")
        },
        Check("align.methyl hydrogens paired by position") {
            // Ethanol with two methyl hydrogens swapped in the file and the methyl a little rotated: an all-atom fit pairs
            // the hydrogens by position, so it is far better than the file order's.
            let m = try alignSample("CCO")
            let hs = m.atoms.indices.filter { i in m.atoms[i].atomicNumber == 1 && m.bonds.contains { ($0.a == i && $0.b == 0) || ($0.b == i && $0.a == 0) } }
            try expect(hs.count == 3, "methyl hydrogens \(hs)")
            var perm = Array(m.atoms.indices)
            perm.swapAt(hs[0], hs[1])
            let swapped = permuted(m, perm, rotation: alignRotation, shift: .zero)
            let ord = try MoleculeAlignment.align(swapped, onto: m, atoms: .all, matchByConnectivity: false)
            let best = try MoleculeAlignment.align(swapped, onto: m, atoms: .all)
            try expect(best.rmsd < 1e-6 && ord.rmsd > 0.1, "best \(best.rmsd) order \(ord.rmsd)")
            // Heavy-atom fit ignores hydrogens altogether.
            let heavy = try MoleculeAlignment.align(swapped, onto: m, atoms: .heavy)
            try expect(heavy.matchedAtoms == 3 && heavy.rmsd < 1e-6, "\(heavy.matchedAtoms) \(heavy.rmsd)")
        },
        Check("align.graph-only matching skips file order") {
            let m = try alignSample("CCO")
            let moved = permuted(m, Array(m.atoms.indices), rotation: alignRotation, shift: Vec3(0, 3, 0))
            let r = try MoleculeAlignment.align(moved, onto: m, atoms: .heavy, matchByOrder: false)
            try expect(r.method == .connectivity && r.rmsd < 1e-6, "\(r.method) \(r.rmsd)")
        },
        Check("align.different molecules are refused") {
            let a = try Molecule(smiles: "CCO"), b = try Molecule(smiles: "CCN")
            do { _ = try MoleculeAlignment.align(a, onto: b); try expect(false, "should throw") }
            catch let e as AlignmentError { try expect(e.description.contains("correspond"), e.description) }
            let c = try Molecule(smiles: "CCCO")
            do { _ = try MoleculeAlignment.align(a, onto: c); try expect(false, "should throw") }
            catch let e as AlignmentError { try expect(e.description.contains("different numbers"), e.description) }
        },
        Check("align.H2 falls back to all atoms") {
            var h2 = Molecule()
            h2.atoms = [Atom(id: 0, atomicNumber: 1, position: Vec3(0, 0, 0)), Atom(id: 1, atomicNumber: 1, position: Vec3(0.74, 0, 0))]
            h2.addBond(0, 1, order: .single)
            let moved = permuted(h2, [0, 1], rotation: alignRotation, shift: Vec3(1, 2, 3))
            let r = try MoleculeAlignment.align(moved, onto: h2, atoms: .heavy)
            try expect(r.rmsd < 1e-6 && r.matchedAtoms == 2, "\(r.rmsd) \(r.matchedAtoms)")
        },
    ]
}
