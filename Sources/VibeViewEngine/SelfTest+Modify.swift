import Foundation

// `--selftest` checks for Modify Bond / Angle / Dihedral (Methods+Modify.swift): preview leaves the document
// alone, edit.apply modifyGeometry reaches the value in one undo step, geometry.chain orders a selection.

extension SelfTest {
    static func runModify(call: Call, check: Report, err: (JSON) -> String) async {
        let o = await call("doc.openText", ["text": .string(namingEthanolXYZ), "fileName": "modify-ethanol.xyz"])
        let id = o["result"]?["docId"]?.stringValue ?? ""
        let doc: JSON = .string(id)
        // ethanol: C0–C1–O2–H3; C1's hydrogens 7, 8.
        let ch = await call("geometry.chain", ["docId": doc, "atoms": [3, 1, 2, 0]])
        let chain = ch["result"]?["chain"]?.arrayValue?.compactMap(\.intValue) ?? []
        check("geometry.chain orders a bonded selection", chain == [0, 1, 2, 3] || chain == [3, 2, 1, 0], "\(chain) \(err(ch))")
        let pv = await call("geometry.modifyPreview", ["docId": doc, "atoms": [0, 1, 2, 3], "moving": "last", "value": 60])
        let moving = pv["result"]?["moving"]?.arrayValue?.compactMap(\.intValue) ?? []
        let target = pv["result"]?["target"]?.doubleValue ?? .nan
        let pos = pv["result"]?["positions"]?.arrayValue ?? []
        check("geometry.modifyPreview", moving == [3] && abs(target - 60) < 1e-6 && pos.count == 27, "moving \(moving) target \(target) \(err(pv))")
        let m0 = await call("analysis.measure", ["docId": doc, "atoms": [0, 1, 2, 3]])
        let v0 = m0["result"]?["value"]?.doubleValue ?? .nan
        check("geometry.modifyPreview leaves the document", abs(v0 - 60) > 1, "\(v0)")
        let ed = await call("edit.apply", ["docId": doc, "op": ["type": "modifyGeometry", "atoms": [0, 1, 2, 3], "value": 60, "moving": "both"]])
        let m1 = await call("analysis.measure", ["docId": doc, "atoms": [0, 1, 2, 3]])
        check("edit.apply modifyGeometry", abs((m1["result"]?["value"]?.doubleValue ?? 0) - 60) < 1e-6, err(ed))
        _ = await call("doc.undo", ["docId": doc])
        let m2 = await call("analysis.measure", ["docId": doc, "atoms": [0, 1, 2, 3]])
        check("modifyGeometry is one undo step", abs((m2["result"]?["value"]?.doubleValue ?? 0) - v0) < 1e-6, "")
        let bad = await call("edit.apply", ["docId": doc, "op": ["type": "modifyGeometry", "atoms": [0, 1], "value": 0.1]])
        check("modifyGeometry rejects a tiny distance", bad["error"] != nil, "")
        _ = await call("doc.close", ["docId": doc])
    }
}
