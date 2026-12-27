import Foundation
import MolCore
@testable import MolIO
import MolSIMD

// MOL2, PDBQT (DockingFormats.swift) and the charge remark of written PDB files.

private let mol2Text = """
# two molecules
@<TRIPOS>MOLECULE
acetate
4 3 1
SMALL
GASTEIGER

@<TRIPOS>ATOM
1 C1 0.0000 0.0000 0.0000 C.3 1 ACE 0.1000
2 C2 1.5000 0.0000 0.0000 C.2 1 ACE 0.1000
3 O1 2.1000 1.0800 0.0000 O.co2 1 ACE -0.6000
4 O2 2.1000 -1.0800 0.0000 O.co2 1 ACE -0.6000
@<TRIPOS>BOND
1 1 2 1
2 2 3 ar
3 2 4 ar
4 4 2 ar
@<TRIPOS>MOLECULE
****
3 1 0 0 0
SMALL
NO_CHARGES
@<TRIPOS>ATOM
1 N1 0.0 0.0 0.0 N.4
2 CL1 3.0 0.0 0.0 Cl
3 X 5.0 0.0 0.0 Du
@<TRIPOS>BOND
1 1 2 nc
2 2 3 un
"""

private func qtLine(_ serial: Int, _ name: String, _ x: Double, _ q: Double, _ type: String) -> String {
    let head = "HETATM" + String(format: "%5d", serial) + "  " + name.padding(toLength: 3, withPad: " ", startingAt: 0) + " LIG A   1    "
    return head + String(format: "%8.3f%8.3f%8.3f  1.00  0.00    %6.3f ", x, 0.0, 0.0, q) + type
}

private func vinaPose(_ n: Int, energy: String, dx: Double) -> String {
    ["MODEL \(n)", "REMARK VINA RESULT:    \(energy)      0.000      0.000", "REMARK  Name = ligand", "ROOT",
     qtLine(1, "C1", dx, 0.2, "A"), qtLine(2, "N1", dx + 1.34, -0.3, "NA"), "ENDROOT", "BRANCH   1   3",
     qtLine(3, "O1", dx + 5, -0.4, "OA"), qtLine(4, "W", dx + 9, 0, "W"), qtLine(5, "CL1", dx + 12, -0.1, "Cl"),
     "ENDBRANCH   1   3", "TORSDOF 1", "ENDMDL"].joined(separator: "\n")
}

extension Checks {
    static let ioDocking: [Check] = [
        Check("io.mol2.parse") {
            let ms = try Mol2Format.parse(mol2Text)
            try expect(ms.count == 2, "\(ms.count) molecules")
            let a = ms[0], b = ms[1]
            try expect(a.title == "acetate" && a.charge == -1 && a.atoms.count == 4, "\(a.title) \(a.charge)")
            try expect(a.bonds.count == 3, "the repeated bond is skipped: \(a.bonds.count)")
            try expect(a.atoms[2].charge == -0.6 && a.atoms[2].label == "O1")
            try expect(b.title.isEmpty && b.charge == 1, "N.4 without charges: \(b.charge)")
            try expect(b.atoms.map(\.atomicNumber) == [7, 17, 0] && b.bonds.count == 1, "\(b.atoms.map(\.atomicNumber))")
        },
        Check("io.mol2.roundTrip") {
            var m = try unwrap(try MDLMolFormat.parse(String(contentsOf: testDataURL("io/mol_ethanol.mol"), encoding: .utf8)).first?.molecule, "ethanol")
            m.title = "@odd\ntitle"
            let text = Mol2Format.write(m)
            try expect(MoleculeFileFormat.detect(contents: text) == .mol2, "sniffed as MOL2")
            let r = try unwrap(try Mol2Format.parse(text).first, "read back")
            try expect(r.title == "molecule" && r.atoms.map(\.atomicNumber) == m.atoms.map(\.atomicNumber))
            try expect(r.bonds.map { [$0.a, $0.b] } == m.bonds.map { [$0.a, $0.b] } && r.bonds.map(\.order) == m.bonds.map(\.order))
            let d = zip(r.atoms, m.atoms).map { simd_distance($0.position, $1.position) }.max() ?? 1
            try expect(d < 1e-3, "moved by \(d)")
        },
        Check("io.mol2.types") {
            // N-methylacetamide without hydrogens: C–C(=O)–N–C.
            var m = Molecule()
            for (i, z) in [6, 6, 8, 7, 6].enumerated() { m.atoms.append(Atom(id: i, atomicNumber: z, position: Vec3(Double(i), 0, 0))) }
            m.bonds = [Bond(0, 1, order: .single), Bond(1, 2, order: .double), Bond(1, 3, order: .single), Bond(3, 4, order: .single)]
            let t = Mol2Format.write(m)
            for s in [" C.3 ", " C.2 ", " O.2 ", " N.am ", "3 2 4 am"] { try expect(t.contains(s), "\(s) missing:\n\(t)") }
        },
        Check("io.mol2.errors") {
            for bad in ["", "@<TRIPOS>MOLECULE\nx\n", "@<TRIPOS>ATOM\n1 C1 nan 0 0 C.3", "@<TRIPOS>ATOM\n1 C 0 0 0 C.3\n@<TRIPOS>BOND\n1 1 7 1"] {
                do { _ = try Mol2Format.parse(bad) } catch { continue }
                throw CheckFailure(description: "no error for \(bad.debugDescription)")
            }
        },
        Check("io.pdbqt.vinaPoses") {
            let text = vinaPose(1, energy: "-8.1", dx: 0) + "\n" + vinaPose(2, energy: "-7.4", dx: 20) + "\n"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("vv-dock-\(UUID().uuidString.prefix(8)).pdbqt")
            defer { try? FileManager.default.removeItem(at: url) }
            try text.write(to: url, atomically: true, encoding: .utf8)
            let f = try MolecularFileLoader.load(url: url)
            try expect(f.format == .pdbqt && f.molecules.count == 2, "\(f.format) \(f.molecules.count) poses")
            for (k, e) in ["-8.1", "-7.4"].enumerated() {
                let m = f.molecules[k]
                try expect(m.atoms.map(\.atomicNumber) == [6, 7, 8, 17], "NA is nitrogen, W is left out: \(m.atoms.map(\.atomicNumber))")
                try expect(m.atoms.map(\.charge) == [0.2, -0.3, -0.4, -0.1], "\(m.atoms.map(\.charge))")
                try expect(m.title == "ligand · \(e) kcal/mol", m.title)
            }
            try expect(abs(f.molecules[1].atoms[0].position.x - 20) < 1e-9)
            try expect(MoleculeFileFormat.detect(contents: text) == .pdbqt, "poses without a file name")
            let receptor = qtLine(1, "N1", 0, -0.3, "NA")
            try expect(MoleculeFileFormat.detect(contents: receptor, fileName: "r.pdbqt") == .pdbqt, "receptor by its name")
            try expect(MoleculeFileFormat.detect(contents: receptor, fileName: "r.pdb") == .pdb)
            try expect(!MoleculeFileFormat.pdbqt.canWrite && MoleculeFileFormat.mol2.canWrite)
        },
        Check("io.pdb.chargeAndMultiplicity") {
            var m = try unwrap(try MDLMolFormat.parse(String(contentsOf: testDataURL("io/mol_ethanol.mol"), encoding: .utf8)).first?.molecule, "ethanol")
            try expect(!PDBFormat.write(m).contains("REMARK 999"), "neutral singlets need no remark")
            m.charge = -2; m.multiplicity = 3
            let one = try PDBFormat.parse(PDBFormat.write(m)).models
            try expect(one.count == 1 && one[0].charge == -2 && one[0].multiplicity == 3, "\(one.map(\.charge))")
            let two = try PDBFormat.parse(PDBFormat.write(models: [m, m])).models
            try expect(two.count == 2 && two.allSatisfy { $0.charge == -2 && $0.multiplicity == 3 }, "models \(two.map(\.charge))")
        },
    ]
}

fileprivate func unwrap<T>(_ v: T?, _ what: String) throws -> T {
    guard let v else { throw CheckFailure(description: "no \(what)") }
    return v
}
