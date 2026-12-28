import Foundation
import simd
@testable import MolCore

// 2D depiction, structure drawing (SVG) and layer alignment.
// DEPICT_OUT=/some/dir swift run vibeview-check depict  writes an SVG per test SMILES for a visual check.

extension Checks {
    static let depictionSamples: [(String, String)] = [
        ("ethanol", "CCO"), ("benzene", "c1ccccc1"), ("naphthalene", "c1ccc2ccccc2c1"),
        ("ibuprofen", "CC(C)Cc1ccc(cc1)C(C)C(=O)O"), ("caffeine", "Cn1cnc2c1c(=O)n(C)c(=O)n2C"),
        ("aspirin", "CC(=O)Oc1ccccc1C(=O)O"), ("cyclohexane", "C1CCCCC1"), ("spiro", "C1CCC2(CC1)CCCC2"),
        ("norbornane", "C1CC2CCC1C2"), ("acetylene", "CC#CC"), ("glycine-zwitterion", "[NH3+]CC(=O)[O-]"),
        ("pyrene", "c1cc2ccc3cccc4ccc(c1)c2c34"), ("steroid", "CC12CCC3C(C1CCC2O)CCC4=CC(=O)CCC34C"),
        ("salt", "[Na+].[Cl-]"), ("decane", "CCCCCCCCCC"), ("tBu-benzene", "CC(C)(C)c1ccccc1"),
        ("adamantane", "C1C2CC3CC1CC(C2)C3"), ("paracetamol", "CC(=O)Nc1ccc(O)cc1"),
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
            let doc = try XMLDocument(xmlString: x, options: [])
            let nodes = try doc.nodes(forXPath: "//fragment/n"), bonds = try doc.nodes(forXPath: "//fragment/b")
            try expect(nodes.count == d.molecule.atoms.count && bonds.count == d.molecule.bonds.count, "\(nodes.count) nodes, \(bonds.count) bonds")
            try expect(x.contains("Charge=\"1\"") && x.contains("Charge=\"-1\"") && x.contains(">H3N<") || x.contains(">NH3<"))
            let mol = d.molfile2D()
            let lines = mol.split(separator: "\n", omittingEmptySubsequences: false)
            try expect(lines[3].hasPrefix("  5  4"), "counts line: \(lines[3])")
            try expect(mol.contains("M  CHG  2") && mol.hasSuffix("M  END\n"))
        },
        Check("align.order mapping recovers a rigid motion") {
            let m = try Molecule(smiles: "CC(=O)Nc1ccc(O)cc1")
            var moved = m
            let R = simd_double3x3(simd_quatd(angle: 0.9, axis: simd_normalize(Vec3(1, 2, 3))))
            for i in moved.atoms.indices { moved.atoms[i].position = R * moved.atoms[i].position + Vec3(4, -2, 7) }
            let r = try MoleculeAlignment.align(moved, onto: m, atoms: .heavy)
            try expect(r.rmsd < 1e-6, "rmsd \(r.rmsd)")
            let all = try MoleculeAlignment.align(moved, onto: m, atoms: .all)
            try expect(all.rmsd < 1e-6 && all.mapping.count == m.atoms.count)
        },
        Check("align.connectivity mapping handles reordered atoms") {
            let m = try Molecule(smiles: "OCC(C)N")
            // Same molecule, atoms listed in reverse order and shifted.
            var rev = Molecule()
            let n = m.atoms.count
            for (k, a) in m.atoms.reversed().enumerated() { var b = a; b.id = k; b.position += Vec3(1, 1, 1); rev.atoms.append(b) }
            rev.bonds = m.bonds.map { Bond(n - 1 - $0.a, n - 1 - $0.b, order: $0.order) }
            let r = try MoleculeAlignment.align(rev, onto: m, atoms: .heavy)
            try expect(r.method == .connectivity && r.rmsd < 1e-6, "\(r.method) \(r.rmsd)")
            let all = try MoleculeAlignment.align(rev, onto: m, atoms: .all)
            try expect(all.rmsd < 1e-6 && all.mapping.count == n, "\(all.rmsd) \(all.mapping.count)")
        },
        Check("align.different molecules are refused") {
            let a = try Molecule(smiles: "CCO"), b = try Molecule(smiles: "CCN")
            do { _ = try MoleculeAlignment.align(a, onto: b); try expect(false, "should throw") }
            catch let e as AlignmentError { try expect(e.description.contains("correspond")) }
        },
    ]
}

import MolBuild

extension Checks {
    static let smiles3D: [Check] = [
        Check("smiles3d.builds sensible geometry") {
            for smi in ["CCO", "C1CCCCC1", "c1ccccc1", "CC(=O)Oc1ccccc1C(=O)O", "C#N", "O"] {
                let m = try SMILES3D.build(smi)
                for b in m.bonds {
                    let l = m.distance(b.a, b.b)
                    try expect(l > 0.85 && l < 1.75, "\(smi): bond \(b.a)-\(b.b) = \(l)")
                }
                for i in m.atoms.indices { for j in (i + 1)..<m.atoms.count where !m.areBonded(i, j) {
                    try expect(m.distance(i, j) > 0.9, "\(smi): atoms \(i),\(j) at \(m.distance(i, j))")
                } }
            }
            // cyclohexane should pucker (not stay flat)
            let c6 = try SMILES3D.build("C1CCCCC1")
            let zs = c6.atoms.filter { $0.atomicNumber == 6 }.map(\.position)
            let c = Geometry.centroid(zs)
            let (_, axes) = Geometry.principalAxes(zs, masses: [Double](repeating: 1, count: zs.count))
            let normal = axes.columns.2
            let dev = zs.map { abs(simd_dot($0 - c, normal)) }.max()!
            try expect(dev > 0.15, "cyclohexane flat (max out-of-plane \(dev))")
        },
    ]
}

extension Checks {
    static let symmetryDisplay: [Check] = [
        Check("symmetry.refined elements fit the atoms") {
            // Exact benzene: refinement keeps every element (to 0.01°).
            let exact = try SMILES3D.build("c1ccccc1")
            let c0 = Geometry.centerOfMass(exact.atoms.map(\.position), masses: exact.atoms.map { Elements.element($0.atomicNumber).mass })
            func dir(_ e: SymmetryElement) -> Vec3? {
                switch e { case .rotation(let a, _), .improperRotation(let a, _): return a; case .reflection(let n): return n; default: return nil }
            }
            for e in Symmetry.detect(exact, tolerance: 0.1).elements {
                guard let a = dir(e), let b = dir(Symmetry.refined(e, molecule: exact, center: c0)) else { continue }
                let ang = acos(min(1, abs(simd_dot(simd_normalize(a), simd_normalize(b))))) * 180 / .pi
                try expect(ang < 0.01, "\(e) moved by \(ang)°")
            }
            // Distorted benzene: each refined element maps the real atoms at least as well as the raw one.
            var m = exact
            for i in m.atoms.indices { m.atoms[i].position += Vec3(sin(Double(i) * 1.7), cos(Double(i) * 2.3), sin(Double(i) * 0.9)) * 0.08 }
            let c = Geometry.centerOfMass(m.atoms.map(\.position), masses: m.atoms.map { Elements.element($0.atomicNumber).mass })
            func misfit(_ e: SymmetryElement) -> Double {
                m.atoms.map { a in
                    let q = Symmetry.apply(e, to: a.position - c) + c
                    return m.atoms.filter { $0.atomicNumber == a.atomicNumber }.map { simd_distance_squared($0.position, q) }.min()!
                }.reduce(0, +)
            }
            for e in Symmetry.detect(m, tolerance: 0.3).elements where dir(e) != nil {
                let raw = misfit(e), fit = misfit(Symmetry.refined(e, molecule: m, center: c))
                try expect(fit <= raw + 1e-6, "\(e): refined misfit \(fit) > raw \(raw)")
            }
        },
    ]
}
