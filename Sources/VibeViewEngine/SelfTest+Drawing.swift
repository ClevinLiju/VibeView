import Foundation

// `--selftest` checks for the 2D structure drawing (agent "drawing2d", Methods+Drawing.swift): drawing.depict
// (documents, SMILES, heavy-atom-only structures, large structures -> ligand / selection) and drawing.export.

extension SelfTest {
    static func runDrawing(call: Call, check: Report, err: (JSON) -> String) async {
        func open(_ xyz: String, _ name: String) async -> String {
            let o = await call("doc.openText", ["text": .string(xyz), "fileName": .string(name + ".xyz")])
            return o["result"]?["docId"]?.stringValue ?? ""
        }
        // Ethanol with hydrogens: three drawn atoms, OH label, the SMILES.
        let eth = await open(namingEthanolXYZ, "ethanol-2d")
        let d = await call("drawing.depict", ["docId": .string(eth)])
        let r = d["result"]
        let svg = r?["svg"]?.stringValue ?? ""
        let idx = r?["atomIndex"]?.arrayValue?.compactMap(\.intValue) ?? []
        check("drawing: ethanol depiction", r?["status"]?.stringValue == "ok" && r?["smiles"]?.stringValue == "CCO"
              && r?["drawnAtomCount"]?.intValue == 3 && svg.hasPrefix("<svg") && svg.contains(">O</text>") && svg.contains(">H</text>")
              && Set(idx) == [0, 1, 2] && r?["atomX"]?.arrayValue?.count == 3 && r?["bondAtoms"]?.arrayValue?.count == 4,
              "status \(r?["status"]?.stringValue ?? "-") smiles \(r?["smiles"]?.stringValue ?? "-") atoms \(idx); \(err(d))")

        // Heavy atoms only: hydrogens are completed so the oxygen still reads OH.
        let hv = await open("3\nethanol heavy atoms\nC 1.1879 -0.3829 0.0\nC 0.0 0.5526 0.0\nO -1.1867 -0.2472 0.0\n", "ethanol-heavy-2d")
        let dh = await call("drawing.depict", ["docId": .string(hv)])
        check("drawing: heavy-atom-only structure gets implicit H", dh["result"]?["hydrogensAdded"]?.intValue == 6
              && (dh["result"]?["svg"]?.stringValue ?? "").contains(">H</text>") && dh["result"]?["smiles"]?.stringValue == "CCO", err(dh))

        // SMILES: caffeine (fused 5+6 rings, N-methyls, two C=O).
        let caf = await call("drawing.depict", ["smiles": "Cn1cnc2c1c(=O)n(C)c(=O)n2C"])
        check("drawing: caffeine from SMILES", caf["result"]?["status"]?.stringValue == "ok" && caf["result"]?["drawnAtomCount"]?.intValue == 14
              && (caf["result"]?["width"]?.doubleValue ?? 0) > 60, err(caf))
        let bad = await call("drawing.depict", ["smiles": "C1CC(("])
        check("drawing: bad SMILES reported", bad["result"]?["status"]?.stringValue == "error", err(bad))

        // Exports.
        for (fmt, marker) in [("svg", "<svg"), ("cdxml", "<CDXML"), ("mol", "V2000")] {
            let e = await call("drawing.export", ["docId": .string(eth), "format": .string(fmt)])
            check("drawing: export \(fmt)", (e["result"]?["text"]?.stringValue ?? "").contains(marker) && e["result"]?["extension"]?.stringValue == fmt, err(e))
        }
        let badFmt = await call("drawing.export", ["docId": .string(eth), "format": "png"])
        check("drawing: export refuses unknown formats", badFmt["error"]?["code"]?.stringValue == "bad_request", err(badFmt))

        // A large structure (330-carbon chain) with a small ligand (benzene, heavy atoms only) far away: the ligand
        // is drawn; a selection of the chain is drawn instead when given.
        var big = "336\nbig chain plus benzene\n"
        for i in 0..<330 { big += String(format: "C %.4f %.4f 0.0\n", Double(i) * 1.26, Double(i % 2) * 0.89) }
        for k in 0..<6 {
            let a = Double(k) * .pi / 3
            big += String(format: "C %.4f %.4f 0.0\n", 1.39 * cos(a), 40 + 1.39 * sin(a))
        }
        let bigDoc = await open(big, "big-2d")
        let lig = await call("drawing.depict", ["docId": .string(bigDoc)])
        let li = lig["result"]?["atomIndex"]?.arrayValue?.compactMap(\.intValue) ?? []
        check("drawing: large structure draws the ligand", lig["result"]?["subset"]?.stringValue == "ligand"
              && Set(li) == Set(330..<336) && lig["result"]?["smiles"]?.stringValue == "c1ccccc1", "atoms \(li); \(err(lig))")
        let sel = await call("drawing.depict", ["docId": .string(bigDoc), "selection": [0, 1, 2, 3]])
        check("drawing: large structure draws the selection", sel["result"]?["subset"]?.stringValue == "selection"
              && sel["result"]?["drawnAtomCount"]?.intValue == 4, err(sel))
        // Six bonds per atom are kept, but not drawn; atoms still closer together get none.
        func line(_ step: Double) -> String { "120\ncrowded\n" + (0..<120).map { String(format: "C %.4f 0 0\n", Double($0) * step) }.joined() }
        let crowd = await open(line(0.25), "crowd-2d")
        let cr = await call("drawing.depict", ["docId": .string(crowd)])
        check("drawing: atoms on top of each other", cr["result"]?["status"]?.stringValue == "tooLarge", err(cr))
        let heap = await open(line(1.0 / 15), "heap-2d")
        let hm = await call("doc.molecule", ["docId": .string(heap)]), hd = await call("drawing.depict", ["docId": .string(heap)])
        check("drawing: atoms far too close together have no bonds", hm["result"]?["bonds"]?.arrayValue?.isEmpty == true && hd["result"] != nil, err(hd))
        var chain = "320\nchain\n"
        for i in 0..<320 { chain += String(format: "C %.4f %.4f 0.0\n", Double(i) * 1.26, Double(i % 2) * 0.89) }
        let chainDoc = await open(chain, "chain-2d")
        let tl = await call("drawing.depict", ["docId": .string(chainDoc)])
        check("drawing: too large without a ligand", tl["result"]?["status"]?.stringValue == "tooLarge" && tl["result"]?["svg"] == nil, err(tl))

        // Free-text labels: sketch → 3D document → drawing, MOL text and back, undo.
        let sk = await call("structure.fromSketch", ["atoms": [["z": 0, "x": 0, "y": 0, "label": "Ar"], ["z": 6, "x": 1, "y": 0], ["z": 8, "x": 1.5, "y": 0.9],
                                                               ["z": 0, "x": 1.5, "y": -0.9, "label": "R1"]],
                                                     "bonds": [["a": 0, "b": 1], ["a": 1, "b": 2, "order": 2], ["a": 1, "b": 3]],
                                                     "build": true, "target": "new"])
        let skId = sk["result"]?["summary"]?["docId"]?.stringValue ?? ""
        let skSvg = (await call("drawing.depict", ["docId": .string(skId)]))["result"]?["svg"]?.stringValue ?? ""
        check("drawing: sketch labels reach the document", skSvg.contains(">Ar</text>") && skSvg.contains(">R1</text>"), err(sk))
        let labels = { (j: JSON) in Set((j["atoms"]?.arrayValue ?? []).compactMap { $0["pseudoLabel"]?.stringValue }) }
        let skMol = (await call("drawing.export", ["docId": .string(skId), "format": "mol"]))["result"]?["text"]?.stringValue ?? ""
        let re = await call("doc.openText", ["text": .string(skMol), "fileName": "labels.mol"])
        let reId = re["result"]?["docId"]?.stringValue ?? ""
        let reMol = (await call("doc.molecule", ["docId": .string(reId)]))["result"] ?? .null
        check("drawing: labels survive a molfile", labels(reMol) == ["Ar", "R1"], err(re))

        // The 2D editor's sketch is exported as drawn: positions, wedge, charge.
        let drawn: JSON = ["atoms": [["z": 6, "x": 0, "y": 0], ["z": 6, "x": 1, "y": 0.25], ["z": 7, "x": -0.5, "y": 1, "charge": 1], ["z": 17, "x": -0.5, "y": -1]],
                           "bonds": [["a": 0, "b": 1], ["a": 0, "b": 2, "stereo": "wedge"], ["a": 0, "b": 3, "stereo": "hash"]]]
        let sm = await call("drawing.export", ["sketch": drawn, "format": "mol"]), smText = sm["result"]?["text"]?.stringValue ?? ""
        check("drawing: sketch to molfile", smText.contains("    1.5000    0.3750") && smText.contains("  1  3  1  1") && smText.contains("  1  4  1  6")
                && smText.contains("M  CHG  1   3   1"), err(sm))
        let ss = await call("drawing.export", ["sketch": drawn, "format": "svg"])
        check("drawing: sketch to SVG", ss["result"]?["text"]?.stringValue?.contains("Cl</text>") == true, err(ss))
        let se = await call("drawing.export", ["sketch": ["atoms": []], "format": "svg"])
        check("drawing: empty sketch", se["result"]?["status"]?.stringValue == "empty", err(se))

        let none = await call("drawing.depict", [:])
        check("drawing: needs docId, molecule, smiles or sketch", none["error"]?["code"]?.stringValue == "bad_request", err(none))
    }
}
