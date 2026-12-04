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
                for db in p.stereo.doubleBonds {
                    guard let a = dd.sourceIndex.firstIndex(of: db.a), let b = dd.sourceIndex.firstIndex(of: db.b),
                          let ra = dd.sourceIndex.firstIndex(of: db.refA), let rb = dd.sourceIndex.firstIndex(of: db.refB) else { continue }
                    let e = dd.points[b] - dd.points[a]
                    func side(_ q: Vec2) -> Double { let v = q - dd.points[a]; return e.x * v.y - e.y * v.x }
                    try expect((side(dd.points[ra]) * side(dd.points[rb]) > 0) == db.cis, "\(smi): drawn geometry")
                }
            }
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
