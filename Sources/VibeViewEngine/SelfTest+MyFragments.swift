import Foundation

// `--selftest` checks for My Fragments (Methods+MyFragments.swift), in a scratch folder: save a structure through one
// selected hydrogen, a SMILES fragment, list (a corrupt file is skipped), rename, preview and set the attachment
// point, place a saved fragment on a structure, delete; built-in fragments carry an icon sketch with a stub.

extension SelfTest {
    static func runMyFragments(call: Call, check: Report, err: (JSON) -> String) async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-selftest-fragments-\(UUID().uuidString)", isDirectory: true)
        MyFragmentFiles.directoryOverride = dir
        defer { MyFragmentFiles.directoryOverride = nil; try? FileManager.default.removeItem(at: dir) }

        let lib = await call("build.fragments", [:])
        let firstSketch = lib["result"]?["fragments"]?.arrayValue?.first?["sketch"]
        check("fragments: built-in icon sketch", (firstSketch?["nodes"]?.arrayValue?.count ?? 0) > 0 && firstSketch?["stub"]?["x"]?.doubleValue != nil, err(lib))

        // Ethanol from SMILES; select the O–H hydrogen: the whole structure, attached through O.
        let built = await call("structure.fromSMILES", ["smiles": "CCO", "target": "new"])
        let docId: JSON = .string(built["result"]?["summary"]?["docId"]?.stringValue ?? "")
        let mol = await call("doc.molecule", ["docId": docId])
        let atoms = mol["result"]?["atoms"]?.arrayValue ?? []
        let bonds = mol["result"]?["bonds"]?.arrayValue ?? []
        let o = atoms.firstIndex { $0["z"]?.intValue == 8 } ?? -1
        let oh = bonds.compactMap { b -> Int? in
            let x = b["a"]?.intValue ?? -1, y = b["b"]?.intValue ?? -1
            let other = x == o ? y : (y == o ? x : -1)
            return other >= 0 && atoms[other]["z"]?.intValue == 1 ? other : nil
        }.first ?? -1
        check("fragments: ethanol built", atoms.count == 9 && oh >= 0, err(built).isEmpty ? err(mol) : err(built))
        let saved = await call("fragments.save", ["docId": docId, "atoms": [.number(Double(oh))], "name": "Ethoxy"])
        let f = saved["result"]?["fragment"]
        let fid = f?["id"]?.stringValue ?? ""
        let fAtoms = f?["molecule"]?["atoms"]?.arrayValue ?? []
        let fAnchor = f?["anchor"]?.intValue ?? -1
        let anchorZ = fAnchor >= 0 && fAnchor < fAtoms.count ? fAtoms[fAnchor]["z"]?.intValue : nil
        check("fragments.save through one H", fid.hasPrefix("user-") && anchorZ == 8 && f?["molecule"]?["atoms"]?.arrayValue?.count == 9
              && FileManager.default.fileExists(atPath: dir.appendingPathComponent(fid + ".json").path), err(saved))

        let smi = await call("fragments.fromSmiles", ["smiles": "CC(C)(C)OC(=O)", "name": "Boc"])
        check("fragments.fromSmiles", smi["result"]?["fragment"]?["name"]?.stringValue == "Boc", err(smi))
        let bad = await call("fragments.fromSmiles", ["smiles": "O=C=O"])
        check("fragments.fromSmiles refuses a structure with no hydrogen", bad["error"]?["code"]?.stringValue == "bad_request", err(bad))

        try? Data("{\"version\":1,\"id\":\"../evil\"}".utf8).write(to: dir.appendingPathComponent("junk.json"))
        let list = await call("fragments.list", [:])
        let names = list["result"]?["fragments"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        check("fragments.list (sorted, junk skipped)", names == ["Boc", "Ethoxy"], "\(names) \(err(list))")

        let rn = await call("fragments.rename", ["id": .string(fid), "name": "Ethanol (O)"])
        check("fragments.rename", rn["result"]?["fragment"]?["name"]?.stringValue == "Ethanol (O)", err(rn))

        // Move the attachment to a carbon: preview writes nothing, then set.
        let cands = rn["result"]?["fragment"]?["candidates"]?.arrayValue ?? []
        let c = cands.first { $0["label"]?.stringValue?.hasPrefix("C") == true }?["atom"]?.intValue ?? -1
        let pv = await call("fragments.setAnchor", ["id": .string(fid), "anchor": .number(Double(c)), "preview": true])
        let after = await call("fragments.list", [:])
        let stored = after["result"]?["fragments"]?.arrayValue?.first { $0["id"]?.stringValue == fid }
        check("fragments.setAnchor preview", cands.count == 3 && pv["result"]?["fragment"]?["anchor"]?.intValue == c && stored?["anchor"]?.intValue != c, err(pv))
        let sa = await call("fragments.setAnchor", ["id": .string(fid), "anchor": .number(Double(c))])
        let sk = sa["result"]?["fragment"]?["sketch"]
        check("fragments.setAnchor", sa["result"]?["fragment"]?["anchor"]?.intValue == c && sk?["stub"]?["anchor"]?.intValue != nil, err(sa))
        let noH = await call("fragments.setAnchor", ["id": .string(fid), "anchor": .number(Double(f?["leaving"]?.intValue ?? 0))])
        check("fragments.setAnchor refuses a hydrogen", noH["error"] != nil, "")

        // Place it on a hydrogen of benzene.
        let b = await call("doc.new", [:])
        let bid: JSON = .string(b["result"]?["docId"]?.stringValue ?? "")
        _ = await call("edit.apply", ["docId": bid, "op": ["type": "placeFragment", "fragmentId": "benzene"]])
        let bm = await call("doc.molecule", ["docId": bid])
        let h = (bm["result"]?["atoms"]?.arrayValue ?? []).firstIndex { $0["z"]?.intValue == 1 } ?? 6
        let placed = await call("edit.apply", ["docId": bid, "op": ["type": "placeFragment", "fragmentId": .string(fid), "at": .number(Double(h))]])
        check("fragments: place a saved fragment", placed["result"]?["summary"]?["formula"]?.stringValue == "C8H10O", placed["result"]?["summary"]?["formula"]?.stringValue ?? err(placed))

        // The file under another name (renamed in Explorer, or a colleague's): still this fragment, in the same file.
        let other = MyFragmentFiles.directory.appendingPathComponent("from a colleague.json")
        try? FileManager.default.moveItem(at: MyFragmentFiles.url(fid), to: other)
        let rn2 = await call("fragments.rename", ["id": .string(fid), "name": "Ethanol (moved)"])
        check("fragments: a file under another name", rn2["result"]?["fragment"]?["name"]?.stringValue == "Ethanol (moved)"
              && FileManager.default.fileExists(atPath: other.path) && !FileManager.default.fileExists(atPath: MyFragmentFiles.url(fid).path), err(rn2))
        let del = await call("fragments.delete", ["id": .string(fid)])
        let left = await call("fragments.list", [:])
        check("fragments.delete", del["result"]?["deleted"]?.boolValue == true && left["result"]?["fragments"]?.arrayValue?.count == 1, err(del))
        // A file copied in the folder is another fragment.
        let one = left["result"]?["fragments"]?.arrayValue?.first?["id"]?.stringValue ?? ""
        try? FileManager.default.copyItem(at: MyFragmentFiles.url(one), to: MyFragmentFiles.directory.appendingPathComponent("a copy.json"))
        func listed() async -> [(id: String, name: String)] {
            ((await call("fragments.list", [:]))["result"]?["fragments"]?.arrayValue ?? []).map { ($0["id"]?.stringValue ?? "", $0["name"]?.stringValue ?? "") }
        }
        let copy = await listed().first { $0.id != one }?.id ?? ""
        _ = await call("fragments.rename", ["id": .string(copy), "name": "The copy"])
        let both = await listed()
        _ = await call("fragments.delete", ["id": .string(copy)])
        let remaining = await listed().map(\.id)
        check("fragments: a copied file", both.count == 2 && both.first { $0.id == one }?.name != "The copy" && both.first { $0.id == copy }?.name == "The copy"
              && remaining == [one], "\(both), then \(remaining)")
        let evil = await call("fragments.delete", ["id": "../settings"])
        check("fragments.delete refuses a path", evil["error"]?["code"]?.stringValue == "bad_request", err(evil))
    }
}
