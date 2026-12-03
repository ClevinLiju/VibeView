import Foundation

// `--selftest` checks for analysis.symmetryElements and the console `symmetry` command (Methods+Symmetry.swift,
// MolCommand/SymmetryCommand.swift).

extension SelfTest {
    static let symmetryBenzeneXYZ = """
    12
    benzene
    C    1.3900    0.0000    0.0000
    C    0.6950    1.2038    0.0000
    C   -0.6950    1.2038    0.0000
    C   -1.3900    0.0000    0.0000
    C   -0.6950   -1.2038    0.0000
    C    0.6950   -1.2038    0.0000
    H    2.4700    0.0000    0.0000
    H    1.2350    2.1391    0.0000
    H   -1.2350    2.1391    0.0000
    H   -2.4700    0.0000    0.0000
    H   -1.2350   -2.1391    0.0000
    H    1.2350   -2.1391    0.0000
    """

    static func runSymmetry(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String) async {
        func elements(_ xyz: String, _ name: String, tol: Double = 0.1) async -> (JSON, String) {
            let o = await call("doc.openText", ["text": .string(xyz), "fileName": .string(name + ".xyz")])
            let id = o["result"]?["docId"]?.stringValue ?? ""
            return (await call("analysis.symmetryElements", ["docId": .string(id), "tolerance": .number(tol)]), id)
        }
        func symbols(_ r: JSON) -> [String: Int] {
            var c: [String: Int] = [:]
            for e in r["result"]?["elements"]?.arrayValue ?? [] { c[e["symbol"]?.stringValue ?? "?", default: 0] += 1 }
            return c
        }
        let (w, wid) = await elements(waterXYZ, "water")
        let wc = symbols(w)
        let first = w["result"]?["elements"]?.arrayValue?.first
        check("analysis.symmetryElements water C2v", w["result"]?["pointGroup"]?.stringValue == "C2v" && wc == ["C2": 1, "σv": 2]
              && first?["direction"]?.arrayValue?.count == 3 && first?["position"]?.arrayValue?.count == 3
              && (w["result"]?["radius"]?.doubleValue ?? 0) > 0.8 && first?["label"]?.stringValue?.isEmpty == false,
              "\(wc) \(err(w))")
        let (b, _) = await elements(symmetryBenzeneXYZ, "benzene")
        let bc = symbols(b)
        check("analysis.symmetryElements benzene D6h", b["result"]?["pointGroup"]?.stringValue == "D6h"
              && bc["C6"] == 1 && bc["σh"] == 1 && bc["σv"] == 3 && bc["σd"] == 3 && bc["i"] == 1, "\(bc) \(err(b))")
        // console: `symmetry` lists, `symmetry show 1` asks the view to draw element 0, `hide` clears
        let list = await call("command.execute", ["docId": .string(wid), "line": "symmetry"])
        let msgs = list["result"]?["results"]?.arrayValue?.first?["messages"]?.arrayValue?.compactMap { $0["text"]?.stringValue } ?? []
        check("console symmetry", msgs.first?.hasPrefix("C2v") == true && msgs.count == 4 && list["result"]?["view"]?.isNull != false,
              msgs.joined(separator: " | ") + err(list))
        let show = await call("command.execute", ["docId": .string(wid), "line": "symmetry show 1"])
        let v = show["result"]?["view"]?["symmetry"]
        check("console symmetry show", v?["action"]?.stringValue == "show" && v?["elements"]?.arrayValue?.first?.intValue == 0, err(show))
        let hide = await call("command.execute", ["docId": .string(wid), "line": "symmetry hide"])
        check("console symmetry hide", hide["result"]?["view"]?["symmetry"]?["action"]?.stringValue == "hide", err(hide))
    }
}
