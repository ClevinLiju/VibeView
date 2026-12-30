import Foundation
import MolSIMD
import MolCore
@testable import MolIO

// Disorder, displacement ellipsoids and coordinates in other units. The structures are made up; what they must give was
// worked out by hand (see each check).

/// A CIF from its cell, operations and atom loop.
private func cif(_ cell: [Double], ops: [String] = ["x,y,z"], sites: String, columns: [String] = ["occupancy", "disorder_group"], more: String = "") -> String {
    let c = zip(["length_a", "length_b", "length_c", "angle_alpha", "angle_beta", "angle_gamma"], cell).map { "_cell_\($0) \($1)\n" }.joined()
    return "data_test\n" + c + "loop_\n_symmetry_equiv_pos_as_xyz\n" + ops.map { "'\($0)'\n" }.joined()
        + "loop_\n_atom_site_label\n_atom_site_type_symbol\n_atom_site_fract_x\n_atom_site_fract_y\n_atom_site_fract_z\n"
        + columns.map { "_atom_site_\($0)\n" }.joined() + sites + "\n" + more
}

/// CF3 in two orientations (0.65 and 0.35, turned by 60°) on an ordered carbon, and a water oxygen in two places of which the
/// second has the larger share. All in PART 1 and PART 2, without assembly names, as SHELXL writes them.
private let twoParts: String = {
    var s = "C1 C 0.5 0.5 0.35 1 .\nC2 C 0.5 0.5 0.5 1 .\n"
    for (k, group) in ["A", "B"].enumerated() {
        for n in 0..<3 {
            let t = Double(n) * 2 * .pi / 3 + Double(k) * .pi / 3
            s += "F\(n + 1)\(group) F \(0.5 + 0.1263 * cos(t)) \(0.5 + 0.1263 * sin(t)) 0.5447 \(k == 0 ? "0.65(1)" : "0.35(1)") \(k + 1)\n"
        }
    }
    return cif([10, 10, 10, 90, 90, 90], sites: s + "O1A O 0.1 0.1 0.1 0.20 1\nO1B O 0.16 0.1 0.1 0.80 2")
}()

extension Checks {
    static let ioDisorder: [Check] = [
        Check("io.disorder.parts") {
            var m = try CrystalCIFFormat.parse(twoParts)
            m.perceiveBonds()
            let d = try unwrap(m.disorder)
            // Two independent parts, told apart by place and occupancy; of each the larger share is shown.
            try expect(d.assemblies.map { $0.components.map(\.occupancy) } == [[0.65, 0.35], [0.2, 0.8]], "\(d.assemblies)")
            try expect(m.atoms.compactMap(\.label) == ["C1", "C2", "F1A", "F2A", "F3A", "O1B"], "\(m.atoms.compactMap(\.label))")
            try expect(m.formula == "C2F3O" && d.hidden.count == 4, m.formula)
            try expect(m.bonds.count == 4, "C–C and three C–F: \(m.bonds)")

            // Everything: the F of the two orientations are 1.26 Å apart and must not be bonded.
            let all = m.showing(.all)
            try expect(all.formula == "C2F6O2" && all.disorder?.hidden.isEmpty == true, all.formula)
            try expect(all.bonds.count == 7 && !all.bonds.contains { all.atoms[$0.a].atomicNumber == 9 && all.atoms[$0.b].atomicNumber == 9 }, "\(all.bonds)")
            var again = all
            again.perceiveBonds()
            try expect(again.bonds == all.bonds)

            // One part changed on its own, then back: the structure is the same again, order of atoms included.
            let other = m.showing(.component(1), assembly: 0)
            try expect(other.atoms.compactMap(\.label) == ["C1", "C2", "F1B", "F2B", "F3B", "O1B"], "\(other.atoms.compactMap(\.label))")
            try expect(other.bonds.count == 4 && other.atoms.enumerated().allSatisfy { $0.offset == $0.element.id })
            let back = other.showing(.major)
            try expect(back.atoms == m.atoms && back.bonds == m.bonds && back.disorder!.hidden.count == 4 && back.disorder!.hidden.allSatisfy { h in d.hidden.contains { $0.label == h.label && $0.position == h.position } })
            try expect(all.showing(.major).atoms == m.atoms)
            try expect(m.showing(.component(7)) == m && m.showing(.major) == m, "nothing to change")
        },
        Check("io.disorder.symmetryElement") {
            // CO on an inversion centre (PART -1): each half of the time one way round. The cell holds one molecule, not two
            // superposed ones; with body centring, two.
            // (The centres are chosen so that no molecule crosses the edge of the cell, where it would be cut.)
            for (ops, molecules, at) in [(["x,y,z", "-x,-y,-z"], 1, 0.5), (["x,y,z", "-x,-y,-z", "x+1/2,y+1/2,z+1/2", "-x+1/2,-y+1/2,-z+1/2"], 2, 0.25)] {
                let sites = "C1 C \(at + 0.055) \(at) \(at) 0.5 -1\nO1 O \(at - 0.055) \(at) \(at) 0.5 -1"
                var m = try CrystalCIFFormat.parse(cif([10, 10, 10, 90, 90, 90], ops: ops, sites: sites))
                m.perceiveBonds()
                let d = try unwrap(m.disorder)
                try expect(d.assemblies.count == 1 && d.assemblies[0].components.map(\.occupancy) == [0.5, 0.5], "\(d.assemblies)")
                try expect(m.atoms.count == 2 * molecules && m.bonds.count == molecules && d.hidden.count == 2 * molecules, "\(m.atoms.count) atoms, \(m.bonds.count) bonds")
                for b in m.bonds { try expect(m.atoms[b.a].atomicNumber != m.atoms[b.b].atomicNumber) }
                let all = m.showing(.all)
                try expect(all.atoms.count == 4 * molecules && all.bonds.count == 2 * molecules, "\(all.bonds)")
                let turned = m.showing(.component(1))
                try expect(turned.atoms.count == 2 * molecules && turned.bonds.count == molecules && turned.atoms.map(\.position) != m.atoms.map(\.position))
            }
            // A group that meets no image of itself (general position) has no alternative.
            let far = try CrystalCIFFormat.parse(cif([10, 10, 10, 90, 90, 90], ops: ["x,y,z", "-x,-y,-z"], sites: "C1 C 0.25 0.25 0.25 0.5 -1"))
            try expect(far.disorder == nil && far.atoms.count == 2)
        },
        Check("io.disorder.sharedSites") {
            // Fe and Co share two positions in the same proportions: one choice. Fe2+ and Fe3+ in one place are both iron.
            let s = "Fe1 Fe 0 0 0 0.7 .\nCo1 Co 0 0 0 0.3 .\nFe2 Fe 0.5 0.5 0 0.7 .\nCo2 Co 0.5 0.5 0 0.3 .\nFe3 Fe 0 0.5 0.5 0.4 .\nFe4 Fe 0 0.5 0.5 0.6 .\nO1 O 0.5 0 0 0.5 ."
            let m = try CrystalCIFFormat.parse(cif([5, 5, 5, 90, 90, 90], sites: s))
            let d = try unwrap(m.disorder)
            try expect(d.assemblies.count == 1 && d.assemblies[0].components.map(\.name) == ["Fe", "Co"], "\(d.assemblies)")
            try expect(m.formula == "Fe3O" && m.showing(.component(1)).formula == "Co2FeO", m.formula)
            try expect(m.atoms.last?.occupancy == 0.5 && m.atoms.last?.disorder == nil, "a partly occupied site stays")
        },
        Check("io.disorder.assembliesAndSupercell") {
            // Named assemblies are taken as they are. In a supercell each copy follows, the atoms not shown too.
            let s = "C1 C 0.1 0.1 0.1 0.6 A 1\nN1 N 0.15 0.1 0.1 0.4 A 2\nC2 C 0.6 0.6 0.6 0.3 B 1\nN2 N 0.65 0.6 0.6 0.7 B 2"
            let m = try CrystalCIFFormat.parse(cif([10, 10, 10, 90, 90, 90], sites: s, columns: ["occupancy", "disorder_assembly", "disorder_group"]))
            try expect(m.disorder?.assemblies.map(\.name) == ["A", "B"] && m.atoms.compactMap(\.label) == ["C1", "N2"])
            let big = m.supercell(2, 1, 1)
            try expect(big.atoms.count == 4 && big.disorder?.hidden.count == 4)
            let x = big.showing(.component(1), assembly: 0)
            try expect(x.formula == "N4", x.formula)
            try expect(x.atoms.filter { $0.label == "N1" }.map { ($0.position.x * 100).rounded() / 100 }.sorted() == [1.5, 11.5])
            // Written and read again: occupancies, and the alternatives when all are shown.
            let text = CrystalCIFFormat.write(m.showing(.all)), back = try CrystalCIFFormat.parse(text)
            try expect(back.atoms.count == 2 && back.disorder?.hidden.count == 2 && back.disorder?.assemblies.map { $0.components.map(\.occupancy) } == [[0.6, 0.4], [0.3, 0.7]], text)
            let one = try CrystalCIFFormat.parse(CrystalCIFFormat.write(m))
            try expect(one.atoms.map(\.occupancy) == [0.6, 0.7] && one.disorder == nil)
            // Sessions keep it.
            let stored = try JSONDecoder().decode(Molecule.self, from: JSONEncoder().encode(m))
            try expect(stored == m)
        },
        Check("io.disorder.altLoc") {
            let pdb = """
            ATOM      1  N   SER A   5      11.000  10.000  10.000  1.00 10.00           N
            ATOM      2  CA  SER A   5      12.450  10.000  10.000  1.00 10.00           C
            ATOM      3  C   SER A   5      13.000  11.420  10.000  1.00 10.00           C
            ATOM      4  O   SER A   5      12.280  12.410  10.000  1.00 10.00           O
            ATOM      5  CB ASER A   5      12.950   9.260   8.760  0.40 10.00           C
            ATOM      6  CB BSER A   5      13.000   9.200  11.200  0.60 10.00           C
            ATOM      7  OG ASER A   5      14.370   9.260   8.760  0.40 10.00           O
            ATOM      8  OG BSER A   5      14.420   9.200  11.200  0.60 10.00           O
            END
            """
            let f = try PDBFormat.parse(pdb).withPerceivedBondOrders(), m = f.models[0]
            try expect(f.droppedAltLocAtoms == 2 && m.atoms.count == 6, "\(m.atoms.count)")
            let d = try unwrap(m.disorder)
            try expect(d.assemblies.count == 1 && d.assemblies[0].name == "SER A5" && d.assemblies[0].components.map(\.name) == ["A", "B"] && d.assemblies[0].major == 1, "\(d.assemblies)")
            let a = m.showing(.component(0))
            try expect(a.atoms.compactMap(\.label) == ["N", "CA", "C", "O", "CB", "OG"] && a.atoms[4].position.z == 8.76)
            try expect(Set(a.bonds.map { [$0.a, $0.b] }) == [[0, 1], [1, 2], [2, 3], [1, 4], [4, 5]], "\(a.bonds)")
            try expect(a.bonds.first { $0.a == 2 && $0.b == 3 }?.order == .double, "C=O stays")
            try expect(a.atoms[5].residue?.name == "SER" && a.atoms[5].residue?.seq == 5)
            let all = m.showing(.all)
            try expect(all.atoms.count == 8 && all.bonds.count == 7, "\(all.bonds)")
            try expect(all.showing(.major).atoms == m.atoms)
        },
        Check("io.disorder.badInput") {
            // Nonsense in the new columns must neither stop the reader nor lose atoms.
            let s = "C1 C 0.1 0.1 0.1 ? ?\nC2 C 0.3 0.1 0.1 -4 abc\nC3 C 0.5 0.1 0.1 1e9 99999999999999999999\nC4 C 0.7 0.1 0.1 nan -9223372036854775808"
            let m = try CrystalCIFFormat.parse(cif([10, 10, 10, 90, 90, 90], sites: s, more: "loop_\n_atom_site_aniso_label\n_atom_site_aniso_U_11\nC1 0.1\n"))
            try expect(m.atoms.count == 4 && m.atoms.allSatisfy { $0.displacement == nil && $0.occupancy == nil })
            var stray = m
            stray.atoms[0].disorder = DisorderTag(assembly: 9, component: -3)
            stray.disorder = Disorder(assemblies: [], hidden: stray.atoms)
            try expect(stray.showing(.major).atoms.count == 4 && stray.showing(.component(0), assembly: 5).atoms.count == 4)
            stray.perceiveBonds()
        },
        Check("io.adp.toCartesian") {
            // An isotropic atom has U_ij = Uiso·cos(angle between a*_i and a*_j) in the axes of a CIF: hexagonal U12 = U/2.
            let hex = UnitCell(a: 5, b: 5, c: 8, alpha: 90, beta: 90, gamma: 120)
            var u = Displacement.cartesian(fractional: Displacement.fractional(cif: [0.04, 0.04, 0.04, 0.02, 0, 0], cell: hex), cell: hex)
            for (x, y) in zip(u, [0.04, 0.04, 0.04, 0, 0, 0]) { try expectClose(x, y, tol: 1e-12) }
            let (al, be, ga) = (82.0 * Double.pi / 180, 97.0 * Double.pi / 180, 111.0 * Double.pi / 180)
            let c12 = (cos(al) * cos(be) - cos(ga)) / (sin(al) * sin(be)), c13 = (cos(al) * cos(ga) - cos(be)) / (sin(al) * sin(ga)), c23 = (cos(be) * cos(ga) - cos(al)) / (sin(be) * sin(ga))
            let tri = UnitCell(a: 6, b: 7, c: 9, alpha: 82, beta: 97, gamma: 111)
            u = Displacement.cartesian(fractional: Displacement.fractional(cif: [0.05, 0.05, 0.05, 0.05 * c12, 0.05 * c13, 0.05 * c23], cell: tri), cell: tri)
            for (x, y) in zip(u, [0.05, 0.05, 0.05, 0, 0, 0]) { try expectClose(x, y, tol: 1e-12) }
            // Monoclinic, U11 alone: motion along a, larger by 1/sin²β.
            let mono = UnitCell(a: 6, b: 7, c: 9, alpha: 90, beta: 110, gamma: 90), s = sin(110 * Double.pi / 180)
            u = Displacement.cartesian(fractional: Displacement.fractional(cif: [0.03, 0, 0, 0, 0, 0], cell: mono), cell: mono)
            for (x, y) in zip(u, [0.03 / (s * s), 0, 0, 0, 0, 0]) { try expectClose(x, y, tol: 1e-12) }
            let back = Displacement.cif(cartesian: u, cell: mono)
            for (x, y) in zip(back, [0.03, 0, 0, 0, 0, 0]) { try expectClose(x, y, tol: 1e-12) }
            // Principal axes: diag(0.01, 0.04, 0.09) turned by 30° about z.
            let turned = Displacement.turned([0.01, 0.04, 0.09, 0, 0, 0], by: VecMath.rotationMatrix(axis: Vec3(0, 0, 1), degrees: 30))
            let ax = try unwrap(Displacement.axes(turned))
            try expectClose(simd_length(ax[0]), 0.1, tol: 1e-9); try expectClose(simd_length(ax[1]), 0.2, tol: 1e-9); try expectClose(simd_length(ax[2]), 0.3, tol: 1e-9)
            try expectClose(abs(ax[0].x), 0.1 * cos(Double.pi / 6), tol: 1e-9); try expectClose(abs(ax[0].y), 0.05, tol: 1e-9)
            // Not positive definite (U12² > U11·U22), or no number at all: no ellipsoid.
            try expect(Displacement.axes([0.02, 0.02, 0.02, 0.03, 0, 0]) == nil && Displacement.axes([-0.01]) == nil && Displacement.axes([.nan]) == nil && Displacement.axes([1, 2]) == nil)
        },
        Check("io.adp.crystalCIF") {
            // Trigonal: the threefold axis turns the long axis of the ellipsoid by 120° with the atom. U11 = 0.12, U22 = 0.03 and
            // U12 = 0.015 is an ellipsoid with its axes along a and across it (isotropic 0.03 has U12 = 0.015).
            let columns = ["U_iso_or_equiv", "adp_type"]
            let aniso = "loop_\n_atom_site_aniso_label\n" + ["11", "22", "33", "12", "13", "23"].map { "_atom_site_aniso_U_\($0)\n" }.joined()
            let m = try CrystalCIFFormat.parse(cif([10, 10, 8, 90, 90, 120], ops: ["x,y,z", "-y,x-y,z", "-x+y,-x,z"], sites: "O1 O 0.2 0 0 0.05 Uani\nH1 H 0.3 0 0 0.06 Uiso\nN1 N 0.2 0.5 0.5 ? ?",
                                                   columns: columns, more: aniso + "O1 0.12(1) 0.03 0.03 0.015 0 0\n"))
            let o = m.atoms.filter { $0.atomicNumber == 8 }
            try expect(o.count == 3 && m.atoms.filter { $0.atomicNumber == 1 }.allSatisfy { $0.displacement == [0.06] } && m.atoms.filter { $0.atomicNumber == 7 }.allSatisfy { $0.displacement == nil })
            // Largest principal value 0.12·(a·a*)²… with U_cif = 0.03·(isotropic) + 0.09 on U11: 0.03 + 0.09/sin²120° = 0.15.
            for (k, a) in o.enumerated() {
                let long = try unwrap(Displacement.axes(a.displacement ?? []))[2]
                try expectClose(simd_length_squared(long), 0.15, tol: 1e-9)
                let angle = Double(k) * 2 * .pi / 3
                try expectClose(abs(simd_dot(simd_normalize(long), Vec3(cos(angle), sin(angle), 0))), 1, tol: 1e-9)
            }
            // The same tensor as Bij = 8π²Uij, and as βij = 2π² a*_i a*_j Uij in an orthogonal cell (a* = 1/a).
            let b = 8 * Double.pi * Double.pi, beta = 2 * Double.pi * Double.pi
            for (tag, v) in [("B", [0.01 * b, 0.02 * b, 0.03 * b, 0.004 * b, 0, 0]),
                             ("beta", [0.01 * beta / 25, 0.02 * beta / 36, 0.03 * beta / 49, 0.004 * beta / 30, 0, 0])] {
                let text = cif([5, 6, 7, 90, 90, 90], sites: "C1 C 0.1 0.1 0.1 1", columns: ["occupancy"],
                               more: "loop_\n_atom_site_aniso_label\n" + ["11", "22", "33", "12", "13", "23"].map { "_atom_site_aniso_\(tag)_\($0)\n" }.joined() + "C1 " + v.map { "\($0)" }.joined(separator: " ") + "\n")
                let u = try unwrap(CrystalCIFFormat.parse(text).atoms[0].displacement)
                for (x, y) in zip(u, [0.01, 0.02, 0.03, 0.004, 0, 0]) { try expectClose(x, y, tol: 1e-12) }
            }
            // Written as P1 and read again.
            let back = try CrystalCIFFormat.parse(CrystalCIFFormat.write(m))
            for (x, y) in zip(m.atoms, back.atoms) {
                try expect(x.displacement?.count == y.displacement?.count)
                for (p, q) in zip(x.displacement ?? [], y.displacement ?? []) { try expectClose(p, q, tol: 2e-5) }
            }
        },
        Check("io.adp.pdbAndMoves") {
            // ANISOU in 10⁻⁴ Å², Cartesian already. Beside it the others are isotropic: B = 8π²U. Without ANISOU a B factor stays
            // a B factor (it can be a confidence).
            let atom = "ATOM      1  CA  ALA A   1       1.000   2.000   3.000  1.00 10.00           C\n"
            let other = "ATOM      2  CB  ALA A   1       2.500   2.000   3.000  1.00 15.79           C\n"
            let f = try PDBFormat.parse(atom + "ANISOU    1  CA  ALA A   1      400    900   1600    100   -200    300       C\n" + other + "END\n")
            let u = try unwrap(f.models[0].atoms[0].displacement)
            for (x, y) in zip(u, [0.04, 0.09, 0.16, 0.01, -0.02, 0.03]) { try expectClose(x, y, tol: 1e-12) }
            try expectClose(try unwrap(f.models[0].atoms[1].displacement)[0], 0.2, tol: 1e-4)
            try expect(try PDBFormat.parse(atom + other + "END\n").models[0].atoms.allSatisfy { $0.displacement == nil })
            // A quarter turn about z: x → y, y → −x.
            let q = VecMath.rotationMatrix(axis: Vec3(0, 0, 1), degrees: 90)
            var turned = f.models[0].transformed(rotation: q, translation: Vec3(1, 1, 1))
            for (x, y) in zip(turned.atoms[0].displacement!, [0.09, 0.04, 0.16, -0.01, -0.03, -0.02]) { try expectClose(x, y, tol: 1e-12) }
            turned.rotate(atoms: [0], about: .zero, axis: Vec3(0, 0, 1), degrees: -90)
            for (x, y) in zip(turned.atoms[0].displacement!, u) { try expectClose(x, y, tol: 1e-12) }
        },
        Check("io.units.suspected") {
            func xyz(_ s: String) -> Molecule { try! XYZFormat.parse(s)[0] }
            let water = "3\nw\nO 0 0 0.1173\nH 0 0.7572 -0.4692\nH 0 -0.7572 -0.4692\n"
            let ethanol = "9\ne\nC -0.7516 -0.0225 -0.0209\nC 0.6695 0.5207 0.0100\nO 1.5520 -0.5899 0.0230\nH -0.9195 -0.6466 0.8615\nH -1.4767 0.7966 -0.0186\nH -0.9152 -0.6204 -0.9218\nH 0.8276 1.1560 -0.8701\nH 0.8331 1.1319 0.9047\nH 2.4537 -0.2487 0.0426\n"
            func scaled(_ m: Molecule, _ f: Double) -> Molecule { var m = m; for i in m.atoms.indices { m.atoms[i].position *= f }; return m }
            for m in [xyz(water), xyz(ethanol)] {
                try expect(LengthUnits.suspected([m]) == nil)
                try expect(LengthUnits.suspected([scaled(m, 0.1)]) == .nanometre)
            }
            try expect(LengthUnits.suspected([scaled(xyz(ethanol), 1 / 0.529177210903)]) == .bohr)
            // Right in Å, however unusual.
            let fine: [String: String] = [
                "one atom": "1\n\nHe 0 0 0\n", "H2": "2\n\nH 0 0 0\nH 0 0 0.741\n", "Ar2": "2\n\nAr 0 0 0\nAr 0 0 3.76\n",
                "gold": "4\n\nAu 0 0 0\nAu 2.88 0 0\nAu 0 2.88 0\nAu 2.88 2.88 0\n",
                "hydrogen chain": "5\n\nH 0 0 0\nH 0 0 1\nH 0 0 2\nH 0 0 3\nH 0 0 4\n",
                "alpha carbons": "4\n\nC 0 0 0\nC 3.8 0 0\nC 3.8 3.8 0\nC 7.6 3.8 0\n", "coarse beads": "4\n\nC 0 0 0\nC 4.7 0 0\nC 4.7 4.7 0\nC 0 4.7 0\n",
                "water oxygens": "4\n\nO 0 0 0\nO 2.76 0 0\nO 2.76 2.76 0\nO 0 2.76 0\n", "rock salt": "4\n\nNa 0 0 0\nCl 2.82 0 0\nNa 2.82 2.82 0\nCl 0 2.82 0\n",
                "atoms on one point": "3\n\nC 0 0 0\nC 0 0 0\nC 0 0 0\n", "empty": "0\n\n",
            ]
            for (name, s) in fine { if let m = try? XYZFormat.parse(s).first { try expect(LengthUnits.suspected([m]) == nil, name) } }
            // Pulling a molecule apart ends far from bond lengths; its first frame says it is Å.
            try expect(LengthUnits.suspected([xyz(ethanol), scaled(xyz(ethanol), 1.9)]) == nil)
            // The conversion takes the cell along and is undone by the opposite factor.
            var cell = scaled(xyz(ethanol), 0.1)
            cell.cell = UnitCell(a: Vec3(1, 0, 0), b: Vec3(0, 1, 0), c: Vec3(0, 0, 1))
            let c = cell.converted(from: .nanometre)
            try expectClose(try unwrap(c.cell).lengths.y, 10, tol: 1e-12)
            try expectClose(simd_distance(c.atoms[0].position, xyz(ethanol).atoms[0].position), 0, tol: 1e-12)
            try expect(c.lengthScale == 10)
        },
        Check("io.units.noFalseAlarm") {
            // Every structure of the test files that is in Å: read, and as XYZ with all its frames.
            var read = 0
            for case let url as URL in ["analysis", "io"].flatMap({ FileManager.default.enumerator(at: testDataURL($0), includingPropertiesForKeys: [.fileSizeKey])?.allObjects ?? [] }) {
                guard ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max) < 20_000_000, let f = try? MolecularFileLoader.load(url: url) else { continue }
                let frames = f.molecules + (f.result?.steps ?? [])
                guard !frames.isEmpty else { continue }
                read += 1
                for m in frames { if let u = LengthUnits.suspected([m]) { throw CheckFailure(description: "\(url.lastPathComponent) taken for \(u.rawValue)") } }
            }
            try expect(read > 100, "only \(read) files read")
        },
    ]
}

private func unwrap<T>(_ v: T?, file: StaticString = #fileID, line: UInt = #line) throws -> T {
    guard let v else { throw CheckFailure(description: "\(file):\(line) unexpected nil") }
    return v
}
