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
        var chain = "320\nchain\n"
        for i in 0..<320 { chain += String(format: "C %.4f %.4f 0.0\n", Double(i) * 1.26, Double(i % 2) * 0.89) }
        let chainDoc = await open(chain, "chain-2d")
        let tl = await call("drawing.depict", ["docId": .string(chainDoc)])
        check("drawing: too large without a ligand", tl["result"]?["status"]?.stringValue == "tooLarge" && tl["result"]?["svg"] == nil, err(tl))

        let none = await call("drawing.depict", [:])
        check("drawing: needs docId, molecule or smiles", none["error"]?["code"]?.stringValue == "bad_request", err(none))
    }
}
