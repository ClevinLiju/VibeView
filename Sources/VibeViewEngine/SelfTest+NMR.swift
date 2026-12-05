import Foundation

// `--selftest` checks for the NMR tab: analysis.nmr (shifts, reference sets, equivalence, multiplets),
// analysis.nmrReference and the console `nmr` command (Methods+NMR.swift, MolCommand/NMRCommand.swift).

extension SelfTest {
    static func runNMR(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String, dataDirectory: String?) async {
        // A structure without NMR data: no shifts, and `nmr` says so.
        let w = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "water.xyz"])
        let wid = w["result"]?["docId"]?.stringValue ?? ""
        let empty = await call("analysis.nmr", ["docId": .string(wid)])
        check("analysis.nmr without shieldings", empty["result"]?["hasNMR"]?.boolValue == false
              && (empty["result"]?["referenceSets"]?.arrayValue?.count ?? 0) >= 3, err(empty))
        let none = await call("command.execute", ["docId": .string(wid), "line": "nmr"])
        check("console nmr without shieldings", none["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == false, err(none))

        guard let dir = dataDirectory else { return }
        let base = URL(fileURLWithPath: dir)
        let o = await call("doc.open", ["path": .string(base.appendingPathComponent("io/orca/ethanol_nmr_sscc.out").path)])
        let id = o["result"]?["docId"]?.stringValue ?? ""
        let sum = await call("doc.summary", ["docId": .string(id)])
        check("doc.summary nmrNucleusCount", sum["result"]?["nmrNucleusCount"]?.intValue == 9, err(o) + err(sum))

        // Default: reference matched to B3LYP/def2-SVP, equivalent atoms averaged: ¹H CH3 (3), CH2 (2), OH (1).
        let r = await call("analysis.nmr", ["docId": .string(id)])
        let res = r["result"]
        let signals = res?["signals"]?.arrayValue ?? []
        let hSignals = signals.filter { $0["element"]?.intValue == 1 }
        check("analysis.nmr shifts", res?["hasNMR"]?.boolValue == true && res?["referenceId"]?.stringValue == "b3lyp-def2svp"
              && res?["atomsMatch"]?.boolValue == true && res?["couplingCount"]?.intValue == 28
              && hSignals.compactMap { $0["count"]?.intValue }.sorted() == [1, 2, 3]
              && res?["entries"]?.arrayValue?.count == 9
              && (res?["elements"]?.arrayValue?.compactMap { $0["label"]?.stringValue } ?? []) == ["¹H", "¹³C", "¹⁷O"], err(r))
        // Multiplets: CH3 triplet + CH2 quartet + OH singlet = 8 ¹H lines; ¹³C stays two singlets.
        let hLines = res?["spectra"]?["1"]?["lines"]?.arrayValue ?? []
        let cLines = res?["spectra"]?["6"]?["lines"]?.arrayValue ?? []
        let hRange = res?["spectra"]?["1"]?["range"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        check("analysis.nmr multiplets", hLines.count == 8 && cLines.count == 2 && hRange == [-1, 13], "\(hLines.count) \(cLines.count) \(hRange)")
        let flat = await call("analysis.nmr", ["docId": .string(id), "multiplets": false, "equivalence": "none"])
        check("analysis.nmr no multiplets, no averaging", flat["result"]?["spectra"]?["1"]?["lines"]?.arrayValue?.count == 6
              && flat["result"]?["signals"]?.arrayValue?.count == 9, err(flat))

        // A typed σ_ref replaces the set's value for that element; an element without a reference has δ = null.
        let typed = await call("analysis.nmr", ["docId": .string(id), "referenceId": "generic", "reference": ["1": 32.0, "6": .null]])
        let tres = typed["result"]
        let c = tres?["signals"]?.arrayValue?.first { $0["element"]?.intValue == 6 }
        let hs = tres?["signals"]?.arrayValue?.first { $0["element"]?.intValue == 1 }
        let hd = (hs?["delta"]?.doubleValue ?? 0) + (hs?["sigma"]?.doubleValue ?? 0)
        check("analysis.nmr typed reference", tres?["reference"]?["1"]?.doubleValue == 32.0 && c?["delta"]?.isNull == true
              && abs(hd - 32.0) < 1e-9 && tres?["spectra"]?["6"]?["lines"]?.arrayValue?.isEmpty == true, err(typed))
        let badEq = await call("analysis.nmr", ["docId": .string(id), "equivalence": "magic"])
        check("analysis.nmr bad equivalence", badEq["error"]?["code"]?.stringValue == "bad_request", err(badEq))

        // Reference from a calculation on TMS at the same level: matches the built-in table.
        let ref = await call("analysis.nmrReference", ["path": .string(base.appendingPathComponent("io/orca/tms_nmr.out").path)])
        let h = ref["result"]?["values"]?["1"]?.doubleValue ?? 0, cc = ref["result"]?["values"]?["6"]?.doubleValue ?? 0
        check("analysis.nmrReference", ref["result"]?["count"]?.intValue == 17 && abs(h - 31.352) < 0.006 && abs(cc - 188.958) < 0.006
              && ref["result"]?["title"]?.stringValue == "tms_nmr", err(ref))
        let noRef = await call("analysis.nmrReference", ["path": .string(base.appendingPathComponent("io/orca/water_optfreq.out").path)])
        check("analysis.nmrReference without shieldings", noRef["error"]?["code"]?.stringValue == "bad_request", err(noRef))

        // Console: `nmr H labels` lists the ¹H signals and puts δ labels on the eight atoms with a reference (not O); `nmr off` removes them.
        let lab = await call("command.execute", ["docId": .string(id), "line": "nmr H labels"])
        let lr = lab["result"]?["results"]?.arrayValue?.first
        let text = lr?["messages"]?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined(separator: "\n") ?? ""
        let view = lab["result"]?["view"]?["nmr"]
        check("console nmr H labels", lr?["success"]?.boolValue == true && text.contains("B3LYP/def2-SVP") && text.contains("¹H δ")
              && !text.contains("¹³C") && view?["element"]?.intValue == 1 && view?["labels"]?.objectValue?.count == 8 && view?["labels"]?["2"] == nil, (view?.serialized() ?? "no view") + err(lab))
        let off = await call("command.execute", ["docId": .string(id), "line": "nmr off"])
        check("console nmr off", off["result"]?["view"]?["nmr"]?["labelsOff"]?.boolValue == true, err(off))
        let badCmd = await call("command.execute", ["docId": .string(id), "line": "nmr xyz"])
        check("console nmr bad nucleus", badCmd["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == false, err(badCmd))

        // Gaussian GIAO + spin-spin output opens with its NMR data too.
        let g = await call("doc.open", ["path": .string(base.appendingPathComponent("io/gaussian/ethanol_nmr_spinspin.log").path)])
        let gid = g["result"]?["docId"]?.stringValue ?? ""
        let gr = await call("analysis.nmr", ["docId": .string(gid)])
        check("analysis.nmr gaussian", gr["result"]?["hasNMR"]?.boolValue == true && gr["result"]?["couplingCount"]?.intValue == 36
              && gr["result"]?["method"]?.stringValue == "GIAO", err(g) + err(gr))
    }
}
