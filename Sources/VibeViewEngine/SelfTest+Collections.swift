import Foundation

// `--selftest` checks for collections and the energy diagram (Methods+Collections.swift): SMILES / SDF / CSV files open,
// page, draw, filter by text and substructure, sort and open entries in 3D; a 10 000-entry file stays responsive;
// energy.read finds E / ZPE / H / G and the transition state in Gaussian outputs; energy.diagram renders SVG and PDF.

extension SelfTest {
    static func runCollections(call: Call, check: Report, err: (JSON) -> String, dataDirectory: String?) async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-selftest-coll-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let smi = dir.appendingPathComponent("small.smi")
        try? "smiles name\nCC(=O)Oc1ccccc1C(=O)O aspirin\nc1ccccc1 benzene\nCCO ethanol\nC[C@@H](N)C(=O)O L-alanine\nxx(( broken\n"
            .write(to: smi, atomically: true, encoding: .utf8)

        let o = await call("collection.open", ["path": .string(smi.path)])
        let cid = o["result"]?["collectionId"] ?? .null
        check("collection.open smiles", o["result"]?["count"]?.intValue == 5 && o["result"]?["failed"]?.intValue == 1
              && o["result"]?["kind"]?.stringValue == "smiles", err(o))
        let rows = await call("collection.rows", ["collectionId": cid, "indices": [0, 1, 4]])
        let r = rows["result"]?["rows"]?.arrayValue ?? []
        check("collection.rows", r.count == 3 && r[0]["name"]?.stringValue == "aspirin" && r[0]["formula"]?.stringValue == "C9H8O4"
              && abs((r[0]["mass"]?.doubleValue ?? 0) - 180.159) < 0.05 && r[2]["valid"]?.boolValue == false,
              r.first.map { $0.serialized() } ?? err(rows))
        let dep = await call("collection.depict", ["collectionId": cid, "indices": [0, 4]])
        let items = dep["result"]?["items"]?.arrayValue ?? []
        check("collection.depict", items.count == 2 && (items[0]["svg"]?.stringValue ?? "").hasPrefix("<svg")
              && items[1]["svg"]?.stringValue == nil && items[1]["message"]?.stringValue != nil, err(dep))
        let f1 = await call("collection.filter", ["collectionId": cid, "substructure": "c1ccccc1"])
        check("collection.filter substructure benzene", f1["result"]?["indices"]?.arrayValue?.compactMap(\.intValue) == [0, 1]
              && (f1["result"]?["substructureStatus"]?.stringValue ?? "").hasPrefix("2 of"), err(f1))
        let f2 = await call("collection.filter", ["collectionId": cid, "text": "ETH"])
        check("collection.filter text", f2["result"]?["indices"]?.arrayValue?.compactMap(\.intValue) == [2], err(f2))
        let f3 = await call("collection.filter", ["collectionId": cid, "substructure": "C(=O)[#8]"])
        check("collection.filter SMARTS-like [#8]", f3["result"]?["indices"]?.arrayValue?.compactMap(\.intValue) == [0, 3], err(f3))
        let f4 = await call("collection.filter", ["collectionId": cid, "substructure": "C1CC(("])
        check("collection.filter invalid query", f4["result"]?["queryValid"]?.boolValue == false && f4["result"]?["count"]?.intValue == 0, err(f4))
        let f5 = await call("collection.filter", ["collectionId": cid, "sort": "mass", "descending": true])
        check("collection.filter sort by mass", f5["result"]?["indices"]?.arrayValue?.compactMap(\.intValue) == [0, 3, 1, 2, 4], err(f5))
        let e = await call("collection.entry", ["collectionId": cid, "index": 3])
        check("collection.entry SMILES → 3D document", e["result"]?["summary"]?["atomCount"]?.intValue == 13
              && e["result"]?["how"]?.stringValue == "smiles3D" && e["result"]?["summary"]?["formula"]?.stringValue == "C3H7NO2", err(e))
        if let doc = e["result"]?["summary"]?["docId"] {
            let m = await call("doc.molecule", ["docId": doc])
            let zs = m["result"]?["atoms"]?.arrayValue?.compactMap { $0["pos"]?.arrayValue?[2].doubleValue } ?? []
            check("collection.entry gives 3D coordinates", zs.count == 13 && (zs.max() ?? 0) - (zs.min() ?? 0) > 0.5, "z span \((zs.max() ?? 0) - (zs.min() ?? 0))")
        }
        let bad = await call("collection.entry", ["collectionId": cid, "index": 4])
        check("collection.entry invalid entry fails", bad["error"] != nil, "")

        // 10 000 entries: open, filter and page without a long stall.
        let big = dir.appendingPathComponent("big.smi")
        let base = ["CC(=O)Oc1ccccc1C(=O)O", "CC(=O)Nc1ccc(O)cc1", "CC(C)Cc1ccc(cc1)C(C)C(=O)O", "CCOC(=O)C", "c1ccc2ccccc2c1", "CCN(CC)CC", "OC1CCCCC1", "Clc1ccccc1Br"]
        var lines: [String] = []
        for k in 0..<10_000 { lines.append("\(base[k % base.count])\(String(repeating: "C", count: k % 7)) mol\(k)") }
        try? lines.joined(separator: "\n").write(to: big, atomically: true, encoding: .utf8)
        var t0 = Date()
        let bo = await call("collection.open", ["path": .string(big.path)])
        let tOpen = Date().timeIntervalSince(t0)
        let bid = bo["result"]?["collectionId"] ?? .null
        t0 = Date()
        let bf = await call("collection.filter", ["collectionId": bid, "substructure": "c1ccccc1C(=O)O"])
        let tFilter = Date().timeIntervalSince(t0)
        t0 = Date()
        let bp = await call("collection.rows", ["collectionId": bid, "offset": 9_900, "limit": 100])
        let bd = await call("collection.depict", ["collectionId": bid, "indices": .array((5000..<5040).map { .number(Double($0)) })])
        let tPage = Date().timeIntervalSince(t0)
        check("collection 10k entries", bo["result"]?["count"]?.intValue == 10_000 && bf["result"]?["count"]?.intValue == 1250
              && bp["result"]?["rows"]?.arrayValue?.count == 100 && bd["result"]?["items"]?.arrayValue?.count == 40 && tPage < 20,
              String(format: "open %.2f s, substructure %.2f s, page+40 drawings %.2f s; %@", tOpen, tFilter, tPage, err(bf)))
        _ = await call("collection.close", ["collectionId": bid])
        let gone = await call("collection.rows", ["collectionId": bid, "indices": [0]])
        check("collection.close", gone["error"]?["code"]?.stringValue == "not_found", "")

        // Test files: SDF (a broken record, a record named by its NAME item), CSV with quoted fields.
        if let d = dataDirectory {
            let c = URL(fileURLWithPath: d).appendingPathComponent("io/collections")
            let s = await call("collection.open", ["path": .string(c.appendingPathComponent("mixed.sdf").path)])
            let sid = s["result"]?["collectionId"] ?? .null
            let sr = await call("collection.rows", ["collectionId": sid, "indices": [0, 1, 2, 3]])
            let srows = sr["result"]?["rows"]?.arrayValue ?? []
            check("collection.open sdf", s["result"]?["count"]?.intValue == 4 && s["result"]?["failed"]?.intValue == 1
                  && srows.count == 4 && srows[3]["name"]?.stringValue == "acetic acid" && srows[0]["threeD"]?.boolValue == true
                  && s["result"]?["columns"]?.arrayValue?.compactMap(\.stringValue) == ["ID", "MW", "NAME"],
                  srows.map { $0["name"]?.stringValue ?? "?" }.joined(separator: ", ") + err(s))
            let sb = await call("collection.filter", ["collectionId": sid, "substructure": "c1ccccc1"])
            check("collection sdf: aromatic query finds the Kekulé ring", sb["result"]?["indices"]?.arrayValue?.compactMap(\.intValue) == [1], err(sb))
            let s3 = await call("collection.entry", ["collectionId": sid, "index": 0])
            check("collection.entry keeps SDF 3D coordinates", s3["result"]?["how"]?.stringValue == "file3D"
                  && s3["result"]?["summary"]?["atomCount"]?.intValue == 9, err(s3))
            let csv = await call("collection.open", ["path": .string(c.appendingPathComponent("drugs.csv").path)])
            let vid = csv["result"]?["collectionId"] ?? .null
            let vr = await call("collection.rows", ["collectionId": vid, "indices": [0, 4]])
            let vrows = vr["result"]?["rows"]?.arrayValue ?? []
            let props = vrows.last?["properties"]?.arrayValue?.compactMap { $0.arrayValue?.compactMap(\.stringValue) } ?? []
            check("collection.open csv", csv["result"]?["count"]?.intValue == 5 && csv["result"]?["smilesColumn"]?.stringValue == "smiles"
                  && vrows.first?["name"]?.stringValue == "aspirin" && props.contains(["activity", "said \"maybe\""]), err(csv) + "\(props)")
            let vs = await call("collection.filter", ["collectionId": vid, "sort": "prop:logP"])
            check("collection.filter sort by a numeric column", vs["result"]?["indices"]?.arrayValue?.compactMap(\.intValue) == [3, 1, 0, 4, 2], err(vs))

            // Energy diagram from three Gaussian outputs (HCN → TS → HNC).
            let e = URL(fileURLWithPath: d).appendingPathComponent("io/energy")
            let paths: [JSON] = ["hcn_reactant.log", "hcn_hnc_ts.log", "hnc_product.log"].map { .string(e.appendingPathComponent($0).path) }
            let er = await call("energy.read", ["paths": .array(paths + [.string(e.appendingPathComponent("missing.log").path)])])
            let es = er["result"]?["entries"]?.arrayValue ?? []
            let ts = es.map { $0["isTransitionState"]?.boolValue ?? false }
            let g = es.compactMap { $0["energies"]?["gibbs"]?.doubleValue }
            check("energy.read Gaussian outputs", es.count == 3 && ts == [false, true, false] && g.count == 3
                  && abs(g[0] - (-93.42857)) < 1e-6 && es[1]["imaginaryFrequencies"]?.arrayValue?.first?.doubleValue == -1135.6
                  && es[0]["thermoSource"]?.stringValue == "printed" && er["result"]?["problems"]?.arrayValue?.count == 1,
                  es.map { $0["energies"]?.serialized() ?? "" }.joined(separator: " ") + err(er))
            let levels: [JSON] = zip(es, g).map { obj(["label": $0.0["label"]?.stringValue, "energy": $0.1, "ts": $0.0["isTransitionState"]?.boolValue]) }
            let dg = await call("energy.diagram", ["levels": .array(levels), "unit": "kcal", "kind": "gibbs", "title": "HCN → HNC"])
            let rel = dg["result"]?["relative"]?.arrayValue?.compactMap(\.doubleValue) ?? []
            let svg = dg["result"]?["svg"]?.stringValue ?? ""
            check("energy.diagram svg", rel.count == 3 && rel[0] == 0 && abs(rel[1] - (-93.36145 + 93.42857) * 627.509474) < 0.01
                  && svg.contains("#D0343A") && svg.contains("ΔG (kcal/mol)") && svg.contains("+42.1"), "\(rel) \(err(dg))")
            let pdf = await call("energy.diagram", ["levels": .array(levels), "unit": "hartree", "format": "pdf"])
            let pdata = Data(base64Encoded: pdf["result"]?["pdfB64"]?.stringValue ?? "") ?? Data()
            let ptext = String(decoding: pdata, as: UTF8.self)
            check("energy.diagram pdf", ptext.hasPrefix("%PDF-1.4") && ptext.hasSuffix("%%EOF\n") && ptext.contains("/Helvetica")
                  && pdf["result"]?["formatted"]?.arrayValue?.compactMap(\.stringValue).first == "0.0000", "\(pdata.count) bytes \(err(pdf))")
            let badUnit = await call("energy.diagram", ["levels": .array(levels), "unit": "furlongs"])
            check("energy.diagram bad unit", badUnit["error"]?["code"]?.stringValue == "bad_request", "")
        }
    }
}
