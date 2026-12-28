import Foundation
import MolCore
import MolIO
import simd

// Sequences (PolymerSequence.swift) and biological assemblies as atoms (BiologicalAssembly.swift).

private func unwrap<T>(_ v: T?) throws -> T {
    guard let v else { throw CheckFailure(description: "nothing found") }
    return v
}

extension Checks {
    private static func residues(_ s: String, from first: Int, numbers: [Int]? = nil) -> [StatedResidue] {
        let three: [Character: String] = ["A": "ALA", "G": "GLY", "L": "LEU", "K": "LYS", "S": "SER", "V": "VAL", "T": "THR", "D": "ASP"]
        return s.enumerated().map { StatedResidue(name: three[$1] ?? "UNK", seq: numbers?[$0] ?? first + $0) }
    }

    static let ioPolymer: [Check] = [
        Check("io.sequence.pdbRecords", check_io_sequence_pdbRecords),
        Check("io.sequence.letters", check_io_sequence_letters),
        Check("io.sequence.alignByNumbers", check_io_sequence_alignByNumbers),
        Check("io.sequence.alignByNames", check_io_sequence_alignByNames),
        Check("io.sequence.mmcif", check_io_sequence_mmcif),
        Check("io.assembly.build", check_io_assembly_build),
        Check("io.assembly.details", check_io_assembly_details),
    ]

    private static func check_io_sequence_pdbRecords() throws {
        let text = """
        HEADER    OXYGEN TRANSPORT                        07-MAR-84   4HHB
        COMPND    MOL_ID: 1;
        COMPND   2 MOLECULE: HEMOGLOBIN SUBUNIT
        COMPND   3 ALPHA;
        COMPND   4 CHAIN: A, C;
        COMPND   5 MOL_ID: 2;
        COMPND   6 MOLECULE: HEMOGLOBIN SUBUNIT BETA;
        COMPND   7 CHAIN: B
        REMARK 465   M RES C SSSEQI
        REMARK 465     MET A     1
        REMARK 465     GLY A    52A
        SEQRES   1 A   15  MET VAL LEU SER PRO ALA ASP LYS THR ASN VAL LYS ALA
        SEQRES   2 A   15  GLY MSE
        SEQRES   1 B    3   DA  DC  DG
        MODRES 4HHB MSE A   15  MET  SELENOMETHIONINE
        HETNAM     JZ4 2-PROPYL-
        HETNAM   2 JZ4 PHENOL
        ATOM      1  N   VAL A   2       0.000   0.000   0.000  1.00  0.00           N

        """
        let i = PolymerInfo.parsePDB(text)
        try expect(i.entryID == "4HHB" && i.sequences["A"]?.count == 15 && i.sequences["B"]?.map(\.name) == ["DA", "DC", "DG"], "\(i.sequences)")
        try expect(i.descriptions == ["A": "HEMOGLOBIN SUBUNIT ALPHA", "C": "HEMOGLOBIN SUBUNIT ALPHA", "B": "HEMOGLOBIN SUBUNIT BETA"], "\(i.descriptions)")
        try expect(i.unresolved["A"] == [StatedResidue(name: "MET", seq: 1), StatedResidue(name: "GLY", seq: 52, iCode: "A")], "\(i.unresolved)")
        try expect(i.parents == ["MSE": "MET"] && i.compounds["JZ4"] == "2-PROPYL-PHENOL", "\(i.compounds)")
    }

    private static func check_io_sequence_letters() throws {
        let w = ["ALA", "HSD", "MSE", "SEP", "DA", "PSU", "SEC", "QQQ"].map { PolymerSequence.letter($0) }
        try expect(String(w.map(\.letter)) == "AHMSAUUX" && w.map(\.modified) == [false, false, true, true, false, true, false, true], "\(w)")
        try expect(PolymerSequence.letter("QQQ", parents: ["QQQ": "TRP"]) == ("W", true))
        try expect(PolymerSequence.isNucleotide("2MG") && !PolymerSequence.isNucleotide("MSE") && PolymerSequence.isNucleotide("DT"))
    }

    private static func check_io_sequence_alignByNumbers() throws {
        // GLK[SV]AAGL with S and V unresolved, numbered from 10.
        let stated = residues("GLKSVAAGL", from: 0).map { StatedResidue(name: $0.name) }
        let observed = residues("GLKAAGL", from: 0, numbers: [10, 11, 12, 15, 16, 17, 18])
        let at = try unwrap(PolymerSequence.align(observed, to: stated))
        try expect(at == [0, 1, 2, 5, 6, 7, 8], "\(at)")
        let n = PolymerSequence.numbered(stated, observed: observed, at: at, unresolved: [])
        try expect(n.map(\.seq) == Array(10...18), "\(n.map(\.seq))")
        // Repeats: nothing but the numbers says which alanines are missing.
        let poly = residues("AAAAAAAA", from: 0).map { StatedResidue(name: $0.name) }
        try expect(PolymerSequence.align(residues("AAAA", from: 0, numbers: [3, 4, 5, 6]), to: poly) == [2, 3, 4, 5])
        try expect(PolymerSequence.align(residues("AAAA", from: 0, numbers: [1, 2, 7, 8]), to: poly) == [0, 1, 6, 7])
    }

    private static func check_io_sequence_alignByNames() throws {
        // Numbers that jump without a gap (chymotrypsin numbering: 35, 37) and insertion codes.
        let stated = residues("GLKSVAAGLTDK", from: 0).map { StatedResidue(name: $0.name) }
        var observed = residues("GLKSVTDK", from: 0, numbers: [35, 37, 38, 39, 40, 60, 60, 61])
        observed[6].iCode = "A"
        let at = try unwrap(PolymerSequence.align(observed, to: stated))
        try expect(at == [0, 1, 2, 3, 4, 9, 10, 11], "\(at)")
        let n = PolymerSequence.numbered(stated, observed: observed, at: at, unresolved: [])
        try expect(n[5...8].map(\.seq) == [41, 42, 43, 44] && n[10].iCode == "A", "\(n.map(\.seq))")
        // Another sequence altogether.
        try expect(PolymerSequence.align(residues("KKTTKKTTKK", from: 1), to: stated) == nil)
        try expect(PolymerSequence.align(residues("GLKSVAAGLTDKK", from: 1), to: stated) == nil, "longer than the full sequence")
    }

    private static func check_io_sequence_mmcif() throws {
        let text = """
        data_9XYZ
        _entity.id 1
        _entity.pdbx_description 'Test protein'
        _entity_poly.entity_id 1
        _entity_poly.pdbx_strand_id A,B
        loop_
        _pdbx_poly_seq_scheme.asym_id
        _pdbx_poly_seq_scheme.entity_id
        _pdbx_poly_seq_scheme.seq_id
        _pdbx_poly_seq_scheme.mon_id
        _pdbx_poly_seq_scheme.pdb_seq_num
        _pdbx_poly_seq_scheme.auth_seq_num
        _pdbx_poly_seq_scheme.pdb_strand_id
        _pdbx_poly_seq_scheme.pdb_ins_code
        A 1 1 GLY 21 ? A .
        A 1 2 MSE 22 22 A .
        A 1 2 MET 22 22 A .
        A 1 3 LYS 22 22 A A
        loop_
        _chem_comp.id
        _chem_comp.name
        _chem_comp.mon_nstd_parent_comp_id
        MSE SELENOMETHIONINE MET
        LYS LYSINE ?
        loop_
        _pdbx_struct_assembly.id
        _pdbx_struct_assembly.details
        _pdbx_struct_assembly.method_details
        _pdbx_struct_assembly.oligomeric_details
        1 author_and_software_defined_assembly PISA dimeric
        2 'complete icosahedral assembly' ? 60-meric
        loop_
        _pdbx_struct_assembly_gen.assembly_id
        _pdbx_struct_assembly_gen.oper_expression
        _pdbx_struct_assembly_gen.asym_id_list
        1 1 A
        2 1 A
        loop_
        _atom_site.group_PDB
        _atom_site.id
        _atom_site.type_symbol
        _atom_site.label_atom_id
        _atom_site.label_comp_id
        _atom_site.label_asym_id
        _atom_site.label_seq_id
        _atom_site.auth_asym_id
        _atom_site.auth_seq_id
        _atom_site.pdbx_PDB_ins_code
        _atom_site.Cartn_x
        _atom_site.Cartn_y
        _atom_site.Cartn_z
        HETATM 1 C CA MSE A 2 A 22 ? 1.0 0.0 0.0
        ATOM 2 C CA LYS A 3 A 22 A 4.8 0.0 0.0
        HETATM 3 O O HOH B . A 101 ? 9.0 0.0 0.0

        """
        let f = try MMCIFFormat.parse(text), i = f.polymers
        try expect(i.sequences["A"] == [StatedResidue(name: "GLY", seq: 21), StatedResidue(name: "MSE", seq: 22), StatedResidue(name: "LYS", seq: 22, iCode: "A")], "\(i.sequences)")
        try expect(i.descriptions["B"] == "Test protein" && i.parents["MSE"] == "MET" && i.parents["LYS"] == nil && i.entryID == "9XYZ", "\(i)")
        try expect(f.pdb.atomRecords[0].map(\.labelSeq) == [2, 3, nil])
        try expect(f.pdb.assemblies.map(\.details) == ["dimer (author and PISA)", "60-mer (complete icosahedral assembly)"], "\(f.pdb.assemblies.map(\.details))")
    }

    private static func check_io_assembly_build() throws {
        // Chain A (Cys, a zinc on the twofold axis) and chain B; the axis is z through (2, 0).
        var m = Molecule(atoms: [
            Atom(id: 0, atomicNumber: 6, position: Vec3(0, 1, 0)), Atom(id: 1, atomicNumber: 16, position: Vec3(1, 0.2, 0)),
            Atom(id: 2, atomicNumber: 30, position: Vec3(2, 0, 5)), Atom(id: 3, atomicNumber: 8, position: Vec3(9, 9, 9)),
            Atom(id: 4, atomicNumber: 1, position: Vec3(0, 2, 0)),
        ], bonds: [Bond(0, 1, order: .single), Bond(0, 4, order: .single)], charge: 1)
        m.title = "t"
        let two: [Double] = [-1, 0, 0, 4, 0, -1, 0, 0, 0, 0, 1, 0]
        let a = PDBAssembly(id: "1", parts: [.init(chains: ["A"], operators: [PDBAssembly.identity, two]), .init(chains: ["B"], operators: [two]), .init(chains: ["Z"], operators: [two])])
        let plan = AssemblyBuilder.plan(a, present: ["A", "B"])
        try expect(plan.copies.map(\.name) == ["A", "A-2", "B"] && plan.copies.map(\.unit) == [0, 1, 1] && plan.operators.count == 2, "\(plan)")
        try expect(AssemblyBuilder.atomCount(plan, perChain: ["A": 3, "B": 1]) == 7)
        // The hydrogen has no chain: it follows its carbon.
        let r = AssemblyBuilder.build(a, from: m, chains: ["A", "A", "A", "B", nil])
        let z = r.molecule.atoms.map(\.atomicNumber)
        try expect(z == [6, 16, 30, 1, 6, 16, 1, 8] && r.shared == 1, "\(z), shared \(r.shared)")
        try expect(r.molecule.atoms[4].position == Vec3(4, -1, 0) && r.molecule.atoms[7].position == Vec3(-5, -9, 9))
        // S–S 2.04 Å across the axis.
        try expect(r.molecule.bonds.map { [$0.a, $0.b] } == [[0, 1], [0, 3], [4, 5], [4, 6], [1, 5]] && r.bridges == 1, "\(r.molecule.bonds)")
        try expect(r.molecule.assembly == "1" && r.molecule.atoms.map(\.id) == Array(0..<8) && r.molecule.charge == 1)
        // Two copies of everything: twice the charge.
        let whole = AssemblyBuilder.build(PDBAssembly(id: "2", parts: [.init(chains: ["A", "B"], operators: [PDBAssembly.identity, two])]), from: m, chains: ["A", "A", "A", "B", nil])
        try expect(whole.molecule.charge == 2 && whole.molecule.atoms.count == 9, "\(whole.molecule.charge)")
        // A session keeps the id; one written before has none.
        let back = try JSONDecoder().decode(Molecule.self, from: JSONEncoder().encode(r.molecule))
        try expect(back == r.molecule)
        try expect(try JSONDecoder().decode(Molecule.self, from: Data(#"{"atoms":[],"bonds":[],"charge":0,"multiplicity":1,"title":""}"#.utf8)).assembly == nil)
    }

    private static func check_io_assembly_details() throws {
        var a = PDBAssembly(id: "1", parts: [])
        try expect(a.details.isEmpty)
        a.authorState = "TETRAMERIC"
        try expect(a.details == "tetramer (author)")
        a.softwareState = "TETRAMERIC"; a.software = "PISA"
        try expect(a.details == "tetramer (author and PISA)")
        a.softwareState = "21-MERIC"
        try expect(a.details == "tetramer (author), 21-mer (PISA)")
    }
}
