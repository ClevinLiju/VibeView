import Foundation
import MolSIMD
@testable import MolCore
import MolBuild
import MolIO

// InChI, CIP labels, isotopes and the inversion of centres. The InChIs and keys are PubChem's; the labels are those of the
// names in the literature.

private func expectEqual<T: Equatable>(_ a: T, _ b: T, _ what: String = "", file: StaticString = #fileID, line: UInt = #line) throws {
    try expect(a == b, "\(what) got \(a), want \(b)", file: file, line: line)
}

extension Checks {
    /// Name, SMILES, the CIP labels of its name in alphabetical order, InChI, InChIKey.
    static let identified: [(name: String, smiles: String, labels: String, inchi: String, key: String)] = [
        ("L-alanine", "C[C@@H](C(=O)O)N", "S",
         "InChI=1S/C3H7NO2/c1-2(4)3(5)6/h2H,4H2,1H3,(H,5,6)/t2-/m0/s1", "QNAYBMKLOCPYGJ-REOHCLBHSA-N"),
        ("beta-D-glucopyranose", "C([C@@H]1[C@H]([C@@H]([C@H]([C@@H](O1)O)O)O)O)O", "RRRSS",
         "InChI=1S/C6H12O6/c7-1-2-3(8)4(9)5(10)6(11)12-2/h2-11H,1H2/t2-,3-,4+,5-,6-/m1/s1", "WQZGKKKJIJFFOK-VFUOTHLCSA-N"),
        ("esomeprazole", "CC1=CN=C(C(=C1OC)C)C[S@](=O)C2=NC3=C(N2)C=C(C=C3)OC", "S",
         "InChI=1S/C17H19N3O3S/c1-10-8-18-15(11(2)16(10)23-4)9-24(21)17-19-13-6-5-12(22-3)7-14(13)20-17/h5-8H,9H2,1-4H3,(H,19,20)/t24-/m0/s1", "SUBDBMMJDZJVOS-DEOSSOPVSA-N"),
        ("(R)-methyl p-tolyl sulfoxide", "CC1=CC=C(C=C1)[S@](=O)C", "R",
         "InChI=1S/C8H10OS/c1-7-3-5-8(6-4-7)10(2)9/h3-6H,1-2H3/t10-/m1/s1", "FEVALTJSQBFLEU-SNVBAGLBSA-N"),
        ("meso-tartaric acid", "[C@@H]([C@@H](C(=O)O)O)(C(=O)O)O", "RS",
         "InChI=1S/C4H6O6/c5-1(3(7)8)2(6)4(9)10/h1-2,5-6H,(H,7,8)(H,9,10)/t1-,2+", "FEWJPZIEWOKRBE-XIXRPRMCSA-N"),
        ("L-tartaric acid", "[C@@H]([C@H](C(=O)O)O)(C(=O)O)O", "RR",
         "InChI=1S/C4H6O6/c5-1(3(7)8)2(6)4(9)10/h1-2,5-6H,(H,7,8)(H,9,10)/t1-,2-/m1/s1", "FEWJPZIEWOKRBE-JCYAYHJZSA-N"),
        ("L-isoleucine", "CC[C@H](C)[C@@H](C(=O)O)N", "SS",
         "InChI=1S/C6H13NO2/c1-3-4(2)5(7)6(8)9/h4-5H,3,7H2,1-2H3,(H,8,9)/t4-,5-/m0/s1", "AGPKZVBTJJNPAG-WHFBIAKZSA-N"),
        ("testosterone", "C[C@]12CC[C@H]3[C@H]([C@@H]1CC[C@@H]2O)CCC4=CC(=O)CC[C@]34C", "RRSSSS",
         "InChI=1S/C19H28O2/c1-18-9-7-13(20)11-12(18)3-4-14-15-5-6-17(21)19(15,2)10-8-16(14)18/h11,14-17,21H,3-10H2,1-2H3/t14-,15-,16-,17-,18-,19-/m0/s1", "MUMGGOZAMZWBJJ-DYKIIFRCSA-N"),
        ("sofosbuvir", "C[C@@H](C(=O)OC(C)C)N[P@](=O)(OC[C@@H]1[C@H]([C@@]([C@@H](O1)N2C=CC(=O)NC2=O)(C)F)O)OC3=CC=CC=C3", "RRRRSS",
         "InChI=1S/C22H29FN3O9P/c1-13(2)33-19(29)14(3)25-36(31,35-15-8-6-5-7-9-15)32-12-16-18(28)22(4,23)20(34-16)26-11-10-17(27)24-21(26)30/h5-11,13-14,16,18,20,28H,12H2,1-4H3,(H,25,31)(H,24,27,30)/t14-,16+,18+,20+,22+,36-/m0/s1", "TTZHDVOVKQGIBA-IQWMDFIBSA-N"),
        ("cocaine", "CN1[C@H]2CC[C@@H]1[C@H]([C@H](C2)OC(=O)C3=CC=CC=C3)C(=O)OC", "RRSS",
         "InChI=1S/C17H21NO4/c1-18-12-8-9-13(18)15(17(20)21-2)14(10-12)22-16(19)11-6-4-3-5-7-11/h3-7,12-15H,8-10H2,1-2H3/t12-,13+,14-,15+/m0/s1", "ZPUCINDJVBIVPJ-LJISPDSOSA-N"),
        ("tropinone", "CN1[C@@H]2CC[C@H]1CC(=O)C2", "RS",
         "InChI=1S/C8H13NO/c1-9-6-2-3-7(9)5-8(10)4-6/h6-7H,2-5H2,1H3/t6-,7+", "QQXLDOJGLXJCSE-KNVOCYPGSA-N"),
        ("fumaric acid", "C(=C/C(=O)O)\\C(=O)O", "E",
         "InChI=1S/C4H4O4/c5-3(6)1-2-4(7)8/h1-2H,(H,5,6)(H,7,8)/b2-1+", "VZCYOOQTPOCHFL-OWOJBTEDSA-N"),
        ("maleic acid", "C(=C\\C(=O)O)\\C(=O)O", "Z",
         "InChI=1S/C4H4O4/c5-3(6)1-2-4(7)8/h1-2H,(H,5,6)(H,7,8)/b2-1-", "VZCYOOQTPOCHFL-UPHRSURJSA-N"),
        ("tamoxifen", "CC/C(=C(\\C1=CC=CC=C1)/C2=CC=C(C=C2)OCCN(C)C)/C3=CC=CC=C3", "Z",
         "InChI=1S/C26H29NO/c1-4-25(21-11-7-5-8-12-21)26(22-13-9-6-10-14-22)23-15-17-24(18-16-23)28-20-19-27(2)3/h5-18H,4,19-20H2,1-3H3/b26-25-", "NKANXQFJJICGDU-QPLCGJKRSA-N"),
        ("cis-1,2-dimethylcyclohexane", "C[C@@H]1CCCC[C@@H]1C", "RS",
         "InChI=1S/C8H16/c1-7-5-3-4-6-8(7)2/h7-8H,3-6H2,1-2H3/t7-,8+", "KVZJLSYJROEPSQ-OCAPTIKFSA-N"),
        ("glucose-13C6", "[13CH2]([13C@H]([13C@H]([13C@@H]([13C@H]([13CH]=O)O)O)O)O)O", "RRRS",
         "InChI=1S/C6H12O6/c7-1-3(9)5(11)6(12)4(10)2-8/h1,3-6,8-12H,2H2/t3-,4+,5+,6+/m0/s1/i1+1,2+1,3+1,4+1,5+1,6+1", "GZCGUPFRVQAUEE-AEKYUDOOSA-N"),
        ("dexamethasone", "C[C@@H]1C[C@H]2[C@@H]3CCC4=CC(=O)C=C[C@@]4([C@]3([C@H](C[C@@]2([C@]1(C(=O)CO)O)C)O)F)C", "RRRSSSSS",
         "InChI=1S/C22H29FO5/c1-12-8-16-15-5-4-13-9-14(25)6-7-19(13,2)21(15,23)17(26)10-20(16,3)22(12,28)18(27)11-24/h6-7,9,12,15-17,24,26,28H,4-5,8,10-11H2,1-3H3/t12-,15+,16+,17+,19+,20+,21+,22+/m1/s1", "UREBDLICKHMUKA-CXSFZGCWSA-N"),
        ("sucrose", "C([C@@H]1[C@H]([C@@H]([C@H]([C@H](O1)O[C@]2([C@H]([C@@H]([C@H](O2)CO)O)O)CO)O)O)O)O", "RRRRSSSSS",
         "InChI=1S/C12H22O11/c13-1-4-6(16)8(18)9(19)11(21-4)23-12(3-15)10(20)7(17)5(2-14)22-12/h4-11,13-20H,1-3H2/t4-,5-,6-,7-,8+,9-,10+,11-,12+/m1/s1", "CZMRCDWAGMRECN-UGDNZRGBSA-N"),
        ("sodium chloride", "[Na+].[Cl-]", "",
         "InChI=1S/ClH.Na/h1H;/q;+1/p-1", "FAPWRFPIFSIZLT-UHFFFAOYSA-M"),
        ("ferrocene", "[CH-]1C=CC=C1.[CH-]1C=CC=C1.[Fe+2]", "",
         "InChI=1S/2C5H5.Fe/c2*1-2-4-5-3-1;/h2*1-5H;/q2*-1;+2", "KTWOOEGAPBSYNW-UHFFFAOYSA-N"),
        ("chloroform-d", "[2H]C(Cl)(Cl)Cl", "",
         "InChI=1S/CHCl3/c2-1(3)4/h1H/i1D", "HEDRZPFGACZZDS-MICDWDOJSA-N"),
        ("methanol-d4", "[2H]C([2H])([2H])O[2H]", "",
         "InChI=1S/CH4O/c1-2/h2H,1H3/i1D3,2D", "OKKJLVBELUTLKV-MZCSYVLQSA-N"),
        ("deuterium oxide", "[2H]O[2H]", "",
         "InChI=1S/H2O/h1H2/i/hD2", "XLYOFNOQVPJJNP-ZSJDYOACSA-N"),
        ("TEMPO", "CC1(CCCC(N1[O])(C)C)C", "",
         "InChI=1S/C9H18NO/c1-8(2)6-5-7-9(3,4)10(8)11/h5-7H2,1-4H3", "QYTDEUPAUMOIOP-UHFFFAOYSA-N"),
        ("nitric oxide", "[N]=O", "",
         "InChI=1S/NO/c1-2", "MWUXSHHQAYIFBG-UHFFFAOYSA-N"),
        ("sodium benzoate", "C1=CC=C(C=C1)C(=O)[O-].[Na+]", "",
         "InChI=1S/C7H6O2.Na/c8-7(9)6-4-2-1-3-5-6;/h1-5H,(H,8,9);/q;+1/p-1", "WXMKPNITSTVMEF-UHFFFAOYSA-M"),
        ("betaine", "C[N+](C)(C)CC(=O)[O-]", "",
         "InChI=1S/C5H11NO2/c1-6(2,3)4-5(7)8/h4H2,1-3H3", "KWIUHFFTVRNATP-UHFFFAOYSA-N"),
        ("nitrobenzene", "C1=CC=C(C=C1)[N+](=O)[O-]", "",
         "InChI=1S/C6H5NO2/c8-7(9)6-4-2-1-3-5-6/h1-5H", "LQNUZADURLCDLV-UHFFFAOYSA-N"),
        ("diazomethane", "C=[N+]=[N-]", "",
         "InChI=1S/CH2N2/c1-3-2/h1H2", "YXHKONLOYHBTNS-UHFFFAOYSA-N"),
        ("guanine", "C1=NC2=C(N1)C(=O)NC(=N2)N", "",
         "InChI=1S/C5H5N5O/c6-5-9-3-2(4(11)10-5)7-1-8-3/h1H,(H4,6,7,8,9,10,11)", "UYTPUPDQBNUYGX-UHFFFAOYSA-N"),
        ("cisplatin", "N.N.Cl[Pt]Cl", "",
         "InChI=1S/2ClH.2H3N.Pt/h2*1H;2*1H3;/q;;;;+2/p-2", "LXZZYRPGZAFOLE-UHFFFAOYSA-L"),
        ("trimethyl phosphate", "COP(=O)(OC)OC", "",
         "InChI=1S/C3H9O4P/c1-5-8(4,6-2)7-3/h1-3H3", "WVLBCYQITXONBZ-UHFFFAOYSA-N"),
    ]

    private static func labelText(_ l: CIP.Labels) -> String {
        (l.centers.map(\.label) + l.doubleBonds.map(\.label)).map { $0?.rawValue ?? "?" }.sorted().joined()
    }
    private static func labels(_ smiles: String) throws -> String {
        let p = try SMILES.parse(smiles)
        return labelText(CIP.labels(p.molecule, spec: p.stereo))
    }

    static let identity: [Check] = [
        Check("inchi.published InChIs and keys, from SMILES and from 3D") {
            for c in identified {
                let p = try SMILES.parse(c.smiles)
                let flat = try InChI.make(p.molecule, spec: p.stereo)
                try expect(flat.inchi == c.inchi && flat.key == c.key, "\(c.name): \(flat.inchi) \(flat.key)")
                let solid = try InChI.make(try SMILES3D.build(c.smiles))
                try expect(solid.inchi == c.inchi, "\(c.name) in 3D: \(solid.inchi)")
            }
        },
        Check("inchi.read back: the structure of an InChI has that InChI") {
            for c in identified {
                let p = try SMILES.parse(c.inchi)
                try expectEqual(try InChI.make(p.molecule, spec: p.stereo).inchi, c.inchi, c.name)
            }
            // The library stores acetamide as an imidic acid; people mean the amide.
            let amide = try SMILES.parse("InChI=1S/C2H5NO/c1-2(3)4/h1H3,(H2,3,4)")
            try expectEqual(SMILES.write(amide.molecule), "CC(N)=O")
        },
        Check("inchi.odd input is refused with a reason") {
            for bad in ["InChI=", "InChI=1S/", "InChI=1S/C2H6O/c1-2-9/h3H", "InChI=1S/C2H6O/c1-2-3/h3H,2H2,1H3/t99-", "InChI=1S/C" + String(repeating: "9", count: 4000), "InChI=1S/Zz/", "InChI=1S/(((((", "InChI=2X/CH4/h1H4\u{0}"] {
                do { _ = try SMILES.parse(bad); throw CheckFailure(description: "read \(bad.prefix(60))") } catch let e as SMILESError { try expect(!"\(e)".isEmpty) }
            }
            var chain = Molecule(atoms: (0..<1024).map { Atom(id: $0, atomicNumber: 6, position: Vec3(Double($0) * 1.5, 0, 0)) })
            chain.bonds = (1..<1024).map { Bond($0 - 1, $0, order: .single) }
            for m in [Molecule(), Molecule(atoms: [Atom(id: 0, atomicNumber: 0, position: .zero)]), chain] {
                do { _ = try InChI.make(m); throw CheckFailure(description: "an InChI for \(m.atoms.count) atoms") } catch let e as InChI.Failure { try expect(!e.description.isEmpty) }
            }
        },
        Check("inchi.calls from many threads") {
            let c = identified[3], p = try SMILES.parse(c.smiles)
            let wrong = LockedCount()
            DispatchQueue.concurrentPerform(iterations: 200) { _ in
                if (try? InChI.make(p.molecule, spec: p.stereo).inchi) != c.inchi { wrong.add() }
            }
            try expectEqual(wrong.value, 0)
        },
        Check("cip.labels of the names in the literature") {
            for c in identified { try expectEqual(try labels(c.smiles), c.labels, c.name) }
            for (name, smiles, want) in [
                ("D-alanine", "C[C@H](C(=O)O)N", "R"), ("L-cysteine (sulfur outranks)", "C([C@@H](C(=O)O)N)S", "R"),
                ("(S)-lactic acid", "C[C@@H](C(=O)O)O", "S"), ("(S)-CHFClBr", "[C@@](F)(Cl)(Br)[H]", "S"),
                ("(2R,3s,4S)-ribitol", "OC[C@H](O)[C@H](O)[C@H](O)CO", "RSs"), ("(2R,3r,4S)-xylitol", "OC[C@H](O)[C@@H](O)[C@H](O)CO", "RSr"),
                ("(1r,4r)-4-methylcyclohexanol, trans", "C[C@H]1CC[C@H](O)CC1", "rr"), ("(1s,4s), cis", "C[C@H]1CC[C@@H](O)CC1", "ss"),
                ("beside a centre that is not stated", "CC(O)[C@H](O)CC", "R"),
            ] { try expectEqual(try labels(smiles), want, name) }
        },
        Check("cip.a centre on a mirror plane is r or s, never R or S") {
            for smiles in ["C[C@H]1CC[C@H](CC1)[C@H]1CC[C@H](C)CC1", "C[C@H]1CC[C@@H](CC1)[C@@H]1CC[C@H](C)CC1", "O[C@H]1C[C@@H](O)C1"] {
                let l = try labels(smiles)
                try expect(!l.isEmpty && l.allSatisfy { "rs".contains($0) }, "\(smiles): \(l)")
            }
            // Two pairs of mirror-image arms: the mirror turns the centre round after all, so it is R or S.
            let one = "C[C@H](F)[C@]([C@@H](C)F)([C@H](C)Cl)[C@@H](C)Cl"
            let other = one.replacingOccurrences(of: "@@", with: "#").replacingOccurrences(of: "@", with: "@@").replacingOccurrences(of: "#", with: "@")
            let l = try [one, other].map { s in try CIP.labels(SMILES.parse(s).molecule, spec: SMILES.parse(s).stereo).centers.first { $0.atom == 3 }?.label?.rawValue ?? "?" }
            try expect(l.sorted() == ["R", "S"], "\(l)")
        },
        Check("cip.the same labels in 3D and whatever the order of the atoms") {
            for c in identified {
                let m = try SMILES3D.build(c.smiles)
                try expectEqual(labelText(CIP.labels(m)), c.labels, c.name)
                let n = m.atoms.count
                var back = m
                back.atoms = m.atoms.reversed().enumerated().map { var a = $1; a.id = $0; return a }
                back.bonds = m.bonds.reversed().map { Bond(n - 1 - $0.b, n - 1 - $0.a, order: $0.order) }
                try expectEqual(labelText(CIP.labels(back)), c.labels, c.name + " reversed")
            }
        },
        Check("stereo.sulfur and phosphorus centres: SMILES, 3D and back") {
            // PubChem: both spellings of one sulfoxide, and the two enantiomers of a phosphine.
            for (smiles, inchi) in [
                ("C[S@](=O)CC", "InChI=1S/C3H8OS/c1-3-5(2)4/h3H2,1-2H3/t5-/m0/s1"), ("[S@](=O)(C)CC", "InChI=1S/C3H8OS/c1-3-5(2)4/h3H2,1-2H3/t5-/m0/s1"),
                ("[P@](C)(CC)c1ccccc1", "InChI=1S/C9H13P/c1-3-10(2)9-7-5-4-6-8-9/h4-8H,3H2,1-2H3/t10-/m0/s1"),
                ("C[P@](CC)c1ccccc1", "InChI=1S/C9H13P/c1-3-10(2)9-7-5-4-6-8-9/h4-8H,3H2,1-2H3/t10-/m1/s1"),
            ] {
                let p = try SMILES.parse(smiles)
                try expectEqual(try InChI.make(p.molecule, spec: p.stereo).inchi, inchi, smiles)
                let m = try SMILES3D.build(smiles)
                try expectEqual(try InChI.make(m).inchi, inchi, smiles + " in 3D")
                let written = SMILES.write(m), q = try SMILES.parse(written)
                try expectEqual(try InChI.make(q.molecule, spec: q.stereo).inchi, inchi, smiles + " as " + written)
            }
            // Sulfonium, sulfoximine, phosphine oxide, phosphorothioate: distinct ligands, so a centre; its mirror image differs.
            for (one, other) in [("C[S@+](CC)CCC", "C[S@@+](CC)CCC"), ("C[S@](=O)(=N)CC", "C[S@@](=O)(=N)CC"), ("C[P@](=O)(CC)c1ccccc1", "C[P@@](=O)(CC)c1ccccc1"), ("CO[P@](=O)(OCC)SC", "CO[P@@](=O)(OCC)SC")] {
                let a = SMILES.write(try SMILES3D.build(one)), b = SMILES.write(try SMILES3D.build(other))
                try expect(a.contains("@") && b.contains("@") && a != b, "\(a) \(b)")
                try expectEqual(SMILES.write(try SMILES3D.build(a)), a, one)
            }
            // No centre: two equal ligands, or two oxygens that a proton tells apart only on paper.
            for flat in ["CS(=O)C", "CS(=O)(=O)CC", "CP(=O)(OC)OC"] { try expect(try CIP.labels(SMILES3D.build(flat)).centers.isEmpty, flat) }
        },
        Check("stereo.water and H2S from SMILES are bent") {
            for s in ["O", "S"] {
                let p = try SMILES3D.build(s).positions
                let a = simd_normalize(p[1] - p[0]), b = simd_normalize(p[2] - p[0])
                try expect((88...112).contains(acos(simd_dot(a, b)) * 180 / .pi), "\(s): \(acos(simd_dot(a, b)) * 180 / .pi)")
            }
        },
        Check("stereo.N-H imines") {
            for (e, z) in [("C/C(CC)=N/[H]", "C/C(CC)=N\\[H]"), ("[H]/N=C(/C)CC", "[H]/N=C(\\C)CC")] {
                let a = SMILES.write(try SMILES3D.build(e)), b = SMILES.write(try SMILES3D.build(z))
                try expect(a != b && a.contains("/") && b.contains("/"), "\(a) \(b)")
                try expectEqual(SMILES.write(try SMILES3D.build(a)), a)
            }
        },
        Check("stereo.invert a centre") {
            func inverted(_ smiles: String, _ want: String, element: Int) throws {
                let m = try SMILES3D.build(smiles)
                guard let c = CIP.labels(m).centers.first(where: { m.atoms[$0.atom].atomicNumber == element })?.atom else { throw CheckFailure(description: "no centre in \(smiles)") }
                let r = try InvertCenter.invert(m, center: c)
                try expectEqual(try InChI.make(r.molecule).inchi, try InChI.make(try SMILES3D.build(want)).inchi, smiles)
                // Bonds keep their lengths unless the groups had to be relaxed.
                if !r.relaxed { for b in m.bonds { try expectClose(simd_distance(r.molecule.atoms[b.a].position, r.molecule.atoms[b.b].position), simd_distance(m.atoms[b.a].position, m.atoms[b.b].position), tol: 1e-9) } }
                try expectEqual(try InChI.make(try InvertCenter.invert(r.molecule, center: c).molecule).inchi, try InChI.make(m).inchi, "twice")
            }
            try inverted("N[C@@H](C)C(=O)O", "N[C@H](C)C(=O)O", element: 6)
            try inverted("C[S@](=O)CC", "C[S@@](=O)CC", element: 16)
            try inverted("C[C@H]1CCCCO1", "C[C@@H]1CCCCO1", element: 6)   // two ring bonds: the other two change places
            let spiro = try SMILES3D.build("C[C@]12CCC(=O)C[C@@H]1CCCC2")   // a ring fusion with one free group
            let ring = try SMILES3D.build("C1C[C@H]2C[C@@H]1C(=O)C2")   // bridgeheads: only the hydrogen is free
            for (m, z) in [(spiro, 4), (ring, 3)] {
                let adj = m.adjacency()
                guard let c = CIP.labels(m).centers.first(where: { adj[$0.atom].filter { m.atoms[$0].atomicNumber == 6 }.count >= z })?.atom else { throw CheckFailure(description: "no centre") }
                do { _ = try InvertCenter.invert(m, center: c); throw CheckFailure(description: "inverted a ring centre") } catch let e as InvertCenter.Refusal { try expect(e.description.contains("ring"), e.description) }
            }
            do { _ = try InvertCenter.invert(ring, center: 9999); throw CheckFailure(description: "no such atom") } catch is InvertCenter.Refusal {}
        },
        Check("isotopes.files, SMILES, mass and formula") {
            let m = try SMILES3D.build("[2H]C([2H])([2H])[13CH2][18OH]")
            try expectEqual(m.isotopicFormula, "C[13C]H3D3[18O]")
            try expectEqual(m.formula, "C2H6O")
            // CD3-13CH2-18OH from the nuclide masses (AME2020) and the atomic weights of C and H.
            try expectClose(m.atoms.reduce(0) { $0 + $1.mass }, 12.011 + 13.003355 + 17.999160 + 3 * 2.014102 + 3 * 1.008, tol: 0.002)
            let smiles = SMILES.write(m)
            for read in [try MDLMolFormat.parse(MDLMolFormat.write(m))[0].molecule, try CMLFormat.parse(CMLFormat.write(m))[0]] {
                try expectEqual(read.atoms.map(\.isotope), m.atoms.map(\.isotope))
                try expectEqual(SMILES.write(read), smiles)
            }
            try expect(smiles.contains("[13CH2]") && smiles.contains("[18OH]") && smiles.contains("[2H]"), smiles)
            var w = m
            do { try w.setIsotope(500, atoms: [0]); throw CheckFailure(description: "hydrogen-500") } catch is IsotopeError {}
            try w.setIsotope(nil, atoms: Array(w.atoms.indices))
            try expect(!w.hasIsotopes && SMILES.write(w) == "CCO")
        },
        Check("isotopes.a chiral CHDTCl-like centre exists only through its isotope") {
            try expectEqual(try labels("[2H][C@H](O)C"), "S")   // (S)-[1-2H]ethanol
            try expectEqual(try labels("[2H][C@@H](O)C"), "R")
        },
    ]
}

private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
