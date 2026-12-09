import Foundation

// `--selftest` checks for the Coordinates tab ▸ XYZ: xyztext.get / .parse / .apply (Methods+XYZText.swift).

extension SelfTest {
    static func runXYZText(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String) async {
        let w = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "water.xyz"])
        let id = w["result"]?["docId"]?.stringValue ?? ""
        let g = await call("xyztext.get", ["docId": .string(id)])
        let text = g["result"]?["text"]?.stringValue ?? ""
        check("xyztext.get", text.hasPrefix("3\n") && g["result"]?["editable"]?.boolValue == true
              && g["result"]?["atomCount"]?.intValue == 3, err(g))

        let ok = await call("xyztext.parse", ["text": .string(text)])
        check("xyztext.parse ok", ok["result"]?["ok"]?.boolValue == true && ok["result"]?["atomCount"]?.intValue == 3, err(ok))
        let bad = await call("xyztext.parse", ["text": "3\nwater\nO 0 0 0\nH 0 abc 0\nH 0 1 0"])
        check("xyztext.parse reports the line", bad["result"]?["ok"]?.boolValue == false
              && bad["result"]?["error"]?["line"]?.intValue == 4
              && bad["result"]?["error"]?["text"]?.stringValue?.hasPrefix("Line 4: ") == true, err(bad))

        // Same atoms: positions only, one undo step.
        let moved = text.replacingOccurrences(of: "0.757200", with: "0.800000")
        let a = await call("xyztext.apply", ["docId": .string(id), "text": .string(moved)])
        let y1 = a["result"]?["molecule"]?["atoms"]?.arrayValue?[1]["pos"]?.arrayValue?[1].doubleValue ?? 0
        check("xyztext.apply positions", a["result"]?["mode"]?.stringValue == "positions" && abs(y1 - 0.8) < 1e-9
              && a["result"]?["summary"]?["undoName"]?.stringValue == "Edit Coordinates", err(a))
        // An extra line: rebuilt, bonds perceived.
        let r = await call("xyztext.apply", ["docId": .string(id), "text": .string(text + "H 0 0 1.1\n")])
        check("xyztext.apply replace", r["result"]?["mode"]?.stringValue == "replace"
              && r["result"]?["molecule"]?["atoms"]?.arrayValue?.count == 4
              && (r["result"]?["molecule"]?["bonds"]?.arrayValue?.count ?? 0) >= 2, err(r))
        _ = await call("doc.undo", ["docId": .string(id)])
        let u = await call("doc.molecule", ["docId": .string(id)])
        check("xyztext.apply undo", u["result"]?["atoms"]?.arrayValue?.count == 3, err(u))
        let n = await call("xyztext.apply", ["text": .string(text), "newDocument": true])
        check("xyztext.apply new document", n["result"]?["mode"]?.stringValue == "new" && n["result"]?["docId"]?.stringValue != id
              && n["result"]?["molecule"]?["bonds"]?.arrayValue?.count == 2, err(n))
        let e = await call("xyztext.apply", ["docId": .string(id), "text": "O 0 0"])
        check("xyztext.apply bad text -> parse_error", e["error"]?["code"]?.stringValue == "parse_error", err(e))
    }
}
