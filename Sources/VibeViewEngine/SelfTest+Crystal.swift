import Foundation

// `--selftest` checks for periodic structures (Methods+Crystal.swift, MolCommand/CrystalCommand.swift): POSCAR /
// crystal CIF reading, the molecule JSON `cell`, crystal.supercell / crystal.wrap with undo, the `cell` and
// `supercell` console commands, and writing .cif (P1) / .vasp.

extension SelfTest {
    /// Rock salt, conventional cell (a = 5.64 Å): 4 Na + 4 Cl.
    static let naclPOSCAR = """
    NaCl rock salt
    5.64
    1 0 0
    0 1 0
    0 0 1
    Na Cl
    4 4
    Direct
    0 0 0
    0 0.5 0.5
    0.5 0 0.5
    0.5 0.5 0
    0.5 0 0
    0 0.5 0
    0 0 0.5
    0.5 0.5 0.5
    """

    static func runCrystal(call: Call, check: Report, err: (JSON) -> String, dataDirectory: String?) async {
        let o = await call("doc.openText", ["text": .string(naclPOSCAR), "fileName": "POSCAR"])
        let id = o["result"]?["docId"]?.stringValue ?? ""
        check("crystal: POSCAR text opens", o["result"]?["format"]?.stringValue == "poscar" && o["result"]?["atomCount"]?.intValue == 8, err(o))
        let m = await call("doc.molecule", ["docId": .string(id)])
        let cell = m["result"]?["cell"]
        check("crystal: molecule JSON carries the cell",
              abs((cell?["lengths"]?.arrayValue?.first?.doubleValue ?? 0) - 5.64) < 1e-9
              && abs((cell?["volume"]?.doubleValue ?? 0) - 5.64 * 5.64 * 5.64) < 1e-6
              && abs((cell?["density"]?.doubleValue ?? 0) - 2.164) < 0.005
              && cell?["a"]?.arrayValue?.count == 3 && cell?["angles"]?.arrayValue?.count == 3,
              cell?.serialized() ?? err(m))
        let orders = m["result"]?["bonds"]?.arrayValue?.compactMap { $0["order"]?.doubleValue } ?? []
        check("crystal: no bond orders perceived", orders.allSatisfy { $0 == 1 }, "\(orders.count) bonds")

        // supercell 2×2×2: 64 atoms, cell doubled, one undo step
        let s = await call("crystal.supercell", ["docId": .string(id), "n": [2, 2, 2]])
        let sc = s["result"]?["molecule"]?["cell"]
        check("crystal.supercell 2x2x2", s["result"]?["molecule"]?["atoms"]?.arrayValue?.count == 64
              && abs((sc?["lengths"]?.arrayValue?[2].doubleValue ?? 0) - 11.28) < 1e-9
              && abs((sc?["density"]?.doubleValue ?? 0) - (cell?["density"]?.doubleValue ?? -1)) < 1e-9
              && s["result"]?["summary"]?["undoName"]?.stringValue == "Supercell 2×2×2", err(s))
        let u = await call("doc.undo", ["docId": .string(id)])
        check("crystal: supercell undoes", u["result"]?["molecule"]?["atoms"]?.arrayValue?.count == 8
              && abs((u["result"]?["molecule"]?["cell"]?["lengths"]?.arrayValue?.first?.doubleValue ?? 0) - 5.64) < 1e-9, err(u))
        let bad = await call("crystal.supercell", ["docId": .string(id), "n": [0, 1, 1]])
        check("crystal.supercell rejects 0", bad["error"]?["code"]?.stringValue == "bad_request", err(bad))

        // console
        func lines(_ r: JSON) -> [String] {
            r["result"]?["results"]?.arrayValue?.first?["messages"]?.arrayValue?.compactMap { $0["text"]?.stringValue } ?? []
        }
        let c = await call("command.execute", ["docId": .string(id), "line": "cell"])
        check("console cell", lines(c).first?.hasPrefix("a 5.640  b 5.640  c 5.640 Å") == true && lines(c).count == 2
              && lines(c)[1].contains("density 2.16"), lines(c).joined(separator: " | ") + err(c))
        let hide = await call("command.execute", ["docId": .string(id), "line": "cell hide"])
        check("console cell hide", hide["result"]?["view"]?["unitCell"]?.boolValue == false, err(hide))
        let sup = await call("command.execute", ["docId": .string(id), "line": "supercell 3 1 1"])
        let after = await call("doc.molecule", ["docId": .string(id)])
        check("console supercell 3 1 1", lines(sup).first == "supercell 3×1×1: 24 atoms" && after["result"]?["atoms"]?.arrayValue?.count == 24
              && sup["result"]?["view"]?["fit"]?.boolValue == true, lines(sup).joined(separator: " | ") + err(sup))
        let tooBig = await call("command.execute", ["docId": .string(id), "line": "supercell 21"])
        check("console supercell range", tooBig["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == false, err(tooBig))

        // wrap: move an atom out of the cell (cell edits keep the cell), then wrap it back in
        let moved = await call("edit.apply", ["docId": .string(id), "op": ["type": "moveAtoms", "atoms": [0], "delta": [20, 0, 0]]])
        let w = await call("crystal.wrap", ["docId": .string(id)])
        let xs = w["result"]?["molecule"]?["atoms"]?.arrayValue?.compactMap { $0["pos"]?.arrayValue?.first?.doubleValue } ?? []
        check("crystal.wrap", !xs.isEmpty && xs.allSatisfy { $0 >= -1e-9 && $0 < 3 * 5.64 } && w["result"]?["summary"]?["undoName"]?.stringValue == "Wrap into Cell",
              "\(xs.max() ?? -1) \(err(moved)) \(err(w))")

        // writing: .cif (P1) and .vasp, read back with the cell
        let cif = await call("doc.export", ["docId": .string(id), "format": "cif"])
        let cifText = cif["result"]?["text"]?.stringValue ?? ""
        check("doc.export cif → crystal CIF", cif["result"]?["format"]?.stringValue == "crystalCIF" && cifText.contains("_cell_length_a 16.92000")
              && cifText.contains("'P 1'"), err(cif))
        let ex = await call("doc.exportAs", ["docId": .string(id), "format": "vasp"])
        check("doc.exportAs vasp", ex["result"]?["format"]?.stringValue == "poscar" && (ex["result"]?["text"]?.stringValue ?? "").contains("Direct"), err(ex))
        let fmts = await call("doc.exportFormats", ["docId": .string(id)])
        let ids = fmts["result"]?["formats"]?.arrayValue?.compactMap { $0["id"]?.stringValue } ?? []
        check("export formats list cif and vasp", ids.contains("crystalCIF") && ids.contains("poscar"), ids.joined(separator: ","))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vv-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        for (name, fmt) in [("nacl.cif", "crystalCIF"), ("CONTCAR", "poscar"), ("nacl.xyz", "xyz")] {
            let path = tmp.appendingPathComponent(name).path
            let sv = await call("doc.save", ["docId": .string(id), "path": .string(path)])
            let back = await call("doc.open", ["path": .string(path)])
            let bid = back["result"]?["docId"]?.stringValue ?? ""
            let bm = await call("doc.molecule", ["docId": .string(bid)])
            check("crystal: save + reopen \(name)", sv["result"]?["format"]?.stringValue == fmt && back["result"]?["atomCount"]?.intValue == 24
                  && abs((bm["result"]?["cell"]?["lengths"]?.arrayValue?.first?.doubleValue ?? 0) - 16.92) < 1e-4, err(sv) + err(back))
            _ = await call("doc.close", ["docId": .string(bid)])
        }
        _ = await call("doc.close", ["docId": .string(id)])

        // a molecule has no cell; `cell` says so
        let water = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "water.xyz"])
        let wid = water["result"]?["docId"]?.stringValue ?? ""
        let wm = await call("doc.molecule", ["docId": .string(wid)])
        let wc = await call("command.execute", ["docId": .string(wid), "line": "cell"])
        check("crystal: molecules have no cell", wm["result"]?["cell"]?.isNull == true
              && wc["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == false, err(wc))
        _ = await call("doc.close", ["docId": .string(wid)])

        // files: the P2₁/c CIF expands by symmetry; the PDBx/mmCIF crambin stays a protein
        if let dir = dataDirectory {
            let base = URL(fileURLWithPath: dir)
            let p = base.appendingPathComponent("io/crystal/p21c_test.cif").path
            if FileManager.default.fileExists(atPath: p) {
                let r = await call("doc.open", ["path": .string(p)])
                check("data: crystal CIF P21/c", r["result"]?["format"]?.stringValue == "crystalCIF" && r["result"]?["atomCount"]?.intValue == 10, err(r))
                _ = await call("doc.close", ["docId": .string(r["result"]?["docId"]?.stringValue ?? "")])
            }
            let mm = base.appendingPathComponent("io/mmcif_1crn.cif").path
            if FileManager.default.fileExists(atPath: mm) {
                let r = await call("doc.open", ["path": .string(mm)])
                check("data: mmCIF stays PDBx", r["result"]?["format"]?.stringValue == "pdb" && (r["result"]?["atomCount"]?.intValue ?? 0) > 300, err(r))
                _ = await call("doc.close", ["docId": .string(r["result"]?["docId"]?.stringValue ?? "")])
            }
            let pos = base.appendingPathComponent("io/crystal/POSCAR").path
            if FileManager.default.fileExists(atPath: pos) {
                let r = await call("doc.open", ["path": .string(pos)])
                check("data: POSCAR (no extension)", r["result"]?["format"]?.stringValue == "poscar" && r["result"]?["atomCount"]?.intValue == 8, err(r))
                _ = await call("doc.close", ["docId": .string(r["result"]?["docId"]?.stringValue ?? "")])
            }
        }
    }
}
