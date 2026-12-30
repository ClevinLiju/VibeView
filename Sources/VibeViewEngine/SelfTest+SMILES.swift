import Foundation

// `--selftest` checks for offline SMILES → 3D, the 2D sketch editor's engine side, stereo in the 2D drawing and the
// console `smiles` / `draw` commands (Methods+SMILES.swift, MolCommand/SMILESCommand.swift).

extension SelfTest {
    static func runSMILES(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String) async {
        func canonical(_ smi: String) async -> String {
            (await call("structure.fromSMILES", ["smiles": .string(smi)]))["result"]?["smiles"]?.stringValue ?? "?"
        }
        // build only
        let ala = await call("structure.fromSMILES", ["smiles": "N[C@@H](C)C(=O)O"])
        let alaSmiles = ala["result"]?["smiles"]?.stringValue ?? ""
        check("structure.fromSMILES L-alanine", ala["result"]?["formula"]?.stringValue == "C3H7NO2"
              && ala["result"]?["atomCount"]?.intValue == 13 && alaSmiles.contains("@")
              && ala["result"]?["stereo"]?["centres"]?.intValue == 1 && ala["result"]?["target"]?.stringValue == "none",
              alaSmiles + err(ala))
        let dAla = await canonical("N[C@H](C)C(=O)O")
        check("structure.fromSMILES enantiomers differ", dAla.contains("@") && dAla != alaSmiles, "\(alaSmiles) vs \(dAla)")
        let bad = await call("structure.fromSMILES", ["smiles": "C1CC"])
        check("structure.fromSMILES invalid", bad["error"] != nil, err(bad))

        // new document
        let nd = await call("structure.fromSMILES", ["smiles": "C/C=C/C", "target": "new"])
        let ndId = nd["result"]?["summary"]?["docId"]?.stringValue ?? ""
        let ndMol = await call("doc.molecule", ["docId": .string(ndId)])
        check("structure.fromSMILES new document", !ndId.isEmpty && ndMol["result"]?["atoms"]?.arrayValue?.count == 12, err(nd) + err(ndMol))
        // replace (undoable) and layer
        let w = await call("doc.openText", ["text": .string(waterXYZ), "format": "xyz", "fileName": "water.xyz"])
        let wid = w["result"]?["docId"]?.stringValue ?? ""
        let rep = await call("structure.fromSMILES", ["smiles": "CCO", "target": "replace", "docId": .string(wid)])
        check("structure.fromSMILES replace", rep["result"]?["summary"]?["atomCount"]?.intValue == 9, err(rep))
        let undo = await call("doc.undo", ["docId": .string(wid)])
        check("structure.fromSMILES replace undoes", undo["result"]?["summary"]?["atomCount"]?.intValue == 3
              , err(undo))
        let lay = await call("structure.fromSMILES", ["smiles": "O", "target": "layer", "docId": .string(wid), "name": "water 2"])
        let list = await call("layer.list", ["docId": .string(wid)])
        check("structure.fromSMILES layer", lay["result"]?["layer"]?["layerId"]?.stringValue != nil
              && list["result"]?["layers"]?.arrayValue?.count == 1, err(lay) + err(list))

        // stereo in the 2D drawing of a 3D structure
        let dep = await call("drawing.depict", ["docId": .string(ndId)])
        let ala3D = await call("structure.fromSMILES", ["smiles": "N[C@@H](C)C(=O)O", "target": "new"])
        let alaId = ala3D["result"]?["summary"]?["docId"]?.stringValue ?? ""
        let alaDep = await call("drawing.depict", ["docId": .string(alaId)])
        let svg = alaDep["result"]?["svg"]?.stringValue ?? ""
        check("drawing.depict wedges from 3D", alaDep["result"]?["wedges"]?.arrayValue?.count == 1
              && (svg.contains("<polygon") || svg.contains("stroke-width"))
              && alaDep["result"]?["smiles"]?.stringValue?.contains("@") == true
              && (dep["result"]?["smiles"]?.stringValue?.contains("/") == true || dep["result"]?["smiles"]?.stringValue?.contains("\\") == true),
              (alaDep["result"]?["smiles"]?.stringValue ?? "") + " " + (dep["result"]?["smiles"]?.stringValue ?? "") + err(alaDep))
        let mol2d = await call("drawing.export", ["docId": .string(alaId), "format": "mol"])
        let molText = mol2d["result"]?["text"]?.stringValue ?? ""
        check("drawing.export molfile wedge", molText.contains("  1  0  0  0\n") || molText.contains("  6  0  0  0\n"), err(mol2d))
        let smiDep = await call("drawing.depict", ["smiles": "C[C@]12CC[C@H]3[C@H]([C@@H]1CC[C@@H]2O)CCC4=CC(=O)CC[C@]34C"])
        check("drawing.depict steroid wedges", smiDep["result"]?["wedges"]?.arrayValue?.count == 6
              && smiDep["result"]?["smiles"]?.stringValue?.contains("@") == true, err(smiDep))

        // sketch: alanine drawn with N upper left, COOH upper right, CH3 down on a wedge (toward the viewer)
        func alanineSketch(_ stereo: String) -> JSON {
            ["atoms": [["z": 7, "x": -0.866, "y": 0.5], ["z": 6, "x": 0, "y": 0], ["z": 6, "x": 0, "y": -1],
                       ["z": 6, "x": 0.866, "y": 0.5], ["z": 8, "x": 0.866, "y": 1.5], ["z": 8, "x": 1.732, "y": 0]],
             "bonds": [["a": 1, "b": 0, "order": 1], ["a": 1, "b": 2, "order": 1, "stereo": .string(stereo)],
                       ["a": 1, "b": 3, "order": 1], ["a": 3, "b": 4, "order": 2], ["a": 3, "b": 5, "order": 1]]]
        }
        // The 2D drawing's wedges read back (as the 2D editor loads them) give the same configuration: depiction
        // wedges and sketch interpretation agree, for centres in rings, fused systems and E/Z double bonds.
        for smi in ["N[C@@H](C)C(=O)O", "C[C@]12CC[C@H]3[C@H]([C@@H]1CC[C@@H]2O)CCC4=CC(=O)CC[C@]34C",
                    "CC(C)[C@@H]1CC[C@@H](C)C[C@H]1O", "OC[C@H]1O[C@@H](O)[C@H](O)[C@@H](O)[C@@H]1O", "CN1CCC[C@H]1c1cccnc1",
                    "CC/C(=C(\\c1ccccc1)c1ccccc1)c1ccccc1", "C/C=C/C=C\\C", "[C@@H](Cl)(F)Br", "OC[C@H](O)[C@@H](O)[C@H](O)CO",
                    "C[C@H]1CC[C@@H](C)CC1", "C1CC[C@H]2CCCC[C@@H]2C1", "O[C@H]1[C@H](O)[C@@H](O)[C@H](O)[C@H](O)[C@@H]1O"] {
            let r = (await call("drawing.depict", ["smiles": .string(smi)]))["result"] ?? .null
            let xs = r["atomX"]?.arrayValue?.compactMap(\.doubleValue) ?? [], ys = r["atomY"]?.arrayValue?.compactMap(\.doubleValue) ?? []
            let zs = r["atomZ"]?.arrayValue?.compactMap(\.intValue) ?? [], qs = r["atomCharge"]?.arrayValue?.compactMap(\.intValue) ?? []
            let ba = r["bondAtoms"]?.arrayValue?.compactMap(\.intValue) ?? [], bo = r["bondOrders"]?.arrayValue?.compactMap(\.intValue) ?? []
            var wedge: [Int: (Int, String)] = [:]
            for w in r["wedges"]?.arrayValue ?? [] {
                let v = w.arrayValue?.compactMap(\.intValue) ?? []
                if v.count == 3 { wedge[v[0]] = (v[1], v[2] == 1 ? "wedge" : "hash") }
            }
            let atoms: [JSON] = zs.indices.map { ["z": .number(Double(zs[$0])), "x": .number(xs[$0] / 30), "y": .number(-ys[$0] / 30), "charge": .number(Double(qs[$0]))] }
            var bonds: [JSON] = []
            for k in 0..<(ba.count / 2) {
                var a = ba[2 * k], b = ba[2 * k + 1]
                var o: [String: JSON] = ["order": .number(Double(bo[k]))]
                if let (from, kind) = wedge[k] { if from == b { swap(&a, &b) }; o["stereo"] = .string(kind) }
                o["a"] = .number(Double(a)); o["b"] = .number(Double(b))
                bonds.append(.object(o))
            }
            let back = await call("structure.fromSketch", ["atoms": .array(atoms), "bonds": .array(bonds)])
            let c1 = await canonical(back["result"]?["smiles"]?.stringValue ?? ""), c0 = await canonical(smi)
            check("2D wedges read back: \(smi)", c1 == c0 && !c0.isEmpty, "\(c1) vs \(c0)" + err(back))
        }
        let sk = await call("structure.fromSketch", alanineSketch("wedge"))
        let skSmiles = sk["result"]?["smiles"]?.stringValue ?? ""
        // clockwise N → COOH → CH3 with H at the back: R = D-alanine
        let skCanon = await canonical(skSmiles)
        check("structure.fromSketch wedge → R (D-alanine)", sk["result"]?["formula"]?.stringValue == "C3H7NO2" && skCanon == dAla
              && sk["result"]?["stereo"]?["centres"]?.intValue == 1, "\(skSmiles) → \(skCanon) vs \(dAla)" + err(sk))
        let skH = await call("structure.fromSketch", alanineSketch("hash"))
        let skHCanon = await canonical(skH["result"]?["smiles"]?.stringValue ?? "")
        check("structure.fromSketch hash → S (L-alanine)", skHCanon == alaSmiles, "\(skHCanon) vs \(alaSmiles)")
        // E/Z from the drawn zig-zag: trans-but-2-ene
        let but: JSON = ["atoms": [["z": 6, "x": 0, "y": 0], ["z": 6, "x": 0.866, "y": 0.5], ["z": 6, "x": 1.732, "y": 0], ["z": 6, "x": 2.598, "y": 0.5]],
                         "bonds": [["a": 0, "b": 1, "order": 1], ["a": 1, "b": 2, "order": 2], ["a": 2, "b": 3, "order": 1]]]
        let e = await call("structure.fromSketch", but)
        let eCanon = await canonical(e["result"]?["smiles"]?.stringValue ?? "")
        let trans = await canonical("C/C=C/C")
        check("structure.fromSketch E double bond", eCanon == trans && e["result"]?["stereo"]?["doubleBonds"]?.intValue == 1,
              "\(e["result"]?["smiles"]?.stringValue ?? "") \(eCanon) vs \(trans)" + err(e))
        let built = await call("structure.fromSketch", ["atoms": but["atoms"]!, "bonds": but["bonds"]!, "build": true, "layout": true])
        check("structure.fromSketch build + layout", built["result"]?["atomCount"]?.intValue == 12
              && built["result"]?["points"]?.arrayValue?.count == 4 && built["result"]?["target"]?.stringValue == "none", err(built))
        let ion = await call("structure.fromSketch", ["atoms": [["z": 7, "x": 0, "y": 0, "charge": 1], ["z": 6, "x": 1, "y": 0]],
                                                     "bonds": [["a": 0, "b": 1, "order": 1]]])
        check("structure.fromSketch charge", ion["result"]?["formula"]?.stringValue == "CH6N" && ion["result"]?["smiles"]?.stringValue?.contains("+") == true,
              (ion["result"]?["smiles"]?.stringValue ?? "") + err(ion))

        // console
        func run(_ id: String, _ line: String) async -> JSON { await call("command.execute", ["docId": .string(id), "line": .string(line)]) }
        func text(_ r: JSON) -> String { r["result"]?["results"]?.arrayValue?.first?["messages"]?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined(separator: " | ") ?? err(r) }
        let s1 = await run(alaId, "smiles")
        check("console smiles prints", text(s1).contains("@"), text(s1))
        let s2 = await run(wid, "smiles 'C/C=C\\C' new")
        check("console smiles new", s2["result"]?["opened"]?.arrayValue?.count == 1 && text(s2).hasPrefix("built C4H8"), text(s2))
        let s3 = await run(wid, "smiles CCO layer")
        check("console smiles layer", s3["result"]?["view"]?["layers"]?["added"]?.arrayValue?.count == 1, text(s3))
        let s4 = await run(wid, "smiles c1ccccc1")
        check("console smiles replace", s4["result"]?["molecule"]?["atoms"]?.arrayValue?.count == 12 && s4["result"]?["view"]?["fit"]?.boolValue == true, text(s4))
        let s5 = await run(wid, "smiles CCO elsewhere")
        check("console smiles bad target", s5["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == false, text(s5))
        let d1 = await run(wid, "draw"), d2 = await run(wid, "draw edit"), d3 = await run(wid, "draw 'N[C@@H](C)C(=O)O'")
        check("console draw", d1["result"]?["view"]?["drawing"]?["action"]?.stringValue == "panel"
              && d2["result"]?["view"]?["drawing"]?["action"]?.stringValue == "edit"
              && d3["result"]?["view"]?["drawing"]?["smiles"]?.stringValue == "N[C@@H](C)C(=O)O", text(d1) + " " + text(d3))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vv-selftest-draw-\(ProcessInfo.processInfo.processIdentifier).svg")
        let d4 = await run(alaId, "draw '\(tmp.path)'")
        let written = (try? String(contentsOf: tmp, encoding: .utf8)) ?? ""
        check("console draw file.svg", written.hasPrefix("<svg") || written.contains("<svg"), text(d4))
        try? FileManager.default.removeItem(at: tmp)
    }
}
