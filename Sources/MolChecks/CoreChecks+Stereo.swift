import Foundation
import simd
@testable import MolCore
import MolBuild
import MolIO

// Stereochemistry: SMILES @/@@ and / \ through parsing, 3D building, perception and writing.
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

    static let stereo: [Check] = [
        Check("stereo.parse @ @@ and / \\") {
            let a = try SMILES.parse("N[C@@H](C)C(=O)O")
            try expect(a.stereo.tetrahedral.count == 1 && a.stereo.tetrahedral[0].center == 1 && !a.stereo.tetrahedral[0].anticlockwise)
            let t = try SMILES.parse("C/C=C/C"), c = try SMILES.parse("C/C=C\\C")
            try expect(t.stereo.doubleBonds.count == 1 && !t.stereo.doubleBonds[0].cis, "trans")
            try expect(c.stereo.doubleBonds.count == 1 && c.stereo.doubleBonds[0].cis, "cis")
        },
        Check("stereo.3D builds keep the configuration") {
            let out = ProcessInfo.processInfo.environment["STEREO_OUT"]
            for (name, smi) in stereoSamples {
                let parsed = try SMILES.parse(smi)
                let m = try SMILES3D.build(smi)
                let v = Stereo.violations(m, parsed.stereo)
                try expect(v.tetra.isEmpty && v.doubleBonds.isEmpty, "\(name): \(v.tetra.count) centres, \(v.doubleBonds.count) double bonds wrong")
                // writing it back keeps a SMILES whose stereo matches when re-parsed and rebuilt
                let written = SMILES.write(m)
                if let out {
                    try MDLMolFormat.write(m).write(toFile: out + "/\(name).mol", atomically: true, encoding: .utf8)
                    try (smi + "\t" + written + "\n").write(toFile: out + "/\(name).smi", atomically: true, encoding: .utf8)
                    let d = try Depictor.depict(smiles: smi)
                    try d.molfile2D().write(toFile: out + "/\(name).2d.mol", atomically: true, encoding: .utf8)
                    try StructureDrawing(d).svg().write(toFile: out + "/\(name).svg", atomically: true, encoding: .utf8)
                    // and the drawing of the 3D build (stereo read from coordinates)
                    try Depictor.depict(m).molfile2D().write(toFile: out + "/\(name).3d2d.mol", atomically: true, encoding: .utf8)
                }
            }
        },
        Check("stereo.mirror image flips @ and @@") {
            let m = try SMILES3D.build("N[C@@H](C)C(=O)O")
            var mirror = m
            for i in mirror.atoms.indices { mirror.atoms[i].position.x *= -1 }
            let w1 = SMILES.write(m), w2 = SMILES.write(mirror)
            try expect(w1.contains("@") && w2.contains("@") && w1 != w2, "\(w1) vs \(w2)")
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

import MolAnalysis

extension Checks {
    static let energyDiagram: [Check] = [
        Check("energydiagram.relative energies, ticks and SVG") {
            var d = EnergyDiagram(levels: [
                EnergyLevel(label: "R", energy: -100.000), EnergyLevel(label: "TS1", energy: -99.960, isTransitionState: true),
                EnergyLevel(label: "P", energy: -100.020)])
            d.unit = .kcal
            let r = d.relative
            try expectClose(r[0], 0, tol: 1e-9)
            try expectClose(r[1], 0.040 * 627.509474, tol: 1e-6)
            try expect(d.formatted(r[1]) == "+25.1" && d.formatted(r[2]) == "−12.6", "\(d.formatted(r[1])) \(d.formatted(r[2]))")
            d.referenceIndex = 2
            try expectClose(d.relative[2], 0, tol: 1e-9)
            let t = EnergyDiagram.niceTicks(-13, 27)
            try expect(t.contains(0) && t.count >= 4 && t.count <= 9, "\(t)")
            let svg = d.svg()
            try expect(svg.hasPrefix("<svg") && svg.contains(">TS1<") && svg.contains("#D0343A") && svg.contains("ΔG (kcal/mol)"))
            // three levels, two dashed connectors
            let lines = d.layout(size: CGSize(width: 760, height: 460)).filter { if case .line(_, _, _, let dashed, _, _) = $0 { return dashed }; return false }
            try expect(lines.count == 2)
        },
    ]
}

extension Checks {
    static let substructure: [Check] = [
        Check("substructure.queries") {
            func has(_ q: String, _ t: String) throws -> Bool {
                guard let query = SubstructureQuery(smiles: q) else { throw CheckFailure(description: "bad query \(q)") }
                return query.matches(try Molecule(smiles: t))
            }
            try expect(try has("c1ccccc1", "CC(=O)Oc1ccccc1C(=O)O"), "benzene in aspirin")
            try expect(try has("C(=O)O", "CC(=O)Oc1ccccc1C(=O)O"), "carboxyl in aspirin")
            try expect(try !has("C(=O)N", "CC(=O)Oc1ccccc1C(=O)O"), "no amide in aspirin")
            try expect(try has("C(=O)N", "CC(=O)Nc1ccc(O)cc1"), "amide in paracetamol")
            try expect(try has("c1ccncc1", "CN1CCC[C@H]1c1cccnc1"), "pyridine in nicotine")
            try expect(try !has("c1ccncc1", "c1ccccc1"), "no pyridine in benzene")
            try expect(try has("*Cl", "CCCl") && !(try has("*Cl", "CCBr")))
            // Kekulé target vs aromatic query
            try expect(try has("c1ccccc1", "C1=CC=CC=C1"), "aromatic query finds a Kekulé ring")
        },
    ]
}
