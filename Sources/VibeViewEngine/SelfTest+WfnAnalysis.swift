import Foundation

// `--selftest` checks for Summary ▸ Wavefunction (Methods+WfnAnalysis.swift): population analysis, bond orders and
// dipole of the inline water .wfn (TestData/io/wfn/w1.wfn, HF/STO-3G; Gaussian 16 dipole −1.7253 D along z), the
// charges added as schemes, and the console `wfn`, `name` and `density mep`. With --data: the ORCA formaldehyde
// Molden file (Mulliken charges and Mayer C–O bond order as ORCA prints them).

extension SelfTest {
    static func runWfnAnalysis(call: Call, check: Report, err: (JSON) -> String, dataDirectory: String?) async {
        func docId(_ r: JSON) -> String { r["result"]?["docId"]?.stringValue ?? "" }
        func line(_ r: JSON) -> (ok: Bool, text: String) {
            let x = r["result"]?["results"]?.arrayValue?.first
            return (x?["success"]?.boolValue == true, x?["messages"]?.arrayValue?.map { $0["text"]?.stringValue ?? "" }.joined(separator: "\n") ?? "")
        }
        func nums(_ j: JSON?) -> [Double] { j?.arrayValue?.compactMap(\.doubleValue) ?? [] }

        let w = await call("doc.openText", ["text": .string(waterWFN), "fileName": "water-wfn-analysis.wfn"])
        let wId = docId(w)

        // Console before the analysis ran: asks the front end to run it.
        let c0 = await call("command.execute", ["docId": .string(wId), "line": "wfn"])
        check("wfn: first run asks for the analysis", line(c0).ok && line(c0).text.contains("analysing")
              && c0["result"]?["view"]?["wfn"]?["analyse"]?.boolValue == true, err(c0))

        let a = await call("analysis.wavefunction", ["docId": .string(wId)])
        let r = a["result"]
        let mul = nums(r?["charges"]?["mulliken"]), low = nums(r?["charges"]?["lowdin"]), becke = nums(r?["charges"]?["becke"])
        let dip = nums(r?["dipoleDebye"])
        check("wfn: electrons and Tr(PS)", r?["electronCount"]?.intValue == 10
              && abs((r?["electronsFromDensity"]?.doubleValue ?? 0) - 10) < 1e-4
              && abs((r?["integratedElectrons"]?.doubleValue ?? 0) - 10) < 5e-3, err(a))
        check("wfn: Mulliken, Löwdin and Becke charges sum to zero, O negative",
              mul.count == 3 && low.count == 3 && becke.count == 3 && abs(mul.reduce(0, +)) < 1e-4 && abs(low.reduce(0, +)) < 1e-4
              && abs(becke.reduce(0, +)) < 5e-3 && mul[0] < 0 && low[0] < 0 && abs(mul[1] - mul[2]) < 1e-6, err(a))
        check("wfn: dipole as Gaussian (−1.7253 D along z)", dip.count == 3 && abs(dip[2] + 1.7253) < 2e-3
              && abs(dip[0]) < 1e-4 && abs((r?["dipoleTotalDebye"]?.doubleValue ?? 0) - 1.7253) < 2e-3, err(a))
        let bonds = r?["bonds"]?.arrayValue ?? []
        check("wfn: two O–H bonds, Mayer ≈ 1", bonds.filter { ($0["mayer"]?.doubleValue ?? 0) > 0.8 }.count == 2
              && bonds.allSatisfy { $0["a"]?.intValue == 0 } && bonds.first?["wiberg"]?.doubleValue != nil, err(a))
        let atoms = r?["atoms"]?.arrayValue ?? []
        check("wfn: atoms map onto the structure", r?["matchesStructure"]?.boolValue == true
              && atoms.map { $0["name"]?.stringValue ?? "" } == ["O1", "H2", "H3"] && atoms.last?["atom"]?.intValue == 2, err(a))
        check("wfn: schemes listed", (r?["schemes"]?.arrayValue ?? []).compactMap { $0["chargeScheme"]?.stringValue }
              == ["Mulliken (wavefunction)", "Löwdin (wavefunction)", "Becke"], err(a))
        check("wfn: closed shell has no spin populations", r?["spinPopulations"]?.objectValue?.isEmpty == true
              && (r?["spinContamination"]?.isNull ?? true), err(a))

        // Cached: a second request answers at once, and adds the charges as schemes of the result.
        let add = await call("analysis.wavefunction", ["docId": .string(wId), "addCharges": true])
        check("wfn: charges added to the result", (add["result"]?["chargesAdded"]?.arrayValue?.count ?? 0) == 3, err(add))
        let res = await call("doc.result", ["docId": .string(wId)])
        let schemes = (res["result"]?["chargeSchemes"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
        check("wfn: doc.result lists the wavefunction charges", schemes.contains("Becke") && schemes.contains("Mulliken (wavefunction)")
              && abs((nums(res["result"]?["charges"]?["Becke"]).first ?? 0) - (becke.first ?? 1)) < 1e-9, err(res))

        let c1 = await call("command.execute", ["docId": .string(wId), "line": "wfn"])
        check("console wfn prints charges and bonds", line(c1).ok && line(c1).text.contains("dipole 1.72")
              && line(c1).text.contains("O1: Mulliken") && line(c1).text.contains("bond O1-H2 Mayer"), err(c1))
        let c2 = await call("command.execute", ["docId": .string(wId), "line": "wfn charges becke"])
        check("console wfn charges becke", line(c2).ok && c2["result"]?["view"]?["wfn"]?["charges"]?.stringValue == "becke"
              && line(c2).text.contains("Becke"), err(c2))
        let c3 = await call("command.execute", ["docId": .string(wId), "line": "wfn charges nbo"])
        check("console wfn charges: unknown scheme refused", !line(c3).ok, err(c3))
        let c4 = await call("command.execute", ["docId": .string(wId), "line": "name"])
        check("console name asks the front end to identify", line(c4).ok && c4["result"]?["view"]?["identify"]?.boolValue == true, err(c4))
        let c5 = await call("command.execute", ["docId": .string(wId), "line": "density mep"])
        check("console density mep = ESP-mapped density", c5["result"]?["view"]?["density"]?["kind"]?.stringValue == "esp"
              && line(c5).text.contains("0.002"), err(c5))
        // ESP on the density: factory isovalue 0.002, extremes reported (negative near O, positive near H).
        let e = await call("analysis.densitySurface", ["docId": .string(wId), "kind": "total", "esp": true, "quality": "draft"])
        let lo = e["result"]?["espMin"]?.doubleValue ?? 0, hi = e["result"]?["espMax"]?.doubleValue ?? 0
        check("density esp: isovalue 0.002, ESP range in the info", e["result"]?["isovalue"]?.doubleValue == 0.002 && lo < 0 && hi > 0
              && (e["result"]?["info"]?.stringValue ?? "").contains("kcal/mol")
              && e["result"]?["meshes"]?.arrayValue?.first?["colorsB64"]?.stringValue != nil, err(e))

        let x = await call("doc.openText", ["text": .string(waterXYZForWfn), "fileName": "plain.xyz"])
        let nw = await call("analysis.wavefunction", ["docId": .string(docId(x))])
        check("wfn: needs a wavefunction", nw["error"]?["code"]?.stringValue == "not_found", err(nw))

        guard let dir = dataDirectory else { return }
        let molden = URL(fileURLWithPath: dir).appendingPathComponent("io/orca/h2co_tddft.molden.input").path
        if FileManager.default.fileExists(atPath: molden) {
            let o = await call("doc.open", ["path": .string(molden)])
            let h = await call("analysis.wavefunction", ["docId": .string(docId(o)), "numerical": false])
            let q = nums(h["result"]?["charges"]?["mulliken"])
            let co = h["result"]?["bonds"]?.arrayValue?.first { $0["a"]?.intValue == 0 && $0["b"]?.intValue == 1 }
            check("data: formaldehyde Mulliken and Mayer C–O as ORCA", q.count == 4 && abs(q[0] - 0.176147) < 2e-5
                  && abs((co?["mayer"]?.doubleValue ?? 0) - 2.1379) < 1e-3 && h["result"]?["integratedElectrons"]?.isNull != false, err(h))
        }
    }

    static let waterXYZForWfn = "3\nwater\nO 0 0 0.117\nH 0 0.757 -0.467\nH 0 -0.757 -0.467\n"
}
