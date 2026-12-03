import Foundation

// `--selftest` checks for overlay layers (Methods+Layers.swift): an XYZ ensemble loads as one layer per frame and
// aligns on the structure through the bond graph (shuffled atom order, rotated) with RMSD ≈ 0; layer.add / list /
// reset / remove; layer.rmsd without adding; frames of a trajectory document as layers; mismatches are reported.

extension SelfTest {
    /// Ethanol in shuffled atom order, rotated 90° about z and shifted (the reference is `namingEthanolXYZ`).
    static func layerEnsembleXYZ() -> String {
        let lines = namingEthanolShuffledXYZ.split(separator: "\n").dropFirst(2)
        var rotated: [String] = []
        for l in lines {
            let f = l.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count == 4, let x = Double(f[1]), let y = Double(f[2]), let z = Double(f[3]) else { continue }
            rotated.append(String(format: "%@ %.6f %.6f %.6f", String(f[0]), -y + 3, x - 1, z + 0.5))
        }
        return namingEthanolShuffledXYZ + "\n" + "9\nrotated\n" + rotated.joined(separator: "\n") + "\n"
    }

    static func runLayers(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String) async {
        let o = await call("doc.openText", ["text": .string(namingEthanolXYZ), "fileName": "layers-ethanol.xyz"])
        let doc: JSON = .string(o["result"]?["docId"]?.stringValue ?? "")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-selftest-layers-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("conformers.xyz")
        try? layerEnsembleXYZ().write(to: file, atomically: true, encoding: .utf8)

        // XYZ ensemble → one layer per frame, aligned through the bond graph.
        let ld = await call("layer.load", ["docId": doc, "path": .string(file.path), "atoms": "all"])
        let ls = ld["result"]?["layers"]?.arrayValue ?? []
        let rmsds = ls.compactMap { $0["fit"]?["rmsd"]?.doubleValue }
        check("layer.load ensemble", ls.count == 2 && ld["result"]?["ensemble"]?.boolValue == true
              && ls.first?["name"]?.stringValue == "conformers #1", "\(ls.count) layers \(err(ld))")
        check("layer.load aligns shuffled + rotated (RMSD 0, matched by bonds)",
              rmsds.count == 2 && rmsds.allSatisfy { $0 < 1e-4 }
              && ls.allSatisfy { $0["fit"]?["reordered"]?.boolValue == true && $0["fit"]?["matched"]?.intValue == 9 },
              "rmsd \(rmsds) \(ls.first?["fit"]?.serialized() ?? "")")
        // The aligned coordinates sit on the reference: atom 3 of the shuffled file (a C) is the reference's C1 (0, 0.5526, 0).
        let p = ls.last?["molecule"]?["atoms"]?.arrayValue?[3]["pos"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        check("layer.load returns aligned coordinates", p.count == 3 && abs(p[0]) < 1e-3 && abs(p[1] - 0.5526) < 1e-3 && abs(p[2]) < 1e-3, "\(p)")

        // Order-only matching can't pair a shuffled file.
        let id0 = ls.first?["layerId"] ?? .null
        let ord = await call("layer.align", ["docId": doc, "layerId": id0, "matching": "order"])
        let ol = ord["result"]?["layers"]?.arrayValue?.first
        check("layer.align matching order reports the mismatch", ol?["fit"] == .null && (ol?["problem"]?.stringValue ?? "").contains("can't align"),
              ol?["problem"]?.stringValue ?? err(ord))
        let heavy = await call("layer.align", ["docId": doc, "atoms": "heavy"])
        let hl = heavy["result"]?["layers"]?.arrayValue ?? []
        check("layer.align heavy atoms (all layers)", hl.count == 2 && hl.allSatisfy { $0["fit"]?["matched"]?.intValue == 3 && ($0["fit"]?["rmsd"]?.doubleValue ?? 1) < 1e-4 }
              && heavy["result"]?["aligned"]?.intValue == 2, err(heavy))

        // Snapshot, reset, list, remove.
        let snap = await call("layer.add", ["docId": doc])
        check("layer.add snapshot", snap["result"]?["layer"]?["name"]?.stringValue == "Snapshot 1"
              && snap["result"]?["layer"]?["atomCount"]?.intValue == 9, err(snap))
        let rs = await call("layer.reset", ["docId": doc, "layerId": ls.last?["layerId"] ?? .null])
        let rp = rs["result"]?["layer"]?["molecule"]?["atoms"]?.arrayValue?[3]["pos"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        check("layer.reset restores file coordinates", rs["result"]?["layer"]?["fit"] == .null && rp.count == 3 && abs(rp[0] - (-0.5526 + 3)) < 1e-3, "\(rp) \(err(rs))")
        let list = await call("layer.list", ["docId": doc])
        check("layer.list", list["result"]?["layers"]?.arrayValue?.count == 3, err(list))
        let rm = await call("layer.remove", ["docId": doc, "layerId": id0])
        check("layer.remove", rm["result"]?["layers"]?.arrayValue?.count == 2, err(rm))
        let rmAll = await call("layer.remove", ["docId": doc, "all": true])
        check("layer.remove all", rmAll["result"]?["layers"]?.arrayValue?.isEmpty == true, err(rmAll))

        // layer.rmsd: a file (first structure) without adding a layer; a different molecule is refused.
        let r1 = await call("layer.rmsd", ["docId": doc, "path": .string(file.path)])
        check("layer.rmsd file", (r1["result"]?["rmsd"]?.doubleValue ?? 1) < 1e-4 && r1["result"]?["method"]?.stringValue == "connectivity"
              && r1["result"]?["positions"]?.arrayValue?.count == 27, err(r1))
        let water = dir.appendingPathComponent("water.xyz")
        try? waterXYZ.write(to: water, atomically: true, encoding: .utf8)
        let r2 = await call("layer.rmsd", ["docId": doc, "path": .string(water.path)])
        check("layer.rmsd refuses a different molecule", r2["error"]?["code"]?.stringValue == "bad_request", err(r2))
        let wl = await call("layer.load", ["docId": doc, "path": .string(water.path)])
        let wf = wl["result"]?["layers"]?.arrayValue?.first
        check("layer.load keeps an unalignable layer (with the problem)", wf?["fit"] == .null && wf?["problem"]?.stringValue != nil, err(wl))
        _ = await call("doc.close", ["docId": doc])

        // A trajectory document's frames as layers.
        let t = await call("doc.openText", ["text": .string(layerEnsembleXYZ()), "fileName": "traj.xyz"])
        let tdoc: JSON = .string(t["result"]?["docId"]?.stringValue ?? "")
        let fr = await call("layer.addFrames", ["docId": tdoc, "frames": "first"])
        let fl = fr["result"]?["layers"]?.arrayValue ?? []
        check("layer.addFrames", fl.count == 1 && fl.first?["name"]?.stringValue == "Frame 1"
              && (fl.first?["fit"]?["rmsd"]?.doubleValue ?? 1) < 1e-4, err(fr))
        let bad = await call("layer.addFrames", ["docId": tdoc, "frames": [7]])
        check("layer.addFrames out of range", bad["error"]?["code"]?.stringValue == "not_found", err(bad))
        _ = await call("doc.close", ["docId": tdoc])
    }
}
