import Foundation
import MolSIMD
import MolCore
import MolBuild
import MolIO

// Peptides and B-DNA (MolBuild/PolymerBuilder.swift, NucleicAcid.swift). Expected values: helix parameters of IUPAC-IUB 1970
// (Biochemistry 9, 3471) and Saenger, Principles of Nucleic Acid Structure (1984); chirality against the SMILES of the free compounds.

private typealias Atoms = [String: Vec3]

private func residues(_ m: Molecule) -> [(tag: ResidueTag, atoms: Atoms)] {
    var out: [(tag: ResidueTag, atoms: Atoms)] = []
    for a in m.atoms { if out.last?.tag != a.residue! { out.append((a.residue!, [:])) }; out[out.count - 1].atoms[a.label!] = a.position }
    return out
}

/// Turn (right-handed: positive) and climb of the screw that takes one unit onto the next.
private func screw(_ from: [Vec3], _ to: [Vec3]) -> (twist: Double, rise: Double) {
    let k = Geometry.kabsch(moving: from, target: to), r = k.rotation
    let axis = Vec3(r[1][2] - r[2][1], r[2][0] - r[0][2], r[0][1] - r[1][0])
    let angle = atan2(simd_length(axis), r[0][0] + r[1][1] + r[2][2] - 1) * 180 / .pi
    let along = simd_dot(k.translation, simd_normalize(axis))
    return along < 0 ? (-angle, -along) : (angle, along)
}

private func peptide(_ s: String, _ shape: PeptideShape = .alpha, _ change: (inout PeptideBuilder.Spec) -> Void = { _ in }) throws -> Molecule {
    var spec = PeptideBuilder.Spec(sequence: s, shape: shape)
    change(&spec)
    return try PeptideBuilder.build(spec).molecule
}

private let all20 = "ACDEFGHIKLMNPQRSTVWY"

extension Checks {
    static let buildPolymer: [Check] = [
        Check("build.peptide.angles") {
            for shape in PeptideShape.allCases {
                let r = residues(try peptide("AGSVLKDFA", shape))
                for i in r.indices {
                    let a = r[i].atoms
                    if i > 0 {
                        let p = r[i - 1].atoms
                        try expectClose(abs(VecMath.dihedral(p["CA"]!, p["C"]!, a["N"]!, a["CA"]!)), 180, tol: 0.01)
                        try expectClose(abs((VecMath.dihedral(p["C"]!, a["N"]!, a["CA"]!, a["C"]!) - shape.phi).remainder(dividingBy: 360)), 0, tol: 0.01)
                        try expectClose(VecMath.distance(p["C"]!, a["N"]!), 1.33, tol: 0.01)
                    }
                    if i + 1 < r.count { try expectClose(abs((VecMath.dihedral(a["N"]!, a["CA"]!, a["C"]!, r[i + 1].atoms["N"]!) - shape.psi).remainder(dividingBy: 360)), 0, tol: 0.01) }
                }
            }
        },
        Check("build.peptide.helixParameters") {
            // Residues per turn (negative: left-handed) and rise.
            for (shape, perTurn, rise) in [(PeptideShape.alpha, 3.6, 1.50), (.threeTen, 3.0, 2.0), (.ppii, -3.0, 3.12), (.beta, -2.0, 3.4)] {
                let r = residues(try peptide(String(repeating: "A", count: 12), shape))
                func unit(_ i: Int) -> [Vec3] { ["N", "CA", "C"].map { r[i].atoms[$0]! } }
                let s = screw(unit(4), unit(5)), n = 360 / s.twist
                try expect(abs(abs(n) - abs(perTurn)) < 0.15 && (abs(perTurn) < 2.5 || n * perTurn > 0) && abs(s.rise - rise) < 0.12, "\(shape): \(n) per turn, \(s.rise) Å")
            }
            // i → i+4 hydrogen bonds of the α-helix: O···N 2.9 Å.
            let r = residues(try peptide(String(repeating: "A", count: 12)))
            try expectClose(VecMath.distance(r[3].atoms["O"]!, r[7].atoms["N"]!), 2.9, tol: 0.25)
        },
        Check("build.peptide.aminoAcids") {
            // The free amino acids, uncharged, against their SMILES (PubChem; charged side chains as built): composition, bonds and handedness.
            let known: [(String, String)] = [
                ("A", "C[C@H](N)C(=O)O"), ("C", "N[C@@H](CS)C(=O)O"), ("D", "N[C@@H](CC(=O)[O-])C(=O)O"), ("E", "N[C@@H](CCC(=O)[O-])C(=O)O"), ("F", "N[C@@H](Cc1ccccc1)C(=O)O"),
                ("G", "NCC(=O)O"), ("H", "N[C@@H](Cc1c[nH]cn1)C(=O)O"), ("I", "CC[C@H](C)[C@H](N)C(=O)O"), ("K", "[NH3+]CCCC[C@H](N)C(=O)O"), ("L", "CC(C)C[C@H](N)C(=O)O"),
                ("M", "CSCC[C@H](N)C(=O)O"), ("N", "N[C@@H](CC(N)=O)C(=O)O"), ("P", "O=C(O)[C@@H]1CCCN1"), ("Q", "N[C@@H](CCC(N)=O)C(=O)O"), ("R", "NC(=[NH2+])NCCC[C@H](N)C(=O)O"),
                ("S", "N[C@@H](CO)C(=O)O"), ("T", "C[C@@H](O)[C@H](N)C(=O)O"), ("V", "CC(C)[C@H](N)C(=O)O"), ("W", "N[C@@H](Cc1c[nH]c2ccccc12)C(=O)O"), ("Y", "N[C@@H](Cc1ccc(O)cc1)C(=O)O"),
            ]
            for (letter, smiles) in known {
                let l = try peptide(letter) { $0.start = .neutral; $0.end = .neutral }
                let d = try peptide(letter) { $0.start = .neutral; $0.end = .neutral; $0.mirrored = true }
                let mirror = String(smiles.replacingOccurrences(of: "@@", with: "%").replacingOccurrences(of: "@", with: "@@").replacingOccurrences(of: "%", with: "@"))
                for (m, s) in [(l, smiles), (d, mirror)] {
                    let want = SMILES.canonical(try SMILES3D.build(s)), got = SMILES.canonical(m)
                    try expect(got == want, "\(letter): \(got), not \(want)")
                    try expect(m.charge == ["D": -1, "E": -1, "K": 1, "R": 1][letter] ?? 0 && m.formula == (try SMILES.parse(s, addHydrogens: true).molecule.formula), "\(letter) \(m.formula)")
                }
            }
        },
        Check("build.peptide.geometry") {
            let m = try peptide(all20, .beta) { $0.start = .acetyl; $0.end = .methylamide }
            // Bonds read back from the distances are the ones made; names are unique in a residue and the hydrogens are all there.
            try expect(Set(m.perceivedBonds(tolerance: 0.3).map { [$0.a, $0.b] }) == Set(m.bonds.map { [$0.a, $0.b] }), "bonds differ")
            let r = residues(m)
            try expect(r.count == 22 && r.first!.tag.name == "ACE" && r.last!.tag.name == "NME" && r[1].tag.seq == 1, "\(r.map(\.tag.name))")
            try expect(r.reduce(0) { $0 + $1.atoms.count } == m.atoms.count, "an atom name twice in a residue")
            try expect(m.charge == 0, "D, E, K and R cancel: \(m.charge)")
            // Ring closure where the chain of internal coordinates doesn't set it.
            let ring = [("HIS", "CE1", "NE2", 1.34), ("PHE", "CE2", "CZ", 1.38), ("TYR", "CE2", "CZ", 1.38), ("TRP", "NE1", "CE2", 1.37), ("TRP", "CZ3", "CH2", 1.40), ("PRO", "CG", "CD", 1.50)]
            for (name, a, b, d) in ring { let q = r.first { $0.tag.name == name }!.atoms; try expect(abs(VecMath.distance(q[a]!, q[b]!) - d) < 0.03, "\(name) \(a)–\(b): \(VecMath.distance(q[a]!, q[b]!))") }
            // Glycine's HA2 is pro-R; in valine CG2 follows CG1 clockwise seen from CA.
            let g = r.first { $0.tag.name == "GLY" }!.atoms, v = r.first { $0.tag.name == "VAL" }!.atoms
            let turn = simd_dot(simd_cross(g["N"]! - g["CA"]!, g["C"]! - g["CA"]!), g["HA2"]! - g["CA"]!)
            try expect(turn < 0, "HA2 should be pro-R")
            try expectClose((VecMath.dihedral(v["N"]!, v["CA"]!, v["CB"]!, v["CG2"]!) - VecMath.dihedral(v["N"]!, v["CA"]!, v["CB"]!, v["CG1"]!)).remainder(dividingBy: 360), 122, tol: 5)
        },
        Check("build.peptide.noClash") {
            for shape in PeptideShape.allCases { for s in [all20, "WWWWWWWW", "PPPPPP", "KRKRKRKRFYFYFY", "VIVIVITT"] { for mirrored in [false, true] {
                let m = try peptide(s, shape) { $0.mirrored = mirrored }
                let adj = m.adjacency()
                for (i, j) in NeighborGrid(positions: m.positions, cellSize: 2.4).pairs(within: 2.4) where m.atoms[i].atomicNumber > 1 && m.atoms[j].atomicNumber > 1 {
                    if adj[i].contains(j) || adj[i].contains(where: { adj[j].contains($0) }) { continue }
                    // In a helix the ring of proline meets the O of the turn before: real helices bend there, and the note says so (below).
                    if [.alpha, .threeTen].contains(shape), m.atoms[i].residue!.name.hasSuffix("PRO") || m.atoms[j].residue!.name.hasSuffix("PRO") || mirrored && s.contains("P") { continue }
                    try expect(false, "\(shape) \(s): \(m.atoms[i].residue!.name)\(m.atoms[i].residue!.seq) \(m.atoms[i].label!) and \(m.atoms[j].residue!.name)\(m.atoms[j].residue!.seq) \(m.atoms[j].label!) \(m.distance(i, j)) Å")
                }
            } } }
        },
        Check("build.peptide.ends") {
            let zwitterion = try peptide("KE"), neutral = try peptide("KE") { $0.start = .neutral; $0.end = .neutral }
            try expect(zwitterion.charge == 0 && neutral.charge == 0 && zwitterion.formula == neutral.formula, "\(zwitterion.formula) \(neutral.formula)")
            try expect(try peptide("GG").formula == "C4H8N2O3" && peptide("KK").charge == 2 && peptide("DD").charge == -2)
            try expect(try peptide("A") { $0.start = .acetyl; $0.end = .methylamide }.formula == "C6H12N2O2")   // Ac-Ala-NHMe
            let names = Set(residues(try peptide("PA"))[0].atoms.keys)
            try expect(names.isSuperset(of: ["H2", "H3"]) && !names.contains("H1") && !names.contains("H"), "\(names)")
            // D-amino acids: their names, and proline's note.
            try expect(residues(try peptide("AF") { $0.mirrored = true }).map(\.tag.name) == ["DAL", "DPN"])
            var s = PeptideBuilder.Spec(sequence: "APA", shape: .beta)
            try expect(try PeptideBuilder.build(s).notes.contains { $0.contains("Proline") })
            try expect(try PeptideBuilder.build(.init(sequence: "AAAAAPAA", shape: .alpha)).notes.contains { $0.contains("proline inside a helix") })
            try expect(try PeptideBuilder.build(.init(sequence: "AAAAAAAA", shape: .alpha)).notes.isEmpty)
            func message() -> String { do { _ = try PeptideBuilder.build(s); return "" } catch { return error.localizedDescription } }
            s.sequence = "AXA"; try expect(message().contains("“X”"), message())
            s.sequence = " \n"; try expect(message().contains("sequence"), message())
            s.sequence = String(repeating: "A", count: 501); try expect(message().contains("500"), message())
            s = .init(sequence: ">sp|P1 test\nac de\n10 fg", shape: .alpha); try expect(residues(try PeptideBuilder.build(s).molecule).count == 6)
        },
        Check("build.peptide.pdb") {
            let m = try peptide("MKTAYIAKQR") { $0.start = .acetyl }
            let f = try PDBFormat.parse(PDBFormat.write(m)), back = f.models[0], rec = f.atomRecords[0]
            try expect(back.atoms.count == m.atoms.count && back.bonds.count == m.bonds.count && back.charge == m.charge)
            for (a, r) in zip(m.atoms, rec) { try expect(a.label == r.name && a.residue!.name == r.resName && a.residue!.seq == r.resSeq && r.chainID == "A", "\(a.label!) \(r.name) \(r.resName)") }
            try expect(rec.first!.isHetero && !rec[10].isHetero, "the acetyl is a HETATM, the amino acids are not")
            // Two chains, each closed by TER.
            let d = PDBFormat.write(try NucleicAcidBuilder.build("ACG"))
            try expect(d.components(separatedBy: "\nTER").count == 3, "TER records")
            try expect(d.contains(" DA A   1 ") && d.contains(" DT B   3 "))
        },
        Check("build.nucleic.helix") {
            do {
                let m = try NucleicAcidBuilder.build("GATCGCATCG")
                let r = residues(m), a = r.filter { $0.tag.chain == "A" }, b = r.filter { $0.tag.chain == "B" }
                try expect(a.count == 10 && b.count == 10 && m.charge == -18)
                func sugar(_ q: Atoms) -> [Vec3] { ["C1'", "C2'", "C3'", "C4'", "O4'"].map { q[$0]! } }
                for i in 0..<9 {
                    let s = screw(sugar(a[i].atoms), sugar(a[i + 1].atoms))
                    try expect(abs(s.twist - 36) < 0.1 && abs(s.rise - 3.38) < 0.01, "\(s)")
                    try expectClose(VecMath.distance(a[i].atoms["O3'"]!, a[i + 1].atoms["P"]!), 1.607, tol: 0.01)
                    try expectClose(VecMath.distance(b[i].atoms["O3'"]!, b[i + 1].atoms["P"]!), 1.607, tol: 0.01)
                    if i > 0 { try expectClose(VecMath.distance(a[i].atoms["P"]!, a[i + 1].atoms["P"]!), 6.7, tol: 0.4) }
                }
                // Watson–Crick pairs: C1'···C1' 10.4–10.9 Å, hydrogen bonds 2.8–3.05 Å.
                for i in 0..<10 {
                    var x = a[i], y = b[9 - i]
                    if ["C", "T"].contains(x.tag.name.suffix(1)) { swap(&x, &y) }
                    let gc = x.tag.name.hasSuffix("G")
                    try expect(["A": "T", "G": "C"][String(x.tag.name.suffix(1))]! == String(y.tag.name.suffix(1)))
                    try expectClose(VecMath.distance(x.atoms["C1'"]!, y.atoms["C1'"]!), 10.65, tol: 0.25)
                    for (p, q) in gc ? [("O6", "N4"), ("N1", "N3"), ("N2", "O2")] : [("N6", "O4"), ("N1", "N3")] {
                        try expectClose(VecMath.distance(x.atoms[p]!, y.atoms[q]!), 2.92, tol: 0.13)
                    }
                }
                // Sugar pucker by δ: C2'-endo is about 140°.
                for q in r { try expectClose(VecMath.dihedral(q.atoms["C5'"]!, q.atoms["C4'"]!, q.atoms["C3'"]!, q.atoms["O3'"]!), 140, tol: 8) }
                try expect(Set(m.perceivedBonds(tolerance: 0.3).map { [$0.a, $0.b] }) == Set(m.bonds.map { [$0.a, $0.b] }), "bonds")
            }
        },
        Check("build.nucleic.stereo") {
            // The nucleosides themselves (PubChem SMILES).
            for (letter, smiles) in [("A", "Nc1ncnc2c1ncn2[C@H]1C[C@H](O)[C@@H](CO)O1"), ("T", "Cc1cn([C@H]2C[C@H](O)[C@@H](CO)O2)c(=O)[nH]c1=O"),
                                     ("C", "Nc1ccn([C@H]2C[C@H](O)[C@@H](CO)O2)c(=O)n1"), ("G", "Nc1nc2c(ncn2[C@H]2C[C@H](O)[C@@H](CO)O2)c(=O)[nH]1")] {
                let m = try NucleicAcidBuilder.build(letter, double: false)
                try expect(m.charge == 0 && m.formula == (try SMILES.parse(smiles, addHydrogens: true).molecule.formula), "\(letter) \(m.formula)")
                let want = SMILES.canonical(try SMILES3D.build(smiles)), got = SMILES.canonical(m)
                try expect(got == want, "\(letter): \(got), not \(want)")
            }
            // H2'' is on the side of O3', OP2 (pro-R) turned to the major groove, where C5-methyl of T is.
            let r = residues(try NucleicAcidBuilder.build("TTT"))
            let q = r[1].atoms, up = simd_cross(q["C1'"]! - q["C2'"]!, q["C3'"]! - q["C2'"]!)
            try expect(simd_dot(up, q["H2''"]! - q["C2'"]!) * simd_dot(simd_cross(q["C2'"]! - q["C3'"]!, q["C4'"]! - q["C3'"]!), q["O3'"]! - q["C3'"]!) > 0, "H2''")
            try expect(VecMath.distance(q["OP2"]!, q["C7"]!) < VecMath.distance(q["OP1"]!, q["C7"]!), "OP2")
            func message(_ s: String) -> String { do { _ = try NucleicAcidBuilder.build(s); return "" } catch { return error.localizedDescription } }
            try expect(message("ACU").contains("RNA") && message("ACX").contains("“X”") && message("").contains("sequence") && message(String(repeating: "A", count: 201)).contains("200"))
        },
    ]
}
