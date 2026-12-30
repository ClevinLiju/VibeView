import Foundation
import MolSIMD
import MolCore
import MolBuild

// Solvent boxes (MolBuild/SolventBox.swift): number of molecules from the density, no overlaps across the boundary, rigid molecules, the structure untouched.

private func molecules(_ m: Molecule, from first: Int) -> [[Int]] {
    Dictionary(grouping: m.atoms.indices.filter { $0 >= first }, by: { m.atoms[$0].residue!.seq }).sorted { $0.key < $1.key }.map(\.value)
}

/// Smallest distance between atoms of different molecules, by kind: heavy–heavy, with one hydrogen, H–H. Periodic when the molecule has a cell.
private func closest(_ m: Molecule, _ owner: [Int]) -> (heavy: Double, mixed: Double, hydrogen: Double) {
    let e = m.cell.map { $0.lengths }
    var out = (heavy: 9.0, mixed: 9.0, hydrogen: 9.0), p = m.positions, from = Array(p.indices)
    // The atoms and the copies of them within 4 Å outside the box.
    if let e, let o = m.cell?.origin {
        for i in p.indices { for k in 0..<3 { p[i][k] -= e[k] * ((p[i][k] - o[k]) / e[k]).rounded(.down) } }
        for k in 0..<3 { for i in p.indices {
            if p[i][k] - o[k] < 4 { var q = p[i]; q[k] += e[k]; p.append(q); from.append(from[i]) }
            if o[k] + e[k] - p[i][k] < 4 { var q = p[i]; q[k] -= e[k]; p.append(q); from.append(from[i]) }
        } }
    }
    for (i, j) in NeighborGrid(positions: p, cellSize: 3).pairs(within: 3) where owner[from[i]] != owner[from[j]] {
        let h = (m.atoms[from[i]].atomicNumber == 1 ? 1 : 0) + (m.atoms[from[j]].atomicNumber == 1 ? 1 : 0), d = simd_distance(p[i], p[j])
        if h == 0 { out.heavy = min(out.heavy, d) } else if h == 1 { out.mixed = min(out.mixed, d) } else { out.hydrogen = min(out.hydrogen, d) }
    }
    return out
}

private func owners(_ m: Molecule, solute: Int) -> [Int] { m.atoms.indices.map { $0 < solute ? 0 : m.atoms[$0].residue!.seq } }

extension Checks {
    static let buildSolvent: [Check] = [
        Check("build.solvent.density") {
            // 25 Å of water: 0.9982 g/cm³ · 15625 Å³ · 0.60221 / 18.015 = 521.4 molecules; 216 of them fill 18.64 Å.
            let w = try SolventBox.build(Molecule(), Solvent.named("water")!, .edge(25))
            try expect(w.count == 521 && w.molecule.atoms.count == 1563 && w.molecule.formula == "H1042O521", "\(w.count) \(w.molecule.formula)")
            try expectClose(w.molecule.cellDensity!, 0.9982, tol: 0.001)
            let counted = try SolventBox.build(Molecule(), Solvent.named("h2o")!, .count(216))
            try expect(counted.count == 216); try expectClose(counted.molecule.cell!.lengths.x, 18.64, tol: 0.01)
            for s in Solvent.all {
                let r = try SolventBox.build(Molecule(), s, .edge(26)), m = r.molecule, own = owners(m, solute: 0), c = closest(m, own)
                let one = m.atoms.count / r.count, mass = m.atoms.prefix(one).reduce(0) { $0 + $1.element.mass }
                try expect(abs(m.cellDensity! - s.density) <= 0.51 * mass / 0.60221 / m.cell!.volume, "\(s.id): \(m.cellDensity!)")
                try expect(c.heavy > 2.5 && c.mixed > 1.7 && c.hydrogen > 1.7, "\(s.id): \(c)")
                try expect(m.charge == 0 && m.multiplicity == 1 && m.bonds.count % r.count == 0)
                // Every molecule in one piece and shaped like the first.
                let all = molecules(m, from: 0), shape = all[0].flatMap { a in all[0].map { m.distance(a, $0) } }
                for list in all.dropFirst() { for (a, b) in zip(shape, list.flatMap { a in list.map { m.distance(a, $0) } }) { try expectClose(a, b, tol: 1e-6) } }
                for k in 0..<3 { for list in all { let mid = list.reduce(0.0) { $0 + m.atoms[$1].position[k] } / Double(list.count); try expect(mid > -4 && mid < 30, "\(s.id): \(mid)") } }
            }
        },
        Check("build.solvent.shapes") {
            // Water 0.96 Å, 104.5°; DMSO pyramidal at S.
            let w = try SolventBox.build(Molecule(), Solvent.named("water")!, .edge(12)).molecule
            try expectClose(w.distance(0, 1), 0.97, tol: 0.03); try expectClose(w.angle(1, 0, 2), 104.5, tol: 1.5)
            let d = try SolventBox.build(Molecule(), Solvent.named("dmso")!, .edge(14)).molecule, s = d.atoms.firstIndex { $0.atomicNumber == 16 }!, n = d.neighbors(of: s)
            try expect(n.count == 3 && d.angle(n[0], s, n[1]) + d.angle(n[1], s, n[2]) + d.angle(n[0], s, n[2]) < 345)
        },
        Check("build.solvent.around") {
            var spec = PeptideBuilder.Spec(sequence: "ACDEFGHIK", shape: .alpha)
            spec.start = .acetyl
            var solute = try PeptideBuilder.build(spec).molecule
            for i in solute.atoms.indices { solute.atoms[i].position += Vec3(30, -12, 7) }
            let r = try SolventBox.build(solute, Solvent.named("water")!, .padding(10), distance: 2.2), m = r.molecule, n = solute.atoms.count
            try expect(Array(m.atoms.prefix(n)) == solute.atoms && Array(m.bonds.prefix(solute.bonds.count)) == solute.bonds && m.charge == solute.charge && m.title == solute.title, "the structure changed")
            let own = owners(m, solute: n), c = closest(m, own)
            try expect(c.heavy > 2.5 && c.mixed > 1.7 && c.hydrogen > 1.7, "\(c)")
            var nearest = 9.0
            let grid = NeighborGrid(positions: solute.positions, cellSize: 3)
            for a in m.atoms.dropFirst(n) { for i in grid.neighbors(of: a.position, within: 3) { nearest = min(nearest, simd_distance(a.position, solute.atoms[i].position)) } }
            try expect(nearest > 2.15, "\(nearest) Å to the structure")
            // Protein in water: about 1.0 g/cm³ together. The box is the structure plus 10 Å on each side.
            try expectClose(m.cellDensity!, 1.02, tol: 0.05)
            let lo = solute.atoms.map(\.position.x).min()!; try expectClose(m.cell!.origin.x, lo - 10, tol: 1e-6)
            // A shell: no cell, everything within 6 Å, and about its volume in water.
            let s = try SolventBox.build(solute, Solvent.named("water")!, .shell(6)), deep = NeighborGrid(positions: solute.positions, cellSize: 6)
            try expect(s.molecule.cell == nil && s.count > 100 && s.count < r.count, "\(s.count)")
            for list in molecules(s.molecule, from: n) { try expect(list.contains { !deep.neighbors(of: s.molecule.atoms[$0].position, within: 6).isEmpty }) }
            // The same seed gives the same packing, another one another.
            let again = try SolventBox.build(solute, Solvent.named("water")!, .shell(6)), other = try SolventBox.build(solute, Solvent.named("water")!, .shell(6), seed: 2)
            try expect(again.molecule == s.molecule && other.molecule != s.molecule)
        },
        Check("build.solvent.refused") {
            let w = Solvent.named("water")!, one = try SMILES3D.build("CCO")
            func message(_ f: () throws -> Void) -> String { do { try f(); return "" } catch { return error.localizedDescription } }
            try expect(message { _ = try SolventBox.build(Molecule(), w, .edge(3)) }.contains("too small"))
            try expect(message { _ = try SolventBox.build(Molecule(), w, .shell(5)) }.contains("needs a structure"))
            try expect(message { _ = try SolventBox.build(Molecule(), w, .edge(200)) }.contains("50000"))
            try expect(message { _ = try SolventBox.build(Molecule(), w, .count(.max)) }.contains("50000"))
            try expect(message { _ = try SolventBox.build(Molecule(), w, .edge(.nan)) }.contains("edge") && message { _ = try SolventBox.build(one, w, .padding(-1)) }.contains("deep"))
            var cell = one; cell.cell = UnitCell(a: 10, b: 10, c: 10, alpha: 90, beta: 90, gamma: 90)
            try expect(message { _ = try SolventBox.build(cell, w, .padding(5)) }.contains("unit cell"))
            try expect(message { _ = try SolventBox.build(one, w, .padding(8), cancelled: { true }) } == "Cancelled.")
        },
    ]
}
