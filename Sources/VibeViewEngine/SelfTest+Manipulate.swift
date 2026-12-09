import Foundation

// `--selftest` checks for the tool cards (Methods+Manipulate.swift): Shift's edit.apply manipulate (one undo step,
// empty selection = everything, a missing centre atom falls back), alignPrincipalAxes, Pick's selection.grow /
// fragments / parse ("1-5, 8" accepted, bad specs give a readable error).

extension SelfTest {
    static func runManipulate(call: Call, check: Report, err: (JSON) -> String) async {
        let o = await call("doc.openText", ["text": .string(namingEthanolXYZ), "fileName": "manipulate-ethanol.xyz"])
        let doc: JSON = .string(o["result"]?["docId"]?.stringValue ?? "")
        func positions() async -> [[Double]] {
            let r = await call("doc.molecule", ["docId": doc])
            return (r["result"]?["atoms"]?.arrayValue ?? []).map { a in
                (a["position"]?.arrayValue ?? a["pos"]?.arrayValue ?? []).compactMap(\.doubleValue)
            }
        }
        let p0 = await positions()
        check("manipulate: document read", p0.count == 9 && p0.allSatisfy { $0.count == 3 }, "\(p0.count)")
        let ed = await call("edit.apply", ["docId": doc, "op": ["type": "manipulate", "atoms": [0], "translate": [1, 2, 3]]])
        let p1 = await positions()
        let moved = p1.count == 9 && zip(zip(p1[0], p0[0]).map { $0 - $1 }, [1.0, 2, 3]).allSatisfy { abs($0 - $1) < 1e-9 }
            && p1[1...].elementsEqual(p0[1...])
        check("edit.apply manipulate translates only the given atoms", moved, err(ed))
        _ = await call("doc.undo", ["docId": doc])
        check("manipulate is one undo step", await positions() == p0, "")
        _ = await call("edit.apply", ["docId": doc, "op": ["type": "manipulate", "atoms": [], "translate": [0, 0, 1]]])
        let p2 = await positions()
        check("manipulate with no atoms moves everything", p2.count == 9 && zip(p2, p0).allSatisfy { abs($0[2] - $1[2] - 1) < 1e-9 }, "")
        _ = await call("doc.undo", ["docId": doc])
        let rot = await call("edit.apply", ["docId": doc, "op": ["type": "manipulate", "rotate": [0, 0, 90], "centre": "atom", "atom": 99]])
        check("manipulate about a missing atom falls back to the centroid", rot["error"] == nil, err(rot))
        _ = await call("doc.undo", ["docId": doc])
        let bad = await call("edit.apply", ["docId": doc, "op": ["type": "manipulate", "centre": "moon"]])
        check("manipulate rejects an unknown centre", bad["error"] != nil, "")
        let al = await call("edit.apply", ["docId": doc, "op": ["type": "alignPrincipalAxes"]])
        let pa = await positions()
        let com = pa.isEmpty ? [9.0] : (0..<3).map { k in pa.map { $0[k] }.reduce(0, +) / Double(pa.count) }
        check("edit.apply alignPrincipalAxes", al["error"] == nil && pa.allSatisfy { $0.allSatisfy(\.isFinite) } && com.allSatisfy { abs($0) < 0.5 }, err(al))
        _ = await call("doc.undo", ["docId": doc])
        _ = await call("edit.apply", ["docId": doc, "op": ["type": "centerAtOrigin"]])
        let pc = await positions()
        let cen = pc.isEmpty ? [9.0] : (0..<3).map { k in pc.map { $0[k] }.reduce(0, +) / Double(pc.count) }
        check("edit.apply centerAtOrigin", cen.allSatisfy { abs($0) < 1e-9 }, "\(cen)")
        _ = await call("doc.undo", ["docId": doc])

        // ethanol (namingEthanolXYZ): C0–C1–O2–H3, H4-6 on C0, H7-8 on C1
        let g = await call("selection.grow", ["docId": doc, "atoms": [2]])
        check("selection.grow", g["result"]?["atoms"]?.arrayValue?.compactMap(\.intValue) == [1, 2, 3], err(g))
        let f = await call("selection.fragments", ["docId": doc, "atoms": [3]])
        check("selection.fragments", f["result"]?["atoms"]?.arrayValue?.count == 9, err(f))
        let s = await call("selection.parse", ["docId": doc, "spec": "1-3, 5"])
        check("selection.parse '1-3, 5'", s["result"]?["atoms"]?.arrayValue?.compactMap(\.intValue) == [0, 1, 2, 4], err(s))
        let e = await call("selection.parse", ["docId": doc, "spec": "1-3 8)"])
        let msg = e["error"]?["message"]?.stringValue ?? ""
        check("selection.parse readable error", !msg.isEmpty && !msg.contains("CommandError"), msg)
        _ = await call("doc.close", ["docId": doc])
    }
}
