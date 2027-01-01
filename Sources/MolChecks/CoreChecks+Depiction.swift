import Foundation
import MolSIMD
import MolCore

// 2D depiction and structure drawing (SVG, CDXML, 2D molfile), ported from the macOS checks
// (origin/main Sources/MolChecks/CoreChecks+Depiction.swift; the alignment checks there belong to the layers port).
// DEPICT_OUT=C:\some\dir molscope-check depict  writes an SVG per test SMILES for a visual check.

extension Checks {
    static let depictionSamples: [(String, String)] = [
        ("ethanol", "CCO"), ("benzene", "c1ccccc1"), ("naphthalene", "c1ccc2ccccc2c1"),
        ("ibuprofen", "CC(C)Cc1ccc(cc1)C(C)C(=O)O"), ("caffeine", "Cn1cnc2c1c(=O)n(C)c(=O)n2C"),
        ("aspirin", "CC(=O)Oc1ccccc1C(=O)O"), ("cyclohexane", "C1CCCCC1"), ("spiro", "C1CCC2(CC1)CCCC2"),
        ("norbornane", "C1CC2CCC1C2"), ("acetylene", "CC#CC"), ("glycine-zwitterion", "[NH3+]CC(=O)[O-]"),
        ("pyrene", "c1cc2ccc3cccc4ccc(c1)c2c34"), ("steroid", "CC12CCC3C(C1CCC2O)CCC4=CC(=O)CCC34C"),
        ("salt", "[Na+].[Cl-]"), ("decane", "CCCCCCCCCC"), ("tBu-benzene", "CC(C)(C)c1ccccc1"),
        ("adamantane", "C1C2CC3CC1CC(C2)C3"), ("paracetamol", "CC(=O)Nc1ccc(O)cc1"),
        ("anthracene", "c1ccc2cc3ccccc3cc2c1"), ("phenanthrene", "c1ccc2c(c1)ccc1ccccc12"),
    ]

    static let depiction: [Check] = [
        Check("depict.bond lengths and no overlaps") {
            for (name, smi) in depictionSamples {
                let d = try Depictor.depict(smiles: smi)
                try expect(d.points.count == d.molecule.atoms.count, name)
                for b in d.molecule.bonds {
                    let l = simd_distance(d.points[b.a], d.points[b.b])
                    try expect(l > 0.55 && l < 1.6, "\(name): bond \(b.a)-\(b.b) length \(l)")
                }
                let n = d.points.count
                let bridged = ["norbornane", "adamantane"].contains(name)
                for i in 0..<n { for j in (i + 1)..<n where !d.molecule.areBonded(i, j) {
                    try expect(simd_distance(d.points[i], d.points[j]) > (bridged ? 0.3 : 0.5), "\(name): atoms \(i) and \(j) overlap")
                } }
                if let dir = ProcessInfo.processInfo.environment["DEPICT_OUT"] {
                    let svg = StructureDrawing(d, options: .init(atomNumbers: false)).svg()
                    try svg.write(toFile: dir + "/\(name).svg", atomically: true, encoding: .utf8)
                }
            }
        },
        Check("depict.benzene is a regular hexagon with three inner double bonds") {
            let d = try Depictor.depict(smiles: "c1ccccc1")
            try expect(d.molecule.atoms.count == 6)
            try expect(d.hydrogenCount == [1, 1, 1, 1, 1, 1])
            try expect(d.displayOrders.filter { $0 == .double }.count == 3)
            let c = d.points.reduce(Vec2.zero, +) / 6
            for p in d.points { try expectClose(simd_distance(p, c), 1.0, tol: 1e-6) }
            let drawing = StructureDrawing(d)
            try expect(drawing.lines.count == 9, "6 ring lines + 3 inner lines, got \(drawing.lines.count)")
            try expect(drawing.labels.isEmpty)
        },
        Check("depict.fused rings are regular (naphthalene, anthracene, pyrene)") {
            for smi in ["c1ccc2ccccc2c1", "c1ccc2cc3ccccc3cc2c1", "c1cc2ccc3cccc4ccc(c1)c2c34"] {
                let d = try Depictor.depict(smiles: smi)
                for b in d.molecule.bonds { try expectClose(simd_distance(d.points[b.a], d.points[b.b]), 1.0, tol: 0.02) }
            }
        },
        Check("depict.labels fold hydrogens and charges") {
            let d = try Depictor.depict(smiles: "[NH3+]CC(=O)[O-]")
            let drawing = StructureDrawing(d)
            let n = drawing.labels.first { $0.symbol == "N" }
            try expect(n?.hydrogens == 3 && n?.charge == 1 && n?.chargeText == "+")
            let oMinus = drawing.labels.first { $0.symbol == "O" && $0.charge == -1 }
            try expect(oMinus != nil && oMinus!.hydrogens == 0)
            let svg = drawing.svg()
            try expect(svg.hasPrefix("<svg") && svg.contains(">N<") && svg.contains("\u{2212}"))
        },
        Check("depict.two bonds out of a ring atom share the free angle") {
            // The ring of atom `c` is the biggest one, hangs from a bigger one, or hangs from a chain.
            for (smi, c, want) in [("CC1(O)CCCCC1", 1, 80.0), ("c1ccc2ccccc2c1C3(C)CCCCC3", 10, 80.0), ("c1ccc2ccccc2c1COC3(C)CCCC3", 12, 84.0)] {
                let d = try Depictor.depict(smiles: smi)
                let out = d.molecule.adjacency()[c].filter { !d.molecule.isRingBond(c, $0) }, ring = d.molecule.adjacency()[c].filter { d.molecule.isRingBond(c, $0) }
                func angle(_ i: Int, _ j: Int) -> Double {
                    let u = simd_normalize(d.points[i] - d.points[c]), v = simd_normalize(d.points[j] - d.points[c])
                    return acos(max(-1, min(1, simd_dot(u, v)))) * 180 / .pi
                }
                try expect(out.count == 2 && ring.count == 2, smi)
                try expectClose(angle(out[0], out[1]), want, tol: 0.5)
                for o in out { try expectClose(ring.map { angle(o, $0) }.min()!, want, tol: 0.5) }
            }
        },
        Check("depict.chain zig-zags at 120°") {
            let d = try Depictor.depict(smiles: "CCCCCC")
            for i in 1..<5 {
                let a = d.points[i - 1] - d.points[i], b = d.points[i + 1] - d.points[i]
                let ang = acos(simd_dot(a, b) / (simd_length(a) * simd_length(b))) * 180 / .pi
                try expectClose(ang, 120, tol: 1)
            }
        },
        Check("depict.from a 3D molecule (explicit H)") {
            var m = try Molecule(smiles: "CC(=O)O")
            m.title = "acetic acid"
            let d = Depictor.depict(m)
            try expect(d.molecule.atoms.count == 4)
            try expect(d.hydrogenCount.reduce(0, +) == 4)
            let flat = d.flatMolecule(hydrogens: true)
            try expect(flat.atoms.count == 8 && flat.atoms.allSatisfy { $0.position.z == 0 })
        },
        Check("depict.free-text labels") {
            var m = try Molecule(smiles: "*c1ccc(*)cc1*")
            let dummies = m.atoms.indices.filter { m.atoms[$0].atomicNumber == 0 }
            m.atoms[dummies[0]].pseudoLabel = "R1"; m.atoms[dummies[1]].pseudoLabel = "CO2Et"
            let d = Depictor.depict(m), g = StructureDrawing(d), svg = g.svg()
            try expect(svg.contains(">R1</text>") && svg.contains(">CO2Et</text>") && svg.contains(">X</text>"), "labels in the SVG")
            // No bond line starts or ends inside a label's text box.
            let f = g.options.fontScale
            for l in g.labels where l.pseudo {
                for s in g.lines { for q in [s.a, s.b] {
                    let v = q - l.at
                    try expect(!(v.x > l.x0 * f && v.x < l.x1 * f && abs(v.y) < 0.36 * f), "bond under \(l.symbol)")
                } }
            }
            try expect(StructureDrawing(d, options: .init(subscriptDigits: true)).svg().contains(">R<tspan"), "subscript option")
            let x = d.cdxml(), mol = d.molfile2D()
            try expect(x.contains("GenericNickname=\"R1\"") && x.contains(">CO2Et</s>") && x.contains(">X</s>"), "CDXML")
            try expect(mol.contains(" R# ") && mol.contains("M  RGP  1   1   1\n") && mol.contains("\nCO2Et\n"), "2D molfile")
            // Escaped in XML; dropped when the atom becomes an element.
            m.atoms[dummies[2]].pseudoLabel = "<R'&>"
            try expect(StructureDrawing(Depictor.depict(m)).svg().contains(">&lt;R'&amp;&gt;</text>"))
            m.atoms[dummies[2]].atomicNumber = 9
            try expect(m.atoms[dummies[2]].pseudoLabel == nil)
            try expect(PseudoLabel.clean(" \n ") == nil && PseudoLabel.rGroup("R12") == 12 && PseudoLabel.rGroup("R01") == nil && PseudoLabel.rGroup("R'") == nil)
        },
        Check("smiles.bracketed placeholder and written order") {
            let m = try Molecule(smiles: "[*]C([*+])O", addHydrogens: false)
            try expect(m.atoms.map(\.atomicNumber) == [0, 6, 0, 8] && m.charge == 1)
            let p = try Molecule(smiles: "OCC(*)c1ccccc1N")
            let (s, order) = SMILES.writeOrdered(p)
            let back = try SMILES.parse(s, addHydrogens: false).molecule
            try expect(s == SMILES.write(p) && back.atoms.map(\.atomicNumber) == order.map { p.atoms[$0].atomicNumber }, "\(s) \(order)")
        },
        Check("depict.cdxml and 2D molfile") {
            let d = try Depictor.depict(smiles: "[NH3+]CC(=O)[O-]")
            let x = d.cdxml()
            // Count <n …> nodes and <b …/> bonds without an XML parser (FoundationXML is optional on Windows).
            let nodes = x.components(separatedBy: "<n id=").count - 1, bonds = x.components(separatedBy: "<b id=").count - 1
            try expect(nodes == d.molecule.atoms.count && bonds == d.molecule.bonds.count, "\(nodes) nodes, \(bonds) bonds")
            try expect(x.hasPrefix("<?xml") && x.contains("</CDXML>"))
            try expect(x.contains("Charge=\"1\"") && x.contains("Charge=\"-1\"") && (x.contains(">H3N<") || x.contains(">NH3<")))
            let mol = d.molfile2D()
            let lines = mol.split(separator: "\n", omittingEmptySubsequences: false)
            try expect(lines[3].hasPrefix("  5  4"), "counts line: \(lines[3])")
            try expect(mol.contains("M  CHG  2") && mol.hasSuffix("M  END\n"))
            // A title of two lines would push the counts line out of place.
            var titled = d
            titled.molecule.title = "glycine\r\nzwitterion"
            try expect(titled.molfile2D().split(separator: "\n", omittingEmptySubsequences: false)[3].hasPrefix("  5  4"), "title on one line")
            // Charged silicon has three bonds, like carbon.
            try expect(Depiction.implicitHydrogens(z: 14, bondSum: 0, charge: 1) == 3 && Depiction.implicitHydrogens(z: 14, bondSum: 0, charge: -1) == 3
                       && Depiction.implicitHydrogens(z: 14, bondSum: 0, charge: 0) == 4, "SiH3+, SiH3-, SiH4")
        },
    ]
}
