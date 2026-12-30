import Foundation
import MolSIMD
@testable import MolCore
import MolBuild
import MolIO

// Stereochemistry: SMILES @/@@ and / \ through parsing, 3D building, perception and writing (ported from the macOS
// 0.6.0 checks, origin/main Sources/MolChecks/CoreChecks+Stereo.swift; the energy-diagram and substructure checks
// there belong to the collections port). Windows additions: canonical SMILES round trips, wedges in the 2D exports.
// STEREO_OUT=dir writes our 3D builds (*.mol) and SMILES (*.smi) for comparison with RDKit;
// STEREO_IN=dir reads RDKit-embedded *.mol files and writes our SMILES for them (*.ours.smi).

/// The double bonds that the drawing shows the other way round (those whose substituents are drawn).
fileprivate func drawnWrong(_ dd: Depiction, _ spec: StereoSpec) -> [DoubleBondStereo] {
    spec.doubleBonds.filter { db in
        guard let a = dd.sourceIndex.firstIndex(of: db.a), let b = dd.sourceIndex.firstIndex(of: db.b),
              let ra = dd.sourceIndex.firstIndex(of: db.refA), let rb = dd.sourceIndex.firstIndex(of: db.refB) else { return false }
        let e = dd.points[b] - dd.points[a]
        func side(_ q: Vec2) -> Double { let v = q - dd.points[a]; return e.x * v.y - e.y * v.x }
        return (side(dd.points[ra]) * side(dd.points[rb]) > 0) != db.cis
    }
}

/// The same structure with its atoms in another order.
fileprivate func shuffled(_ m: Molecule, _ seed: inout UInt64) -> Molecule {
    var place = Array(m.atoms.indices)   // where each atom goes
    for i in place.indices.reversed() {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        place.swapAt(i, Int(seed >> 33) % (i + 1))
    }
    var out = m
    for i in m.atoms.indices { out.atoms[place[i]] = m.atoms[i]; out.atoms[place[i]].id = place[i] }
    out.bonds = m.bonds.map { Bond(place[$0.a], place[$0.b], order: $0.order) }
    return out
}

extension Checks {
    static let stereoSamples: [(String, String)] = [
        ("L-alanine", "N[C@@H](C)C(=O)O"), ("D-alanine", "N[C@H](C)C(=O)O"),
        ("R-2-butanol", "C[C@@H](O)CC"), ("S-ibuprofen", "CC(C)Cc1ccc(cc1)[C@H](C)C(=O)O"),
        ("menthol", "CC(C)[C@@H]1CC[C@@H](C)C[C@H]1O"), ("glucose", "OC[C@H]1OC(O)[C@H](O)[C@@H](O)[C@@H]1O"),
        ("trans-2-butene", "C/C=C/C"), ("cis-2-butene", "C/C=C\\C"), ("E-stilbene", "c1ccccc1/C=C/c1ccccc1"),
        ("diene", "C/C=C/C=C\\C"), ("trans-dimethylcyclohexane", "C[C@H]1CCCC[C@@H]1C"),
        ("S-nicotine", "CN1CCC[C@H]1c1cccnc1"), ("R-thalidomide", "O=C1CC[C@@H](N2C(=O)c3ccccc3C2=O)C(=O)N1"),
        ("halomethane", "[C@@H](Cl)(F)Br"), ("tamoxifen-like", "CC/C(=C(\\c1ccccc1)c1ccccc1)c1ccccc1"),
    ]

    /// Windows extra: a steroid with six centres (testosterone).
    static let stereoSteroid = "C[C@]12CC[C@H]3[C@H]([C@@H]1CC[C@@H]2O)CCC4=CC(=O)CC[C@]34C"

    static let stereo: [Check] = [
        Check("stereo.parse @ @@ and / \\") {
            let a = try SMILES.parse("N[C@@H](C)C(=O)O")
            try expect(a.stereo.tetrahedral.count == 1 && a.stereo.tetrahedral[0].center == 1 && !a.stereo.tetrahedral[0].anticlockwise)
            let t = try SMILES.parse("C/C=C/C"), c = try SMILES.parse("C/C=C\\C")
            try expect(t.stereo.doubleBonds.count == 1 && !t.stereo.doubleBonds[0].cis, "trans")
            try expect(c.stereo.doubleBonds.count == 1 && c.stereo.doubleBonds[0].cis, "cis")
            // @TH1 / @TH2 read as @ / @@; without hydrogens no spec
            let th = try SMILES.parse("N[C@TH2H](C)C(=O)O")
            try expect(th.stereo.tetrahedral.first?.anticlockwise == false, "@TH2 = @@")
            try expect(try SMILES.parse("N[C@@H](C)C(=O)O", addHydrogens: false).stereo.isEmpty)
            // parity under neighbour permutations
            let s = TetraStereo(center: 0, neighbors: [1, 2, 3, 4], anticlockwise: true)
            try expect(s.parity(for: [2, 1, 3, 4]) == false && s.parity(for: [2, 3, 1, 4]) == true && s.parity(for: [1, 2, 3, 5]) == nil)
        },
        Check("stereo.3D builds keep the configuration") {
            let out = ProcessInfo.processInfo.environment["STEREO_OUT"]
            for (name, smi) in stereoSamples + [("testosterone", stereoSteroid)] {
                let parsed = try SMILES.parse(smi)
                let m = try SMILES3D.build(smi)
                let v = Stereo.violations(m, parsed.stereo)
                try expect(v.tetra.isEmpty && v.doubleBonds.isEmpty, "\(name): \(v.tetra.count) centres \(v.tetra.map(\.center)), \(v.doubleBonds.count) double bonds wrong")
                let written = SMILES.write(m)
                if let out {
                    try MDLMolFormat.write(m).write(toFile: out + "/\(name).mol", atomically: true, encoding: .utf8)
                    try (smi + "\t" + written + "\n").write(toFile: out + "/\(name).smi", atomically: true, encoding: .utf8)
                    let d = try Depictor.depict(smiles: smi)
                    try d.molfile2D().write(toFile: out + "/\(name).2d.mol", atomically: true, encoding: .utf8)
                    try StructureDrawing(d).svg().write(toFile: out + "/\(name).svg", atomically: true, encoding: .utf8)
                    try Depictor.depict(m).molfile2D().write(toFile: out + "/\(name).3d2d.mol", atomically: true, encoding: .utf8)
                }
            }
        },
        Check("stereo.round trip: SMILES -> 3D -> SMILES -> 3D keeps R/S and E/Z") {
            for (name, smi) in stereoSamples + [("testosterone", stereoSteroid)] {
                let parsed = try SMILES.parse(smi)
                let m = try SMILES3D.build(smi)
                let written = SMILES.write(m)
                let again = try SMILES.parse(written)
                // unspecified centres (glucose's anomeric carbon) get the configuration the build happened to have
                // written marks on bonds that carry no geometry (two equal phenyls) are dropped
                let realDB = Set(Stereo.candidateDoubleBonds(parsed.molecule).map { [$0.a, $0.b].sorted() })
                let wantDB = parsed.stereo.doubleBonds.filter { realDB.contains([$0.a, $0.b].sorted()) }.count
                try expect(again.stereo.tetrahedral.count >= parsed.stereo.tetrahedral.count
                           && again.stereo.doubleBonds.count >= wantDB,
                           "\(name): \(smi) -> \(written) (\(again.stereo.tetrahedral.count)/\(again.stereo.doubleBonds.count) elements)")
                // the written SMILES describes the same configuration as the 3D structure
                let v = Stereo.violations(m, again.stereo)
                try expect(v.tetra.isEmpty && v.doubleBonds.isEmpty, "\(name): \(written) disagrees with the 3D build")
                // canonical SMILES: from the parsed spec (flat) and from the 3D build agree
                if again.stereo.tetrahedral.count == parsed.stereo.tetrahedral.count {
                    let c1 = SMILES.canonical(parsed.molecule, spec: parsed.stereo), c2 = SMILES.canonical(m)
                    try expect(c1 == c2, "\(name): canonical \(c1) vs \(c2)")
                }
            }
        },
        Check("stereo.enantiomers and E/Z isomers differ") {
            let l = SMILES.canonical(try SMILES3D.build("N[C@@H](C)C(=O)O")), d = SMILES.canonical(try SMILES3D.build("N[C@H](C)C(=O)O"))
            try expect(l != d && l.contains("@") && d.contains("@"), "\(l) vs \(d)")
            let e = SMILES.canonical(try SMILES3D.build("C/C=C/C")), z = SMILES.canonical(try SMILES3D.build("C/C=C\\C"))
            try expect(e != z && (e.contains("/") || e.contains("\\")), "\(e) vs \(z)")
            // E-2-butene: CH3 groups anti (dihedral near 180)
            let m = try SMILES3D.build("C/C=C/C")
            try expect(abs(m.dihedral(0, 1, 2, 3)) > 150, "dihedral \(m.dihedral(0, 1, 2, 3))")
            // stereo off and flat input: no marks
            try expect(!SMILES.write(try SMILES3D.build("N[C@@H](C)C(=O)O"), stereo: false).contains("@"))
            try expect(!SMILES.write(try SMILES.parse("N[C@@H](C)C(=O)O").molecule).contains("@"))
        },
        Check("stereo.mirror image flips @ and @@") {
            let m = try SMILES3D.build("N[C@@H](C)C(=O)O")
            var mirror = m
            for i in mirror.atoms.indices { mirror.atoms[i].position.x *= -1 }
            let w1 = SMILES.write(m), w2 = SMILES.write(mirror)
            try expect(w1.contains("@") && w2.contains("@") && w1 != w2, "\(w1) vs \(w2)")
        },
        Check("stereo.wedges in the 2D drawing and exports") {
            let d = try Depictor.depict(smiles: "N[C@@H](C)C(=O)O")
            try expect(d.wedges.count == 1, "\(d.wedges.count) wedges")
            let svg = StructureDrawing(d).svg()
            try expect(svg.contains("<polygon") || svg.components(separatedBy: "<line").count > 8, "SVG wedge")
            let mol = d.molfile2D()
            try expect(mol.contains("  1  0  0  0\n") || mol.contains("  6  0  0  0\n"), "molfile stereo field")
            try expect(d.cdxml().contains("Display=\"Wedge"), "CDXML wedge")
            // the 3D build of the enantiomers draws the same bond with opposite wedges
            let l = Depictor.depict(try SMILES3D.build("N[C@@H](C)C(=O)O")), r = Depictor.depict(try SMILES3D.build("N[C@H](C)C(=O)O"))
            try expect(l.wedges.count == 1 && r.wedges.count == 1)
            if let (k, w) = l.wedges.first, let w2 = r.wedges[k] { try expect(w.kind != w2.kind, "same wedge for both enantiomers") }
            // the steroid: one wedge per drawn centre
            let s = try Depictor.depict(smiles: stereoSteroid)
            try expect(s.wedges.count == 6, "steroid wedges \(s.wedges.count)")
            // a drawn E double bond stays E (the depictor mirrors one side when needed)
            for smi in ["C/C=C/C", "C/C=C\\C", "CC/C(=C(\\c1ccccc1)c1ccccc1)c1ccccc1"] {
                let p = try SMILES.parse(smi)
                let dd = Depictor.depict(p.molecule, formalCharges: p.formalCharges, stereo: p.stereo)
                try expect(drawnWrong(dd, p.stereo).isEmpty, "\(smi): drawn geometry")
            }
        },
        Check("stereo.polyenes keep every double bond") {
            // A single bond between two double bonds carries one mark for both, so the marks have to be worked out together.
            let samples: [(String, String)] = [
                ("retinal", "CC1=C(C(CCC1)(C)C)/C=C/C(=C/C=C/C(=C/C=O)/C)/C"),
                ("beta-carotene", "CC1=C(C(CCC1)(C)C)/C=C/C(=C/C=C/C(=C/C=C/C=C(\\C)/C=C/C=C(\\C)/C=C/C2=C(CCCC2(C)C)C)/C)/C"),
                ("sorbic acid", "C/C=C/C=C/C(=O)O"), ("branched triene", "C/C=C/C(=C/C)/C=C/C"), ("dienone", "C/C=C/C(=O)/C=C\\C"),
                ("divinyl sulfone", "C/C=C/S(=O)(=O)/C=C/C"), ("Z,Z-diene in a ring", "C1C/C=C\\CC/C=C\\1"),
                ("E,Z-diene in a ring", "C1CC/C=C/CCC/C=C\\1"), ("humulene", "C/C/1=C\\CC(/C=C/C/C(=C/CC1)/C)(C)C"),
            ]
            for (name, smi) in samples {
                let p = try SMILES.parse(smi), m = try SMILES3D.build(smi)
                try expect(Stereo.violations(m, p.stereo).doubleBonds.isEmpty, "\(name): built with other double bonds")
                let real = Set(Stereo.candidateDoubleBonds(p.molecule).map { [$0.a, $0.b].sorted() })   // (two equal arms: neither cis nor trans)
                let want = p.stereo.doubleBonds.filter { real.contains([$0.a, $0.b].sorted()) }.count
                let (s, order) = SMILES.writeOrdered(m)
                let back = try SMILES.parse(s)
                try expect(s.first { $0 == "/" || $0 == "\\" } == "/", "\(name): the first mark in \(s)")
                try expect(want > 1 && back.stereo.doubleBonds.count >= want, "\(name): \(back.stereo.doubleBonds.count) of \(want) double bonds in \(s)")
                for db in back.stereo.doubleBonds {
                    try expect(Stereo.isCis(m, order[db.refA], order[db.a], order[db.b], order[db.refB]) == db.cis, "\(name): \(db.a)=\(db.b) wrong in \(s)")
                }
                let c1 = SMILES.canonical(p.molecule, spec: p.stereo), c2 = SMILES.canonical(m)
                try expect(c1 == c2, "\(name): canonical \(c1) vs \(c2)")
            }
        },
        Check("stereo.double bonds in large rings") {
            // The ring is closed at the double bond in the canonical SMILES, which has its mark at the second digit then.
            for (smi, cis) in [("C1CCC/C=C\\CC1", true), ("C1CCC/C=C/CC1", false), ("C1CCCC/C=C/CCC1", false), ("C1CCCCC/C=C\\CCCC1", true),
                               ("C1CCCCCCC/C=C\\CCCCC1", true), ("O=C1CCCCCCC/C=C\\CCCCCCC1", true), ("O=C1CCCCCCC/C=C/CCCCCCC1", false)] {
                let p = try SMILES.parse(smi)
                guard let db = p.stereo.doubleBonds.first else { throw CheckFailure(description: "\(smi): no cis or trans read") }
                let built = try SMILES3D.build(smi), drawn = try Depictor.depict(smiles: smi).flatMolecule()
                try expect(db.cis == cis && Stereo.isCis(built, db.refA, db.a, db.b, db.refB) == cis, "\(smi): built the other way round")
                try expect(Stereo.perceive(drawn).doubleBonds.map(\.cis) == [cis], "\(smi): drawn the other way round")
                // … and not forced into it: angles and bonds as in any alkene.
                let ends = built.adjacency(), angles = [(db.a, db.b), (db.b, db.a)].flatMap { x, y in ends[x].filter { $0 != y }.map { built.angle($0, x, y) } }
                let built3D = built.bonds.map { built.distance($0.a, $0.b) }
                try expect(angles.allSatisfy { (110...130).contains($0) } && built3D.allSatisfy { (1.05...1.6).contains($0) }, "\(smi): angles \(angles), bonds \(built3D)")
                let lengths = drawn.bonds.map { simd_distance(drawn.atoms[$0.a].position, drawn.atoms[$0.b].position) }
                try expect(lengths.allSatisfy { abs($0 - 1.45) < 0.01 }, "\(smi): bonds as drawn \(lengths)")
                let c = SMILES.canonical(p.molecule, spec: p.stereo)
                try expect(c == SMILES.canonical(built), "\(smi): \(c), built \(SMILES.canonical(built))")
                let back = try SMILES.parse(c)
                try expect(back.stereo.doubleBonds.count == 1 && SMILES.canonical(back.molecule, spec: back.stereo) == c, "\(smi): \(c) read again")
            }
            // Several in one ring: each is drawn as written, and no two atoms come to lie on top of each other.
            for smi in ["C1=C/C=C/CCCCCC/1", "C1=C/CC\\C=C/CC/1", "C/C/1=C\\CC(/C=C/C/C(=C/CC1)/C)(C)C"] {
                let p = try SMILES.parse(smi), d = Depictor.depict(p.molecule, formalCharges: p.formalCharges, stereo: p.stereo)
                let wrong = drawnWrong(d, p.stereo), near = d.points.indices.flatMap { i in d.points[..<i].map { simd_distance($0, d.points[i]) } }.min() ?? 0
                try expect(p.stereo.doubleBonds.count > 1 && wrong.isEmpty, "\(smi): \(wrong.map { "\($0.a)=\($0.b)" }) drawn the other way round")
                try expect(near > 0.4, "\(smi): two atoms \(near) bond lengths apart")
            }
            // As other programs write them: the first is trans, the second cis.
            try expect(try SMILES.parse("C1=C/CCCCCC/1").stereo.doubleBonds.map(\.cis) == [false] && SMILES.parse("C1=C\\CCCCCC/1").stereo.doubleBonds.map(\.cis) == [true])
            try expect(SMILES.canonical(try SMILES3D.build("C1CCC/C=C/CC1")) == "C1=C/CCCCCC/1")
        },
        Check("stereo.equal molecules have equal canonical SMILES") {
            func canonical(_ s: String) throws -> String { let p = try SMILES.parse(s); return SMILES.canonical(p.molecule, spec: p.stereo) }
            // Symmetric but for the configuration, written from either end: a cyclic and a linear polyene, meso-tartaric acid.
            for (a, b) in [("C1=C/CC/C=C\\CC/1", "C1=C/CC/C=C/CC\\1"), ("C/C=C/C=C/C=C\\C=C/C", "C/C=C\\C=C/C=C/C=C/C"),
                           ("OC(=O)[C@H](O)[C@H](O)C(=O)O", "OC(=O)[C@@H](O)[C@@H](O)C(=O)O")] {
                let x = try canonical(a), y = try canonical(b)
                try expect(x == y && (try canonical(x)) == x, "\(a): \(x), \(b): \(y)")
            }
            try expect(try canonical("OC(=O)[C@H](O)[C@@H](O)C(=O)O") != canonical("OC(=O)[C@@H](O)[C@H](O)C(=O)O"), "the two active tartaric acids")
            // The middle double bond has marks on both sides that belong to its neighbours. With two equal arms it is neither cis nor
            // trans, in the ring it can only be cis: read from a 3D structure it is written as from the SMILES, in any order of the atoms.
            var seed: UInt64 = 7
            for smi in ["C/C=C/C(/C=C/C)=C/C=C/C", "C/C=C/C1=C(/C=C/C)CCCC1", "C/C=C\\C1=C(/C=C/C)CC1"] {
                let want = try canonical(smi), built = try SMILES3D.build(smi)
                for _ in 0..<8 {
                    let c = SMILES.canonical(shuffled(built, &seed))
                    try expect(c == want, "\(smi): \(c) from the 3D structure, \(want) from the SMILES")
                }
            }
        },
        Check("stereo.centres between equal substituents") {
            // Told apart by their own configuration (xylitol's middle carbon) or by another atom of the ring (1,4-dimethylcyclohexane):
            // every way to mark the atoms with a "?" has to give one of the known number of stereoisomers.
            func canonical(_ s: String) throws -> String { let p = try SMILES.parse(s); return SMILES.canonical(p.molecule, spec: p.stereo) }
            for (name, smi, isomers) in [("tartaric acid", "OC(=O)[C?H](O)[C?H](O)C(=O)O", 3), ("pentane-1,2,3,4,5-pentol", "OC[C?H](O)[C?H](O)[C?H](O)CO", 4),
                                         ("1,2-dimethylcyclohexane", "C[C?H]1CCCC[C?H]1C", 3), ("1,4-dimethylcyclohexane", "C[C?H]1CC[C?H](C)CC1", 2),
                                         ("1,3,5-trimethylcyclohexane", "C[C?H]1C[C?H](C)C[C?H](C)C1", 2), ("1,2,3-trimethylcyclopropane", "C[C?H]1[C?H](C)[C?H]1C", 2),
                                         ("cyclobutane-1,2,3,4-tetrol", "O[C?H]1[C?H](O)[C?H](O)[C?H]1O", 4), ("decalin", "C1CC[C?H]2CCCC[C?H]2C1", 2),
                                         ("perhydroanthracene", "C1CC[C?H]2C[C?H]3CCCC[C?H]3C[C?H]2C1", 7),
                                         ("inositol", "O[C?H]1[C?H](O)[C?H](O)[C?H](O)[C?H](O)[C?H]1O", 9)] {
                let parts = smi.components(separatedBy: "?"), n = parts.count - 1
                var found = Set<String>()
                for k in 0..<(1 << n) {
                    let c = try canonical(parts.indices.map { $0 < n ? parts[$0] + (k >> $0 & 1 == 0 ? "@" : "@@") : parts[$0] }.joined())
                    let again = try canonical(c)
                    try expect(again == c, "\(name): \(c) read again gives \(again)")
                    found.insert(c)
                }
                try expect(found.count == isomers, "\(name): \(found.count) stereoisomers instead of \(isomers): \(found.sorted())")
            }
            // Read from a 3D structure, whatever the order of its atoms.
            var seed: UInt64 = 7
            for (name, smi, marks) in [("xylitol", "OC[C@H](O)[C@@H](O)[C@H](O)CO", 3), ("ribitol", "OC[C@H](O)[C@H](O)[C@H](O)CO", 3),
                                       ("arabinitol", "OC[C@H](O)[C@H](O)[C@@H](O)CO", 2), ("cis-1,4-dimethylcyclohexane", "C[C@H]1CC[C@@H](C)CC1", 2),
                                       ("trans-1,4-dimethylcyclohexane", "C[C@H]1CC[C@H](C)CC1", 2), ("cis-decalin", "C1CC[C@H]2CCCC[C@H]2C1", 2), ("trans-decalin", "C1CC[C@H]2CCCC[C@@H]2C1", 2),
                                       ("tropine", "CN1[C@H]2CC[C@@H]1C[C@@H](O)C2", 3), ("pseudotropine", "CN1[C@H]2CC[C@@H]1C[C@H](O)C2", 3)] {
                let want = try canonical(smi), built = try SMILES3D.build(smi)
                let centres = want.replacingOccurrences(of: "@@", with: "@").filter { $0 == "@" }.count
                try expect(centres == marks, "\(name): \(centres) centres in \(want)")
                for _ in 0..<4 {
                    let c = SMILES.canonical(shuffled(built, &seed))
                    try expect(c == want, "\(name): \(c) from the 3D structure, \(want) from \(smi)")
                }
            }
            // No marks where turning the atom over gives the same molecule, or one that the rings don't allow.
            for smi in ["CC(C)O", "CC1CCC(C)(C)CC1", "CC1CCC(=O)CC1", "CC1CC1", "C1CCCCC1C1CCCCC1", "C1CC2CCC1C2", "CC1C2CCC1CC2", "C1C2CC3CC1CC(C2)C3", "CC1CCC2(CC1)CCC(C)CC2"] {
                let c = SMILES.canonical(try SMILES3D.build(smi))
                try expect(!c.contains("@"), "\(smi): \(c)")
            }
            try expect(try canonical("C[C@H]1CCC(C)CC1") == "CC1CCC(C)CC1", "one mark says nothing here")
        },
        Check("stereo.atoms in one line are neither cis nor trans") {
            let p = try SMILES.parse("C/C=C\\C")
            var m = try SMILES3D.build("C/C=C\\C")
            try expect(Stereo.violations(m, p.stereo).doubleBonds.isEmpty, "as built")
            m.atoms[0].position = 2 * m.atoms[1].position - m.atoms[2].position
            try expect(Stereo.violations(m, p.stereo).doubleBonds.count == 1, "a methyl group on the axis of the double bond")
        },
        Check("stereo.flat structures are cis or trans as drawn") {
            for (smi, cis) in [("C/C=C/CC", false), ("C/C=C\\CC", true)] {
                let flat = try Depictor.depict(smiles: smi).flatMolecule()
                let spec = Stereo.perceive(flat)
                try expect(spec.tetrahedral.isEmpty && spec.doubleBonds.map(\.cis) == [cis], "\(smi): \(spec)")
                // … and stay so when they are drawn again or written.
                try expect(Stereo.perceive(Depictor.depict(flat).flatMolecule()).doubleBonds.map(\.cis) == [cis], "\(smi) drawn again")
                try expect(try SMILES.parse(SMILES.write(flat)).stereo.doubleBonds.map(\.cis) == [cis], "\(smi) -> \(SMILES.write(flat))")
            }
            // Where the positions say nothing there are no marks: an allene, atoms never placed, all in one spot.
            func marked(_ m: Molecule) -> Bool { SMILES.write(m).contains { $0 == "/" || $0 == "\\" } }
            var spot = try SMILES3D.build("C/C=C/C")
            try expect(marked(spot), "2-butene has marks")
            for i in spot.atoms.indices { spot.atoms[i].position = .zero }
            try expect(!marked(spot), "atoms in one spot: \(SMILES.write(spot))")
            let allene = try SMILES3D.build("CC=C=CC")
            try expect(!marked(allene), "allene: \(SMILES.write(allene))")
        },
        Check("stereo.odd input") {
            // Marks around a ring's double bond belong to its neighbours: cyclohexene has no cis or trans.
            try expect(try SMILES.parse("C/C1=C(/C)CCCC1").stereo.doubleBonds.isEmpty, "marks at a ring double bond")
            // Two rings closed with the same atom leave a centre with three neighbours.
            let m = try SMILES3D.build("C[C@]12OC12")
            try expect(m.atoms.allSatisfy { $0.position.x.isFinite && $0.position.y.isFinite && $0.position.z.isFinite }, "positions")
        },
        Check("stereo.read RDKit structures") {
            guard let dir = ProcessInfo.processInfo.environment["STEREO_IN"] else { return }
            for f in try FileManager.default.contentsOfDirectory(atPath: dir) where f.hasSuffix(".mol") {
                let rec = try MDLMolFormat.read(url: URL(fileURLWithPath: dir + "/" + f))
                guard let m = rec.first?.molecule else { continue }
                try (SMILES.write(m) + "\n").write(toFile: dir + "/" + f.replacingOccurrences(of: ".mol", with: ".ours.smi"), atomically: true, encoding: .utf8)
            }
        },
    ]
}
