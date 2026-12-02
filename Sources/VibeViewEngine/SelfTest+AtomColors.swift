import Foundation

// Per-atom colours over RPC: `setAtomColor` sets, survives a deletion and undo, and resets.

extension SelfTest {
    static func runAtomColors(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String) async {
        let o = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "colour-water.xyz"])
        let id = o["result"]?["docId"]?.stringValue ?? ""
        func colors(_ r: JSON) -> [JSON] { (r["result"]?["molecule"]?["atoms"]?.arrayValue ?? []).map { $0["color"] ?? .null } }
        let set = await call("edit.apply", ["docId": .string(id), "op": ["type": "setAtomColor", "atoms": [2], "color": "#ff0000"]])
        let c = colors(set)
        check("atom colour: set", c.count == 3 && c[2].arrayValue?.first?.doubleValue == 1 && c[0].isNull, err(set))
        let byEl = await call("edit.apply", ["docId": .string(id), "op": ["type": "setAtomColor", "element": 1, "color": [0, 0.5, 1]]])
        let c2 = colors(byEl)
        check("atom colour: every H", c2.count == 3 && c2[0].isNull && c2[1].arrayValue?[2].doubleValue == 1 && c2[2].arrayValue?[2].doubleValue == 1, err(byEl))
        let del = await call("edit.apply", ["docId": .string(id), "op": ["type": "deleteAtoms", "atoms": [1]]])
        let c3 = colors(del)
        check("atom colour: follows deletion", c3.count == 2 && c3[1].arrayValue?[1].doubleValue == 0.5, err(del))
        let undo = await call("doc.undo", ["docId": .string(id)])
        let m = await call("doc.molecule", ["docId": .string(id)])
        let c4 = (m["result"]?["atoms"]?.arrayValue ?? m["result"]?["molecule"]?["atoms"]?.arrayValue ?? []).map { $0["color"] ?? .null }
        check("atom colour: undo restores", c4.count == 3 && !c4[1].isNull, err(undo) + err(m))
        let reset = await call("edit.apply", ["docId": .string(id), "op": ["type": "setAtomColor", "color": .null]])
        check("atom colour: reset all", colors(reset).allSatisfy(\.isNull), err(reset))
    }
}
