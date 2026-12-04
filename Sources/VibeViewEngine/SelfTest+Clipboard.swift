import Foundation

// `--selftest` checks for copy / paste of fragments (Methods+Clipboard.swift): copy the Si(CH3)3 group of
// phenyltrimethylsilane, paste it replacing an H of benzene (one undo step), paste SMILES / XYZ text beside the
// structure, refusal of a non-terminal atom and of text that is no structure.

extension SelfTest {
    static func runClipboard(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String) async {
        func atoms(_ r: JSON) -> [JSON] { r["result"]?["molecule"]?["atoms"]?.arrayValue ?? [] }
        func pos(_ a: JSON) -> [Double] { a["pos"]?.arrayValue?.compactMap(\.doubleValue) ?? [] }
        func dist(_ a: JSON, _ b: JSON) -> Double {
            let p = pos(a), q = pos(b)
            guard p.count == 3, q.count == 3 else { return .nan }
            return ((p[0] - q[0]) * (p[0] - q[0]) + (p[1] - q[1]) * (p[1] - q[1]) + (p[2] - q[2]) * (p[2] - q[2])).squareRoot()
        }
        func benzeneDoc() async -> JSON {
            let n = await call("doc.new", [:])
            let id: JSON = .string(n["result"]?["docId"]?.stringValue ?? "")
            _ = await call("edit.apply", ["docId": id, "op": ["type": "placeFragment", "fragmentId": "benzene"]])
            return id
        }

        // Phenyltrimethylsilane: benzene + the TMS group from the group builder.
        let a = await benzeneDoc()
        let b0 = await call("doc.molecule", ["docId": a])
        let h0 = (b0["result"]?["atoms"]?.arrayValue ?? []).firstIndex { $0["z"]?.intValue == 1 } ?? 6
        let ph = await call("edit.apply", ["docId": a, "op": ["type": "placeGroup", "groupId": "Si.trimethylsilyl", "at": .number(Double(h0))]])
        let pa = atoms(ph)
        let bonds = ph["result"]?["molecule"]?["bonds"]?.arrayValue ?? []
        let si = pa.firstIndex { $0["z"]?.intValue == 14 } ?? -1
        func neighbours(_ i: Int) -> [Int] {
            bonds.compactMap { b -> Int? in
                let x = b["a"]?.intValue ?? -1, y = b["b"]?.intValue ?? -1
                return x == i ? y : (y == i ? x : nil)
            }
        }
        let methyls = neighbours(si).filter { j in neighbours(j).filter { pa[$0]["z"]?.intValue == 1 }.count == 3 }
        check("clipboard: PhSiMe3 built", ph["result"]?["summary"]?["formula"]?.stringValue == "C9H14Si" && methyls.count == 3, err(ph))

        let cp = await call("edit.copyFragment", ["docId": a, "atoms": .array(([si] + methyls).map { .number(Double($0)) })])
        let frag = cp["result"]?["fragment"] ?? .null
        check("edit.copyFragment TMS (hydrogens included, one attachment, molfile + SMILES)",
              cp["result"]?["atomCount"]?.intValue == 13 && cp["result"]?["attachments"]?.intValue == 1
              && frag["attachments"]?.arrayValue?.first?["element"]?.intValue == 6
              && (cp["result"]?["text"]?.stringValue ?? "").contains("V2000")
              && (cp["result"]?["smiles"]?.stringValue ?? "").contains("Si")
              && cp["result"]?["atoms"]?.arrayValue?.count == 13, err(cp))

        // Replace an H of benzene: Si–C 1.87 Å, one undo step.
        let bz = await benzeneDoc()
        let bm = await call("doc.molecule", ["docId": bz])
        let h = (bm["result"]?["atoms"]?.arrayValue ?? []).firstIndex { $0["z"]?.intValue == 1 } ?? 6
        let rp = await call("edit.pasteFragment", ["docId": bz, "fragment": frag, "replaceAtom": .number(Double(h))])
        let ra = atoms(rp)
        let rsi = ra.firstIndex { $0["z"]?.intValue == 14 }
        let rbonds = rp["result"]?["molecule"]?["bonds"]?.arrayValue ?? []
        let host = rsi.flatMap { s in rbonds.compactMap { b -> Int? in
            let x = b["a"]?.intValue ?? -1, y = b["b"]?.intValue ?? -1
            return x == s ? y : (y == s ? x : nil)
        }.first { ra[$0]["z"]?.intValue == 6 && $0 < 11 } }
        let d = (rsi != nil && host != nil) ? dist(ra[rsi!], ra[host!]) : .nan
        var closest = Double.infinity
        for i in 0..<ra.count { for j in (i + 1)..<ra.count where ra[i]["z"]?.intValue == 1 || ra[j]["z"]?.intValue == 1 { closest = min(closest, dist(ra[i], ra[j])) } }
        check("edit.pasteFragment replaces H of benzene by TMS (Si–C 1.87 Å, no clash)",
              rp["result"]?["summary"]?["formula"]?.stringValue == "C9H14Si" && rp["result"]?["newAtoms"]?.arrayValue?.count == 13
              && abs(d - 1.87) < 0.02 && closest > 1.0, "d \(d) closest \(closest) \(err(rp))")
        let un = await call("doc.undo", ["docId": bz])
        check("paste is one undo step", un["result"]?["summary"]?["formula"]?.stringValue == "C6H6", err(un))

        // Text: SMILES (SMILES → 3D offline) and XYZ, added beside the structure.
        let ps = await call("edit.pasteFragment", ["docId": bz, "text": "CCO ethanol", "direction": [0, 1, 0]])
        check("edit.pasteFragment SMILES text", ps["result"]?["summary"]?["formula"]?.stringValue == "C8H12O"
              && ps["result"]?["source"]?.stringValue == "smiles" && ps["result"]?["newAtoms"]?.arrayValue?.count == 9, err(ps))
        let px = await call("edit.pasteFragment", ["docId": bz, "text": .string(waterXYZ)])
        let pxa = atoms(px)
        var sep = Double.infinity
        for i in 0..<min(21, pxa.count) { for j in 21..<pxa.count { sep = min(sep, dist(pxa[i], pxa[j])) } }
        check("edit.pasteFragment XYZ text beside the structure", px["result"]?["summary"]?["formula"]?.stringValue == "C8H14O2"
              && pxa.count == 24 && sep > 2.5, "sep \(sep) \(err(px))")
        // A whole molecule (no attachment point) replacing an H: methane → methyl (toluene).
        let me = await call("edit.pasteFragment", ["docId": bz, "text": "C", "replaceAtom": .number(Double(h))])
        check("edit.pasteFragment whole molecule uses one of its H", me["result"]?["summary"]?["formula"]?.stringValue == "C9H16O2", err(me))

        // Refusals.
        let nt = await call("edit.pasteFragment", ["docId": bz, "fragment": frag, "replaceAtom": 0])
        check("edit.pasteFragment refuses a non-terminal atom", nt["error"]?["code"]?.stringValue == "bad_request"
              && (nt["error"]?["message"]?.stringValue ?? "").contains("terminal"), err(nt))
        let bad = await call("edit.parseFragment", ["text": "this is not a molecule, really"])
        check("edit.parseFragment rejects plain prose", bad["error"] != nil, bad.serialized())
        let pf = await call("edit.parseFragment", ["text": .string(cp["result"]?["text"]?.stringValue ?? "")])
        check("edit.parseFragment reads the copied molfile", pf["result"]?["formula"]?.stringValue == "C3H10Si", err(pf))
    }
}
