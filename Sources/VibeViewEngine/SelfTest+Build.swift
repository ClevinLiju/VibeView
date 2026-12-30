import Foundation
import MolCore

// `--selftest` checks for structure.build (complexes, peptides, DNA, solvent), its console commands, residue tags through edits, undo,
// copies, sessions and PDB files, layers aligned by sequence, and protein.ramachandran. The builders' geometry: MolChecks BuildChecks+….

extension SelfTest {
    static func runBuild(call: Call, check: Report, err: (JSON) -> String) async {
        func build(_ p: JSON) async -> JSON { await call("structure.build", p) }
        let options = await call("structure.buildOptions", [:])["result"]
        check("build: options", options?["ligands"]?.arrayValue?.count ?? 0 > 20 && options?["solvents"]?.arrayValue?.count == 12 && options?["shapes"]?.arrayValue?.count == 5, "")

        // Complexes: Werner's [CoCl2(NH3)4]+ has two isomers, [Co(en)3]3+ is chiral.
        let werner = await build(["kind": "complex", "geometry": "octahedral", "metal": "Co3+", "ligands": ["Cl", "Cl", "NH3", "NH3", "NH3", "NH3"], "target": "new"])
        let doc = werner["result"]?["summary"]?["docId"] ?? .null
        check("build: complex", werner["result"]?["charge"]?.intValue == 1 && werner["result"]?["isomers"]?.arrayValue?.count == 2 && werner["result"]?["atomCount"]?.intValue == 19, err(werner))
        let en = await build(["kind": "complex", "geometry": "octahedral", "metal": "Co3+", "ligands": ["en", "en", "en"]])
        check("build: tris-chelate", en["result"]?["isomers"]?.arrayValue?.count == 2 && en["result"]?["charge"]?.intValue == 3 && en["result"]?["summary"] == nil, err(en))
        for (p, word) in [(["kind": "complex", "geometry": "octahedral", "metal": "Co3+", "ligands": ["Cl"]] as JSON, "sites"), (["kind": "complex", "geometry": "octahedral", "metal": "C4+", "ligands": ["Cl"]], "metal"),
                          (["kind": "complex", "geometry": "cube", "metal": "Co3+", "ligands": []], "geometry"), (["kind": "dna", "sequence": "ACGU"], "RNA"), (["kind": "peptide", "sequence": "A", "shape": "x"], "shape"),
                          (["kind": "solvent", "docId": doc, "solvent": "tar"], "Unknown solvent"), (["kind": "solvent", "docId": doc, "edge": 500], "limit")] {
            let r = await build(p)
            check("build: refused (\(word))", r["error"]?["message"]?.stringValue?.contains(word) == true, err(r))
        }

        // A peptide: its residues reach the cartoon, the sequence viewer and the plot; helix residues are at the angles asked for.
        let pep = await build(["kind": "peptide", "sequence": "MKTAYIAKQRGPSW", "target": "new"])
        let id = pep["result"]?["summary"]?["docId"] ?? .null
        func letters(_ d: JSON) async -> [String] { await call("protein.sequence", ["docId": d])["result"]?["chains"]?.arrayValue?.compactMap { $0["letters"]?.stringValue } ?? [] }
        check("build: peptide's sequence", await letters(id) == ["MKTAYIAKQRGPSW"], err(pep))
        let ss = await call("analysis.secondaryStructure", ["docId": id])
        check("build: helix seen by DSSP", ss["result"]?["ss"]?.stringValue?.contains("HHHHHHH") == true, ss["result"]?["ss"]?.stringValue ?? err(ss))
        let rama = await call("protein.ramachandran", ["docId": id])["result"], rs = rama?["residues"]?.arrayValue ?? []
        check("ramachandran: a right-handed α-helix is at −57, −47", rs.count == 12 && rs.allSatisfy { r in
            abs((r["phi"]?.doubleValue ?? 0) + 57) < 0.1 && abs((r["psi"]?.doubleValue ?? 0) + 47) < 0.1 && r["level"]?.intValue ?? 0 > 0 }, "\(rs.first?.serialized() ?? "none")")
        let turn = await build(["kind": "peptide", "sequence": "AAPAA", "shape": "beta", "target": "new"])
        let tr = await call("protein.ramachandran", ["docId": turn["result"]?["summary"]?["docId"] ?? .null])["result"]?["residues"]?.arrayValue ?? []
        check("ramachandran: classes", rs.map { $0["kind"]?.stringValue ?? "" }.suffix(4) == ["general", "glycine", "proline", "general"]
              && tr.map { $0["kind"]?.stringValue ?? "" } == ["preProline", "proline", "general"], tr.map { $0["kind"]?.stringValue ?? "" }.joined(separator: " "))
        let mirror = await build(["kind": "peptide", "sequence": "AAFAA", "mirrored": true, "target": "new"]), mid = mirror["result"]?["summary"]?["docId"] ?? .null
        let mr = await call("protein.ramachandran", ["docId": mid])["result"]?["residues"]?.arrayValue ?? []
        check("ramachandran: D-amino acids are judged by the mirror image", mr.count == 3 && mr.allSatisfy { ($0["phi"]?.doubleValue ?? 0) > 50 && $0["mirrored"]?.boolValue == true && $0["level"]?.intValue ?? 0 > 0 }, err(mirror))
        check("build: D-peptide's letters", await letters(mid) == ["AAFAA"], "")
        // A chain break: the residues on both sides have only one angle.
        let gap = backbonePDB(residues: 10, phi: -57, psi: -47).split(separator: "\n").filter { !($0.hasPrefix("ATOM") && Int($0.dropFirst(22).prefix(4).trimmingCharacters(in: .whitespaces)) == 5) }.joined(separator: "\n")
        let broken = await call("doc.openText", ["text": .string(gap), "fileName": "gap.pdb"])
        let gapped = await call("protein.ramachandran", ["docId": broken["result"]?["docId"] ?? .null])["result"]?["residues"]?.arrayValue ?? []
        check("ramachandran: chain breaks and ends are left out", gapped.count == 5, "\(gapped.map { $0["seq"]?.intValue ?? -1 })")

        // Tags live on through an edit, undo, a copy, a session and a PDB file.
        let n = pep["result"]?["atomCount"]?.intValue ?? 0
        _ = await call("edit.apply", ["docId": id, "op": ["type": "deleteAtoms", "atoms": [0]]])
        _ = await call("doc.undo", ["docId": id])
        let snap = await call("doc.molecule", ["docId": id])["result"] ?? .null
        let again = await call("layer.add", ["docId": id, "molecule": snap])
        let tagged = again["result"]?["layer"]?["molecule"]?["atoms"]?.arrayValue ?? []
        check("residue tags: undo and layers", tagged.count == n && tagged.allSatisfy { $0["residue"]?.arrayValue?.count == 3 }, "\(tagged.first?.serialized() ?? err(again))")
        let session = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-selftest-build-\(ProcessInfo.processInfo.processIdentifier).vibeview")
        defer { try? FileManager.default.removeItem(at: session) }
        _ = await call("session.save", ["path": .string(session.path), "docs": [id], "views": [:]])
        let loaded = await call("session.load", ["path": .string(session.path)])
        check("residue tags: sessions", await letters(loaded["result"]?["docs"]?.arrayValue?.first?["docId"] ?? .null) == ["MKTAYIAKQRGPSW"], err(loaded))
        let pdb = await call("doc.export", ["docId": id, "format": "pdb"])["result"]?["text"]?.stringValue ?? ""
        check("residue tags: PDB", pdb.contains(" CA  MET A   1 "), String(pdb.prefix(90)))

        // Layers by sequence: a part of the peptide, moved, falls back onto it.
        let part = await build(["kind": "peptide", "sequence": "AYIAKQRG", "target": "new"])
        let pm = await call("doc.molecule", ["docId": part["result"]?["summary"]?["docId"] ?? .null])["result"] ?? .null
        let added = await call("layer.add", ["docId": id, "molecule": pm, "align": true, "atoms": "protein"])
        let fit = added["result"]?["layer"]?["fit"]
        check("layers: aligned by sequence", fit?["method"]?.stringValue == "sequence" && fit?["matched"]?.intValue == 8 && fit?["rmsd"]?.doubleValue ?? 1 < 0.01 && fit?["identity"]?.doubleValue == 100, fit?.serialized() ?? err(added))
        let chain = await call("layer.align", ["docId": id, "layerId": added["result"]?["layer"]?["layerId"] ?? .null, "atoms": "protein", "chain": "Q"])
        let odd = await call("layer.rmsd", ["docId": id, "molecule": ["atoms": [["z": 8, "pos": [0, 0, 0]]], "bonds": []], "atoms": "protein"])
        check("layers: no usable protein", chain["result"]?["layers"]?.arrayValue?.first?["problem"]?.stringValue?.contains("no protein chain Q") == true
              && odd["error"]?["message"]?.stringValue?.contains("no protein chain") == true, err(chain) + err(odd))

        // Console, each one undo step; the solute stays where it is.
        let w = await call("doc.openText", ["text": "1\nXe\nXe 1 2 3\n", "fileName": "xe.xyz"]), wid = w["result"]?["docId"] ?? .null
        func run(_ line: String) async -> (ok: Bool, text: String, summary: JSON?, molecule: JSON?) {
            let r = await call("command.execute", ["docId": wid, "line": .string(line)])["result"], first = r?["results"]?.arrayValue?.first
            return (first?["success"]?.boolValue == true, first?["messages"]?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined(separator: " ") ?? "", r?["summary"], r?["molecule"])
        }
        let wet = await run("solvate water padding=6 seed=3")
        let atoms = wet.molecule?["atoms"]?.arrayValue ?? []
        check("solvate: box around the structure", wet.ok && atoms.count > 100 && atoms.first?["pos"]?.arrayValue?.compactMap(\.doubleValue) == [1, 2, 3] && wet.molecule?["cell"]?.isNull == false
              && wet.text.contains("not an equilibrated"), wet.text)
        let undone = await call("doc.undo", ["docId": wid])
        check("solvate: one undo step", undone["result"]?["summary"]?["atomCount"]?.intValue == 1 && undone["result"]?["molecule"]?["cell"]?.isNull != false, err(undone))
        for (line, count) in [("complex octahedral Fe2+ CN*6", 13), ("build dna CG", 124), ("build peptide AG 310 D start=acetyl end=methylamide", 29)] {
            let r = await run(line)
            check("console: \(line)", r.ok && (r.summary?["atomCount"]?.intValue == count), "\(r.summary?["atomCount"]?.intValue ?? -1) \(r.text)")
        }
        for (line, word) in [("build rna ACGU", "RNA"), ("build dna ACU", "RNA"), ("complex octahedral Co3+", "ligands"), ("solvate", "usage"), ("solvate water edge=x", "number"), ("build peptide AG tall", "unknown option"), ("complex octahedral Co3+ Cl*99", "from 1 to 12")] {
            let r = await run(line)
            check("console refuses: \(line)", !r.ok && r.text.contains(word), r.text)
        }
        let safe = await call("command.execute", ["docId": wid, "line": "complex tetrahedral Zn2+ Cl*4", "agent": "safe"])
        check("console: agents may build", safe["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == true, err(safe))
    }
}
