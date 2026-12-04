import Foundation
import simd
import MolCore
@testable import MolIO

// Periodic structures (POSCAR, crystal CIF, extended XYZ), pasted text and dropped files.

fileprivate func crystalText(_ name: String) throws -> String { try String(contentsOf: testDataURL("io/crystal/" + name), encoding: .utf8) }

extension Checks {
    static let ioCrystal: [Check] = [
        Check("io.crystal.poscar.vasp5Direct") {
            let m = try POSCARFormat.parse(try crystalText("POSCAR"))
            try expect(m.atoms.count == 8 && m.atoms.allSatisfy { $0.atomicNumber == 14 }, "\(m.atoms.count) atoms")
            let c = try unwrap(m.cell)
            try expectClose(c.lengths.x, 5.43, tol: 1e-9)
            try expectClose(c.volume, 5.43 * 5.43 * 5.43, tol: 1e-6)
            try expectClose(simd_distance(m.atoms[4].position, Vec3(repeating: 5.43 / 4)), 0, tol: 1e-9)
            try expectClose(try unwrap(m.cellDensity), 2.329, tol: 0.005)
            try expect(m.title == "Si8 diamond")
        },
        Check("io.crystal.poscar.vasp4VolumeScaleCartesianSelective") {
            let m = try POSCARFormat.parse(try crystalText("nacl_vasp4.vasp"))
            try expect(m.atoms.map(\.atomicNumber) == [11, 17], "\(m.atoms.map(\.atomicNumber))")
            let c = try unwrap(m.cell)
            try expectClose(c.lengths.x, 5.64, tol: 1e-5)   // negative scale = target volume
            try expectClose(m.atoms[1].position.x, 2.82, tol: 1e-5)   // Cartesian positions are scaled too
        },
        Check("io.crystal.poscar.roundTripAndBoxedMolecule") {
            let m = try POSCARFormat.parse(try crystalText("POSCAR"))
            let back = try POSCARFormat.parse(POSCARFormat.write(m))
            try expect(back.atoms.count == 8 && back.cell == m.cell, "cell \(String(describing: back.cell))")
            for (p, q) in zip(m.atoms, back.atoms) { try expectClose(simd_distance(p.position, q.position), 0, tol: 1e-7) }
            // A molecule without a cell is written in a box 10 Å larger than it, centred.
            let water = Molecule(atoms: [Atom(id: 0, atomicNumber: 8, position: .zero), Atom(id: 1, atomicNumber: 1, position: Vec3(0.96, 0, 0))])
            let boxed = try POSCARFormat.parse(POSCARFormat.write(water))
            try expectClose(try unwrap(boxed.cell).lengths.x, 10.96, tol: 1e-6)
            try expectClose(simd_distance(boxed.atoms[0].position, boxed.atoms[1].position), 0.96, tol: 1e-6)
        },
        Check("io.crystal.detect") {
            let pos = try crystalText("POSCAR")
            try expect(MoleculeFileFormat.detect(contents: pos, fileName: "POSCAR") == .poscar)
            try expect(MoleculeFileFormat.detect(contents: pos, fileName: "CONTCAR_relaxed") == .poscar)
            try expect(MoleculeFileFormat.detect(contents: pos) == .poscar, "content alone")
            try expect(MoleculeFileFormat.detect(url: testDataURL("io/crystal/POSCAR")) == .poscar)
            try expect(MoleculeFileFormat.detect(url: testDataURL("io/crystal/p21c_test.cif")) == .crystalCIF)
            try expect(MoleculeFileFormat.detect(url: testDataURL("io/mmcif_1crn.cif")) == .pdb, "mmCIF stays PDBx")
            try expect(MoleculeFileFormat.writeFormat(forExtension: "cif") == .crystalCIF)
            try expect(MoleculeFileFormat.writeFormat(forExtension: "vasp") == .poscar)
            try expect(FolderListing.isOpenable(URL(fileURLWithPath: "/x/CONTCAR")))
            // A plain XYZ is not mistaken for a POSCAR.
            try expect(MoleculeFileFormat.detect(contents: "3\nwater\nO 0 0 0\nH 0.96 0 0\nH -0.24 0.93 0\n") == .xyz)
            let loaded = try MolecularFileLoader.load(url: testDataURL("io/crystal/POSCAR"))
            try expect(loaded.format == .poscar && loaded.molecule.cell != nil)
        },
        Check("io.crystal.cif.symmetryExpansion") {
            let m = try CrystalCIFFormat.parse(try crystalText("p21c_test.cif"))
            let c = try unwrap(m.cell)
            try expectClose(c.lengths.x, 5, tol: 1e-9)
            try expectClose(c.angles.y, 100, tol: 1e-9)
            // Cu on the inversion centre has 2 images, O and Cl in general positions 4 each.
            let count = { (z: Int) in m.atoms.filter { $0.atomicNumber == z }.count }
            try expect(count(29) == 2 && count(8) == 4 && count(17) == 4, "Cu \(count(29)) O \(count(8)) Cl \(count(17))")
            try expect(m.title == "Test P21/c", m.title)
            // Every atom lies inside the cell.
            for a in m.atoms {
                let f = c.fractional(a.position)
                try expect((0..<3).allSatisfy { f[$0] >= -1e-9 && f[$0] < 1 }, "\(f)")
            }
            // The image of O under (-x, y+1/2, -z+1/2) is present: (0.8, 0.8, 0.1).
            try expect(m.atoms.contains { $0.atomicNumber == 8 && simd_distance(c.fractional($0.position), Vec3(0.8, 0.8, 0.1)) < 1e-6 })
        },
        Check("io.crystal.cif.tokensAndSymops") {
            try expect(CrystalCIFFormat.value("5.4307(2)") == 5.4307)
            try expect(CrystalCIFFormat.value("?") == nil && CrystalCIFFormat.value(".") == nil)
            try expect(CrystalCIFFormat.element("Fe3+") == 26 && CrystalCIFFormat.element("O2-") == 8)
            try expect(CrystalCIFFormat.element("Cl1") == 17 && CrystalCIFFormat.element("C12A") == 6 && CrystalCIFFormat.element("CA1") == 6)
            try expect(CrystalCIFFormat.element("Ca") == 20)
            let op = try unwrap(SymOp("1/2+x, -y+1/2, z-1/4"))
            let p = op.apply(Vec3(0.1, 0.2, 0.3))
            try expectClose(simd_distance(p, Vec3(0.6, 0.3, 0.05)), 0, tol: 1e-12)
            try expect(SymOp("x,y") == nil && SymOp("a,b,c") == nil)
            let (items, loops, _) = CrystalCIFFormat.scan("data_a\n_name 'it''s here'\n_text\n;\nline one\n;\nloop_\n_k\n_v\n1 'a b'\n2 c # note\ndata_b\n_name other\n")
            try expect(items["_name"] == "it''s here", "\(items)")
            try expect(items["_text"] == "line one", "\(items)")
            try expect(loops.count == 1 && loops[0].rows == [["1", "a b"], ["2", "c"]], "\(loops.map(\.rows))")
        },
        Check("io.crystal.cif.roundTrip") {
            let m = try CrystalCIFFormat.parse(try crystalText("p21c_test.cif"))
            let back = try CrystalCIFFormat.parse(CrystalCIFFormat.write(m))
            try expect(back.atoms.count == m.atoms.count, "\(back.atoms.count)")
            let l0 = try unwrap(m.cell).lengths, l1 = try unwrap(back.cell).lengths
            try expectClose(simd_distance(l0, l1), 0, tol: 1e-4)
            // P1 output: the same fractional coordinates, so the same interatomic distances.
            try expectClose(simd_distance(m.atoms[0].position, m.atoms[3].position), simd_distance(back.atoms[0].position, back.atoms[3].position), tol: 1e-4)
            try expect(MoleculeFileFormat.detect(contents: CrystalCIFFormat.write(m)) == .crystalCIF)
        },
        Check("io.crystal.extendedXYZ") {
            let text = "2\nLattice=\"4 0 0 0 5 0 0 0 6\" Properties=species:S:1:pos:R:3 pbc=\"T T T\"\nNa 0 0 0\nCl 2 0 0\n"
            let m = try XYZFormat.parse(text)[0]
            try expectClose(try unwrap(m.cell).volume, 120, tol: 1e-9)
            let again = try XYZFormat.parse(XYZFormat.write(Molecule(atoms: m.atoms, title: "NaCl", cell: m.cell)))[0]
            try expect(again.cell == m.cell, "lattice written back")
            try expect(XYZFormat.write(again).components(separatedBy: "Lattice=").count == 2, "lattice not duplicated")
            try expect(try XYZFormat.parse("1\nplain\nH 0 0 0\n")[0].cell == nil)
        },
        Check("core.cell.supercellWrapAndCodable") {
            let m = try POSCARFormat.parse(try crystalText("POSCAR"))
            let s = m.supercell(2, 1, 3)
            try expect(s.atoms.count == 48 && s.atoms.enumerated().allSatisfy { $0.offset == $0.element.id })
            try expectClose(try unwrap(s.cell).lengths.x, 10.86, tol: 1e-9)
            try expectClose(try unwrap(s.cell).lengths.z, 16.29, tol: 1e-9)
            try expectClose(try unwrap(s.cellDensity), try unwrap(m.cellDensity), tol: 1e-9)
            var out = m
            out.atoms[0].position = m.cell!.cartesian(Vec3(1.25, -0.5, 0.1))
            let w = out.wrappedIntoCell()
            try expectClose(simd_distance(m.cell!.fractional(w.atoms[0].position), Vec3(0.25, 0.5, 0.1)), 0, tol: 1e-9)
            let data = try JSONEncoder().encode(m)
            try expect(try JSONDecoder().decode(Molecule.self, from: data) == m)
            // Molecules saved before cells existed still decode.
            let old = Data(#"{"atoms":[],"bonds":[],"charge":0,"multiplicity":1,"title":"x"}"#.utf8)
            try expect(try JSONDecoder().decode(Molecule.self, from: old).cell == nil)
        },
    ]

    static let ioClipboard: [Check] = [
        Check("io.clipboard.bareCoordinates") {
            guard case .coordinates(let m)? = ClipboardStructure.classify("O 0.0 0.0 0.0\nH 0.96 0 0\nH -0.24 0.93 0\n") else { throw CheckFailure(description: "not coordinates") }
            try expect(m.atoms.map(\.atomicNumber) == [8, 1, 1])
            // Gaussian: charge/multiplicity line, freeze codes, numbered labels, fragment tags.
            guard case .coordinates(let g)? = ClipboardStructure.classify("0 2\nC1 0 0.0 0.0 0.0\nCl(Fragment=1)  -1  1.8 0 0\n") else { throw CheckFailure(description: "gaussian") }
            try expect(g.atoms.map(\.atomicNumber) == [6, 17] && g.multiplicity == 2, "\(g.atoms.map(\.atomicNumber))")
            try expectClose(g.atoms[1].position.x, 1.8)
            // ORCA block and atomic numbers.
            guard case .coordinates(let o)? = ClipboardStructure.classify("* xyz -1 1\n8 0 0 0\n1 0.97 0 0\n*\n") else { throw CheckFailure(description: "orca") }
            try expect(o.charge == -1 && o.atoms.count == 2)
            // XYZ with its count and comment line.
            guard case .coordinates(let x)? = ClipboardStructure.classify("2\nhydrogen\nH 0 0 0\nH 0.74 0 0") else { throw CheckFailure(description: "xyz") }
            try expect(x.atoms.count == 2)
        },
        Check("io.clipboard.smilesAndRejects") {
            for s in ["CCO", "c1ccccc1", "CC(=O)Oc1ccccc1C(=O)O aspirin", "[Na+].[Cl-]", "N#N"] {
                guard case .smiles? = ClipboardStructure.classify(s) else { throw CheckFailure(description: "\(s) not SMILES") }
            }
            guard case .smiles(let a)? = ClipboardStructure.classify("CC(=O)Oc1ccccc1C(=O)O aspirin") else { return }
            try expect(a == "CC(=O)Oc1ccccc1C(=O)O", "name dropped")
            for s in ["Hello", "Caffeine", "the quick brown fox", "", "1 2 3", "C 0 0", "X 0 0 0"] {
                try expect(ClipboardStructure.classify(s) == nil, "'\(s)' accepted")
            }
        },
        Check("io.clipboard.fileText") {
            let mol = try String(contentsOf: testDataURL("io/mol_ethanol.mol"), encoding: .utf8)
            guard case .file(let f)? = ClipboardStructure.classify(mol) else { throw CheckFailure(description: "molfile not recognised") }
            try expect(f.format == .mol && f.molecule.atoms.count == 9, "\(f.molecule.atoms.count)")
            guard case .file(let p)? = ClipboardStructure.classify(try crystalText("POSCAR")) else { throw CheckFailure(description: "POSCAR text") }
            try expect(p.molecule.cell != nil)
        },
        Check("io.dropKind") {
            try expect(DropKind.classify(fileExtension: "vibeview") == .session)
            try expect(["xtc", "TRR", "dcd", "mdcrd"].allSatisfy { DropKind.classify(fileExtension: $0) == .trajectory } && DropKind.classify(fileExtension: "gro") == .structure)
            try expect(DropKind.classify(fileExtension: "SMI") == .collection && DropKind.classify(fileExtension: "csv") == .collection)
            try expect(DropKind.classify(fileExtension: "log") == .structure && DropKind.classify(fileExtension: "") == .structure)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-drop-\(UUID().uuidString).d")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try expect(DropKind.classify(dir) == .folder, "folder with a dot in its name")
            try expect(DropKind.classify(testDataURL("io/mol_ethanol.mol")) == .structure)
        },
    ]
}

private func unwrap<T>(_ v: T?, file: StaticString = #fileID, line: UInt = #line) throws -> T {
    guard let v else { throw CheckFailure(description: "\(file):\(line) unexpected nil") }
    return v
}
