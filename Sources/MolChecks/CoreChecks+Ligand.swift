import Foundation
import MolCore
import MolIO
import simd

// Ligand interactions (LigandInteractions.swift) on real binding sites and made-up pairs, and the diagram's layout.
// Sites: residues within 7.6 Å of the ligand, from the PDB (public domain, CC0).

extension Checks {
    private struct SiteFile { var m: Molecule; var groups: [Int]; var names: [String]; var labels: [String]; var water: [Bool]; var ligand: [Int] }

    private static func site(_ file: String, ligand: String) throws -> SiteFile {
        let url = testDataURL("io/pdb/" + file)
        let records = try PDBFormat.parse(String(contentsOf: url, encoding: .utf8)).atomRecords[0]
        let m = try MolecularFileLoader.load(url: url).molecules[0]   // with its bonds
        try expect(m.atoms.count == records.count)
        var groups: [Int] = [], names: [String] = [], labels: [String] = []
        for r in records {
            let l = "\(r.resName)\(r.resSeq)\(r.iCode)"
            if labels.last != l { labels.append(l); names.append(r.resName) }
            groups.append(labels.count - 1)
        }
        let k = names.firstIndex(of: ligand) ?? -1
        return SiteFile(m: m, groups: groups, names: names, labels: labels, water: names.map { $0 == "HOH" }, ligand: groups.indices.filter { groups[$0] == k })
    }

    private static func describe(_ c: LigandInteractions.Contact, _ s: SiteFile) -> String {
        func n(_ a: [Int]) -> String { a.count == 1 ? (s.m.atoms[a[0]].label ?? "?") : "\(a.count)" }
        return "\(c.kind.rawValue) \(s.labels[c.group]) \(n(c.partnerAtoms))-\(n(c.ligandAtoms)) \(String(format: "%.2f", c.distance))"
    }

    /// A molecule from (element, x, y, z, group) and bonds.
    private static func scene(_ a: [(Int, Double, Double, Double, Int)], _ b: [(Int, Int, BondOrder)]) -> (Molecule, [Int]) {
        let m = Molecule(atoms: a.enumerated().map { Atom(id: $0, atomicNumber: $1.0, position: Vec3($1.1, $1.2, $1.3)) }, bonds: b.map { Bond($0.0, $0.1, order: $0.2) })
        return (m, a.map(\.4))
    }

    private static func ring(_ z: Double, _ x: Double = 0, group: Int, tilt: Double = 0) -> [(Int, Double, Double, Double, Int)] {
        (0..<6).map { k in
            let t = Double(k) * .pi / 3, u = 1.39 * cos(t), v = 1.39 * sin(t)
            return (6, x + u * cos(tilt), v, z + u * sin(tilt), group)
        }
    }
    private static func ringBonds(_ s: Int) -> [(Int, Int, BondOrder)] { (0..<6).map { (s + $0, s + ($0 + 1) % 6, .aromatic) } }

    static let ligand: [Check] = [
        Check("core.ligand.3htb_jz4", check_core_ligand_3htb_jz4),
        Check("core.ligand.haemBondOrders", check_core_ligand_haemBondOrders),
        Check("core.ligand.4hhb_haem", check_core_ligand_4hhb_haem),
        Check("core.ligand.hydrogenBondAngle", check_core_ligand_hydrogenBondAngle),
        Check("core.ligand.rings", check_core_ligand_rings),
        Check("core.ligand.saltBridgeAndHalogen", check_core_ligand_saltBridgeAndHalogen),
        Check("core.ligand.waters", check_core_ligand_waters),
        Check("core.ligand.layout", check_core_ligand_layout),
    ]

    private static func check_core_ligand_3htb_jz4() throws {
        // 2-Propylphenol in T4 lysozyme L99A/M102Q: the phenol O–H…OE1 of Gln 102 is the one polar contact
        // (Boyce et al., J. Mol. Biol. 2009, 394, 747); the rest of the pocket is hydrophobic.
        let s = try site("3htb_jz4_site.pdb", ligand: "JZ4")
        let c = LigandInteractions.find(in: s.m, ligand: s.ligand, groups: s.groups, names: s.names, water: s.water)
        let all = c.map { describe($0, s) }
        let h = c.filter { $0.kind == .hydrogenBond }
        // Ala 99 O is 3.46 Å away, but at an angle the O–H cannot reach.
        try expect(h.count == 1 && s.labels[h[0].group] == "GLN102" && h[0].detail == "donor" && abs(h[0].distance - 2.641) < 0.001, "\(all)")
        try expect(c.allSatisfy { [.hydrogenBond, .hydrophobic].contains($0.kind) }, "\(all)")
        let touch = Set(c.filter { $0.kind == .hydrophobic }.map { s.labels[$0.group] })
        try expect(touch.isSuperset(of: ["ALA99", "LEU118", "LEU121", "LEU133", "LEU84", "PHE114", "PHE153", "VAL103", "VAL87"]), "\(touch.sorted())")
        try expect(c.filter { $0.kind == .hydrophobic }.allSatisfy { $0.distance < 4 })
    }

    private static func check_core_ligand_haemBondOrders() throws {
        // C34H32FeN4O4: 15 double bonds, two nitrogens with one and two without, one C=O in each propionate.
        let s = try site("4hhb_haem_a_site.pdb", ligand: "HEM")
        let own = Set(s.ligand), bonds = s.m.bonds.filter { own.contains($0.a) && own.contains($0.b) }
        func z(_ i: Int) -> Int { s.m.atoms[i].atomicNumber }
        let doubles = bonds.filter { $0.order == .double }
        try expect(doubles.count == 15, "\(doubles.count) double bonds")
        var sum = [Int: Int]()
        for b in bonds { sum[b.a, default: 0] += Int(b.order.rawValue); sum[b.b, default: 0] += Int(b.order.rawValue) }
        try expect(s.ligand.allSatisfy { z($0) != 6 || sum[$0]! <= 4 }, "a carbon has more than four bonds")
        try expect(doubles.filter { z($0.a) == 7 || z($0.b) == 7 }.count == 2 && doubles.filter { z($0.a) == 8 || z($0.b) == 8 }.count == 2)
        try expect(!bonds.contains { z($0.a) == 8 && z($0.b) == 8 }, "O–O bond between the oxygens of a propionate")
    }

    private static func check_core_ligand_4hhb_haem() throws {
        // Deoxyhaemoglobin, α haem: iron on the proximal His 87 (F8), propionates to His 45 (CD3) and Lys 61 (E10).
        let s = try site("4hhb_haem_a_site.pdb", ligand: "HEM")
        let c = LigandInteractions.find(in: s.m, ligand: s.ligand, groups: s.groups, names: s.names, water: s.water)
        let all = c.map { describe($0, s) }
        let metal = c.filter { $0.kind == .metal }
        try expect(metal.count == 1 && s.labels[metal[0].group] == "HIS87" && abs(metal[0].distance - 2.143) < 0.001, "\(all)")
        try expect(Set(c.filter { $0.kind == .saltBridge }.map { s.labels[$0.group] }) == ["HIS45", "LYS61"], "\(all)")
        let touch = Set(c.filter { $0.kind == .hydrophobic }.map { s.labels[$0.group] })
        try expect(touch.isSuperset(of: ["PHE98", "LEU83", "LEU86", "LEU91", "LEU101", "LEU136", "VAL93"]), "\(all)")
        try expect(!c.contains { $0.kind == .hydrogenBond && s.labels[$0.group] == "HIS87" }, "the coordinated nitrogen neither donates nor accepts")
    }

    private static func check_core_ligand_hydrogenBondAngle() throws {
        // Methanol O–H, free to turn, with an amide oxygen 2.8 Å away: C–O…O at 109.5° is straight, at 40° it is not.
        for (angle, found) in [(109.5, true), (150.0, true), (40.0, false)] {
            let t = angle * .pi / 180
            let (m, g) = scene([(6, 1.43, 0, 0, 0), (8, 0, 0, 0, 0), (8, 2.8 * cos(t), 2.8 * sin(t), 0, 1), (6, 2.8 * cos(t) - 0.6, 2.8 * sin(t) + 1.07, 0, 1), (7, 2.8 * cos(t) - 1.9, 2.8 * sin(t) + 1.1, 0, 1)],
                               [(0, 1, .single), (2, 3, .double), (3, 4, .single)])
            let c = LigandInteractions.find(in: m, ligand: [0, 1], groups: g, names: ["LIG", "GLN"], water: [false, false])
            try expect(c.contains { $0.kind == .hydrogenBond && $0.detail == "donor" && $0.partnerAtoms == [2] && abs($0.distance - 2.8) < 1e-9 && $0.angle == nil } == found, "\(angle)°: \(c)")
        }
        // A backbone N–H points away from its two carbons: 180° in line, nothing at a right angle to it.
        for (x, y, found) in [(0.0, 2.9, true), (2.9, 0.0, false)] {
            let (m, g) = scene([(8, x, y, 0, 0), (6, x + 0.3, y + 1.2, 0, 0), (7, 0, 0, 0, 1), (6, -1.2, -0.7, 0, 1), (6, 1.2, -0.7, 0, 1), (8, 1.3, -1.9, 0, 1)],
                               [(0, 1, .double), (2, 3, .single), (2, 4, .single), (4, 5, .double)])
            let c = LigandInteractions.find(in: m, ligand: [0, 1], groups: g, names: ["LIG", "GLY"], water: [false, false]).filter { $0.kind == .hydrogenBond }
            try expect(c.count == (found ? 1 : 0), "\(c)")
            if found { try expect(c[0].detail == "acceptor" && abs((c[0].angle ?? 0) - 180) < 0.01, "\(c)") }
        }
    }

    private static func check_core_ligand_rings() throws {
        // Parallel at 3.6 Å with an offset of 1.5 Å, T-shaped at 5.0 Å, too far at 5.6 Å, too much offset.
        for (z, x, tilt, want) in [(3.6, 1.5, 0.0, "parallel"), (5.0, 0.0, Double.pi / 2, "T-shaped"), (5.6, 0.0, 0.0, ""), (3.6, 2.6, 0.0, "")] {
            let (m, g) = scene(ring(0, group: 0) + ring(z, x, group: 1, tilt: tilt), ringBonds(0) + ringBonds(6))
            let c = LigandInteractions.find(in: m, ligand: Array(0..<6), groups: g, names: ["LIG", "PHE"], water: [false, false]).filter { $0.kind == .stacking }
            try expect(c.map(\.detail) == (want.isEmpty ? [] : [want]), "\(z) \(x): \(c)")
            if let s = c.first { try expectClose(s.distance, (z * z + x * x).squareRoot(), tol: 1e-6); try expectClose(s.angle ?? -1, tilt * 180 / .pi, tol: 1e-4) }
        }
        // Lysine's ammonium 4.2 Å above the ring; the same nitrogen as an amide is no cation.
        for (order, want) in [(BondOrder.single, 1), (.double, 0)] {
            let (m, g) = scene(ring(0, group: 0) + [(7, 0.3, 0, 4.2, 1), (6, 0.3, 0, 5.7, 1), (8, 1.3, 0, 6.3, 1)], ringBonds(0) + [(6, 7, .single), (7, 8, order)])
            let c = LigandInteractions.find(in: m, ligand: Array(0..<6), groups: g, names: ["LIG", "LYS"], water: [false, false]).filter { $0.kind == .cationPi }
            try expect(c.count == want, "\(c)")
        }
    }

    private static func check_core_ligand_saltBridgeAndHalogen() throws {
        // Acetate and an ammonium: one salt bridge (4.0 Å from the middle of the oxygens), and no hydrogen bond besides.
        let (m, g) = scene([(6, -1.5, 0, 0, 0), (6, 0, 0, 0, 0), (8, 0.65, 1.1, 0, 0), (8, 0.65, -1.1, 0, 0), (7, 4.65, 0, 0, 1), (6, 6.1, 0, 0, 1)],
                           [(0, 1, .single), (1, 2, .double), (1, 3, .single), (4, 5, .single)])
        let c = LigandInteractions.find(in: m, ligand: [0, 1, 2, 3], groups: g, names: ["ACT", "LYS"], water: [false, false])
        try expect(c.count == 1 && c[0].kind == .saltBridge && c[0].detail == "anion" && abs(c[0].distance - 4) < 1e-9, "\(c)")
        // C–Cl…O=C: straight at chlorine, 120° at oxygen, 3.1 Å. Fluorine does not count, nor does a bent C–Cl…O.
        for (z, bend, want) in [(17, 0.0, 1), (9, 0.0, 0), (17, 60.0, 0)] {
            let t = bend * .pi / 180
            let (m, g) = scene([(6, -1.74 * cos(t), 1.74 * sin(t), 0, 0), (z, 0, 0, 0, 0), (8, 3.1, 0, 0, 1), (6, 3.71, 1.06, 0, 1), (6, 5.2, 1.06, 0, 1)], [(0, 1, .single), (2, 3, .double), (3, 4, .single)])
            let c = LigandInteractions.find(in: m, ligand: [0, 1], groups: g, names: ["LIG", "GLY"], water: [false, false]).filter { $0.kind == .halogenBond }
            try expect(c.count == want, "\(z) \(bend): \(c)")
            if want == 1 { try expect(abs(c[0].distance - 3.1) < 1e-9 && abs((c[0].angle ?? 0) - 180) < 1e-3) }
        }
    }

    private static func check_core_ligand_waters() throws {
        let (m, g) = scene([(6, 1.2, 0, 0, 0), (8, 0, 0, 0, 0), (8, -2.8, 0, 0, 1)], [(0, 1, .double)])
        let names = ["LIG", "HOH"], water = [false, true]
        try expect(LigandInteractions.find(in: m, ligand: [0, 1], groups: g, names: names, water: water).isEmpty)
        let c = LigandInteractions.find(in: m, ligand: [0, 1], groups: g, names: names, water: water, includeWater: true)
        try expect(c.count == 1 && c[0].kind == .hydrogenBond && c[0].detail == "acceptor", "\(c)")
    }

    private static func check_core_ligand_layout() throws {
        // Naphthalene-sized drawing with 30 labels: none covers an atom or another label, and it is the same every time.
        let d = try Depictor.depict(smiles: "CCOc1ccc2ccccc2c1C(=O)NCCO")
        let nodes = (0..<30).map { LigandDiagramLayout.Node(anchors: [d.points[($0 * 7) % d.points.count]], half: Vec2(1.2, 0.33), rank: $0 % 4) }
        let bonds = d.molecule.bonds.map { ($0.a, $0.b) }
        let t0 = Date()
        let at = LigandDiagramLayout.place(nodes, atoms: d.points, bonds: bonds)
        // 0.04 s optimised; an unoptimised build on a CI machine needs over 5 s.
        let seconds = Date().timeIntervalSince(t0)
        try expect(seconds < 20, "too slow: \(seconds) s")
        for i in 0..<30 {
            for j in 0..<i { try expect(abs(at[i].x - at[j].x) >= 2.4 + 0.2 || abs(at[i].y - at[j].y) >= 0.66 + 0.2, "labels \(i) and \(j)") }
            for p in d.points { try expect(abs(p.x - at[i].x) > 1.2 || abs(p.y - at[i].y) > 0.33, "label \(i) on an atom") }
        }
        try expect(at == LigandDiagramLayout.place(nodes, atoms: d.points, bonds: bonds))
        try expect(LigandDiagramLayout.place([], atoms: d.points, bonds: bonds).isEmpty)
    }
}
