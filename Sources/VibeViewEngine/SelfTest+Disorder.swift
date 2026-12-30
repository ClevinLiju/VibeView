import Foundation

// `--selftest` checks for Methods+Disorder.swift: disorder components (molecule JSON, crystal.setDisorder, console, undo,
// export), displacement ellipsoids and coordinates in other units.

extension SelfTest {
    /// A carbon with an oxygen in two places (0.7 and 0.3), anisotropic carbon, a tensor that is not positive definite on the oxygen.
    static let disorderCIF = """
    data_test
    _cell_length_a 10
    _cell_length_b 10
    _cell_length_c 10
    _cell_angle_alpha 90
    _cell_angle_beta 90
    _cell_angle_gamma 90
    loop_
    _atom_site_label
    _atom_site_type_symbol
    _atom_site_fract_x
    _atom_site_fract_y
    _atom_site_fract_z
    _atom_site_occupancy
    _atom_site_disorder_group
    _atom_site_U_iso_or_equiv
    C1 C 0.5 0.5 0.5 1 . 0.04
    O1A O 0.62 0.5 0.5 0.7 1 0.05
    O1B O 0.5 0.62 0.5 0.3 2 0.05
    N1 N 0.1 0.1 0.1 1 . 0.02
    loop_
    _atom_site_aniso_label
    _atom_site_aniso_U_11
    _atom_site_aniso_U_22
    _atom_site_aniso_U_33
    _atom_site_aniso_U_12
    _atom_site_aniso_U_13
    _atom_site_aniso_U_23
    C1 0.01 0.04 0.09 0 0 0
    O1A 0.02 0.02 0.02 0.03 0 0
    """

    static func runDisorder(call: Call, check: Report, err: (JSON) -> String) async {
        func lines(_ r: JSON) -> [String] {
            r["result"]?["results"]?.arrayValue?.first?["messages"]?.arrayValue?.compactMap { $0["text"]?.stringValue } ?? []
        }
        func ok(_ r: JSON) -> Bool { r["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == true }
        let o = await call("doc.openText", ["text": .string(disorderCIF), "fileName": "t.cif"])
        let id = o["result"]?["docId"]?.stringValue ?? ""
        check("disorder: the major component is shown", o["result"]?["formula"]?.stringValue == "CNO" && o["result"]?["bondCount"]?.intValue == 1, err(o))
        let m = await call("doc.molecule", ["docId": .string(id)])
        let atoms = m["result"]?["atoms"]?.arrayValue ?? [], parts = m["result"]?["disorder"]?["assemblies"]?.arrayValue?.first?["components"]?.arrayValue ?? []
        check("disorder: molecule JSON", atoms.count == 3 && atoms[1]["alt"]?.arrayValue?.compactMap(\.intValue) == [0, 0] && atoms[1]["occupancy"]?.doubleValue == 0.7
              && parts.map { $0["shown"]?.boolValue } == [true, false] && m["result"]?["disorder"]?["hidden"]?.intValue == 1, err(m))
        // √U along the axes: 0.1, 0.2, 0.3 Å; the oxygen's tensor has a negative eigenvalue (0.02 − 0.03).
        let axes = atoms.first?["axes"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        let lengths = axes.count == 9 ? (0..<3).map { k in (axes[3 * k] * axes[3 * k] + axes[3 * k + 1] * axes[3 * k + 1] + axes[3 * k + 2] * axes[3 * k + 2]).squareRoot() } : []
        check("ellipsoids: principal axes", lengths.count == 3 && zip(lengths, [0.1, 0.2, 0.3]).allSatisfy { abs($0 - $1) < 1e-9 }
              && atoms.count == 3 && atoms[1]["axes"] == .null && atoms[2]["u"]?.arrayValue?.count == 1 && atoms[2]["axes"] == nil, err(m))

        let b = await call("crystal.setDisorder", ["docId": .string(id), "show": "component", "component": 1, "assembly": 0])
        let pos = b["result"]?["molecule"]?["atoms"]?.arrayValue?[1]["pos"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        check("crystal.setDisorder component", pos.count == 3 && abs(pos[1] - 6.2) < 1e-9 && b["result"]?["summary"]?["undoName"]?.stringValue == "Show Disorder Components"
              && b["result"]?["summary"]?["bondCount"]?.intValue == 1, err(b))
        let u = await call("doc.undo", ["docId": .string(id)])
        check("disorder: undo", u["result"]?["molecule"] == m["result"], err(u))
        for (name, p) in [("no such assembly", ["show": "all", "assembly": 4] as [String: JSON]), ("unknown choice", ["show": "minor"]), ("no component", ["show": "component"])] {
            var q = p; q["docId"] = .string(id)
            let r = await call("crystal.setDisorder", .object(q))
            check("crystal.setDisorder refuses: \(name)", r["error"]?["code"]?.stringValue == "bad_request", err(r))
        }

        // Console.
        let list = await call("command.execute", ["docId": .string(id), "line": "disorder"])
        check("console disorder", lines(list).first?.contains("* 1 group 1 70 % | 2 group 2 30 %") == true && lines(list).last?.contains("Formula and exports") == true, lines(list).joined(separator: " / "))
        let all = await call("command.execute", ["docId": .string(id), "line": "disorder all"])
        let s = await call("doc.summary", ["docId": .string(id)])
        check("console disorder all", ok(all) && s["result"]?["formula"]?.stringValue == "CNO2" && s["result"]?["bondCount"]?.intValue == 2, lines(all).joined(separator: " / ") + err(s))
        let two = await call("command.execute", ["docId": .string(id), "line": "disorder 2 in 1"])
        check("console disorder 2 in 1", ok(two) && lines(two).first?.contains("3 atoms, CNO") == true, lines(two).joined(separator: " / "))
        for line in ["disorder 5", "disorder all in 9", "ellipsoids 0%", "ellipsoids 200", "ellipsoids maybe"] {
            let r = await call("command.execute", ["docId": .string(id), "line": .string(line)])
            check("console refuses: \(line)", !ok(r), lines(r).joined(separator: " / "))
        }
        _ = await call("command.execute", ["docId": .string(id), "line": "disorder major"])
        let e = await call("command.execute", ["docId": .string(id), "line": "ellipsoids 30%"])
        check("console ellipsoids 30%", e["result"]?["view"]?["ellipsoids"]?["on"]?.boolValue == true && e["result"]?["view"]?["ellipsoids"]?["probability"]?.doubleValue == 0.3
              && lines(e).contains { $0.contains("not positive definite") }, lines(e).joined(separator: " / ") + err(e))

        // What is written is what is shown, and the export dialog says so.
        let cif = await call("doc.export", ["docId": .string(id), "format": "cif"])
        let text = cif["result"]?["text"]?.stringValue ?? ""
        check("disorder: CIF export", text.contains("_atom_site_occupancy") && text.contains("_atom_site_aniso_U_11") && text.contains("O1 O 0.620000") && !text.contains("O2 O"), text)
        let formats = await call("doc.exportFormats", ["docId": .string(id)])
        let notes = formats["result"]?["formats"]?.arrayValue?.filter { ["xyz", "crystalCIF"].contains($0["id"]?.stringValue ?? "") }.compactMap { $0["note"]?.stringValue } ?? []
        check("disorder: export notes", notes.count == 2 && notes.allSatisfy { $0.contains("1 atoms of the others are not") }, notes.joined(separator: " / "))
        _ = await call("doc.close", ["docId": .string(id)])

        // Without any of it.
        let water = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "water.xyz"])
        let wid = water["result"]?["docId"]?.stringValue ?? ""
        let wm = await call("doc.molecule", ["docId": .string(wid)])
        check("disorder: molecules have none", wm["result"]?["disorder"]?.isNull == true && wm["result"]?["atoms"]?.arrayValue?.first?["u"] == nil, err(wm))
        for line in ["disorder", "ellipsoids"] {
            let r = await call("command.execute", ["docId": .string(wid), "line": .string(line)])
            check("console \(line) without data", !ok(r), lines(r).joined(separator: " / "))
        }
        let no = await call("doc.unitHint", ["docId": .string(wid)])
        check("doc.unitHint: Å", no["result"]?["unit"]?.isNull == true, err(no))
        _ = await call("doc.close", ["docId": .string(wid)])

        // Water in nm, two frames: a hint, one undoable step, and the other frame follows.
        let frame = "3\nw\nO 0 0 0.01173\nH 0 0.07572 -0.04692\nH 0 -0.07572 -0.04692\n"
        let nm = await call("doc.openText", ["text": .string(frame + frame), "fileName": "w.xyz"])
        let nid = nm["result"]?["docId"]?.stringValue ?? ""
        let hint = await call("doc.unitHint", ["docId": .string(nid)])
        check("doc.unitHint: nm", hint["result"]?["unit"]?.stringValue == "nm" && hint["result"]?["factor"]?.doubleValue == 10 && nm["result"]?["bondCount"]?.intValue == 0, err(hint))
        let c = await call("doc.convertUnits", ["docId": .string(nid), "from": "nm"])
        func y(_ r: JSON?) -> Double { r?["atoms"]?.arrayValue?[1]["pos"]?.arrayValue?[1].doubleValue ?? 0 }
        let f = await call("doc.molecule", ["docId": .string(nid), "frame": 0])
        check("doc.convertUnits", abs(y(c["result"]?["molecule"]) - 0.7572) < 1e-9 && c["result"]?["summary"]?["bondCount"]?.intValue == 2 && abs(y(f["result"]) - 0.7572) < 1e-9
              && f["result"]?["bonds"]?.arrayValue?.count == 2, err(c) + err(f))
        let again = await call("doc.unitHint", ["docId": .string(nid)])
        check("doc.unitHint: not after converting", again["result"]?["unit"]?.isNull == true, err(again))
        let back = await call("doc.undo", ["docId": .string(nid)])
        let f0 = await call("doc.molecule", ["docId": .string(nid), "frame": 0])
        check("doc.convertUnits undoes", abs(y(back["result"]?["molecule"]) - 0.07572) < 1e-9 && abs(y(f0["result"]) - 0.07572) < 1e-9, err(back))
        let bad = await call("doc.convertUnits", ["docId": .string(nid), "from": "pm"])
        check("doc.convertUnits refuses pm", bad["error"]?["code"]?.stringValue == "bad_request", err(bad))
        _ = await call("doc.close", ["docId": .string(nid)])
    }
}
