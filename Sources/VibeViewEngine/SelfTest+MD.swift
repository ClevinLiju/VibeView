import Foundation
import MolCore
import MolIO

// `--selftest` checks for MD trajectories (Methods+MD.swift): a multi-frame GRO opened as a document and its frames
// read with md.load, an AMBER mdcrd played on a structure, frame batches (raw, whole, aligned), the RMSD / Rg series,
// Use This Frame, the atom-count check, md.probe's topology lookup and the Files listing; with --data, the binary
// XTC / TRR / DCD samples in TestData/io/md.

extension SelfTest {
    /// Four waters drifting and turning in a 20 × 22 × 24 Å box, as GRO frames (nm) and AMBER mdcrd text (Å).
    static func mdWaterFrames(frames: Int) -> (gro: String, mdcrd: String, first: Molecule) {
        var gro = "", mdcrd = "waters written by the VibeView selftest\n"
        var first = Molecule()
        for f in 0..<frames {
            var m = Molecule(title: "water box t= \(Double(f) * 2)")
            var values: [Double] = []
            for w in 0..<4 {
                // Water 4 sits on the +x face: from frame 2 its H atoms are wrapped to the far side of the box (makeWhole joins them).
                let o = Vec3(w == 3 ? 19.7 : Double(w) * 3.1 + 2, 5 + 0.1 * Double(f), 5 + 0.04 * Double(f * w)) + Vec3(0.05, 0, 0.02) * Double(f)
                let ang = 0.2 * Double(f + w)
                var h1 = o + Vec3(0.96 * cos(ang), 0.96 * sin(ang), 0), h2 = o + Vec3(-0.24 * cos(ang), 0.24 * sin(ang), 0.93)
                if w == 3 && f > 0 { if h1.x > 20 { h1.x -= 20 }; if h2.x > 20 { h2.x -= 20 } }
                for (k, p) in [o, h1, h2].enumerated() {
                    var a = Atom(id: m.atoms.count, atomicNumber: k == 0 ? 8 : 1, position: p)
                    a.label = k == 0 ? "OW" : "HW\(k)"
                    m.atoms.append(a)
                    values += [p.x, p.y, p.z]
                }
            }
            m.cell = UnitCell(a: 20, b: 22, c: 24, alpha: 90, beta: 90, gamma: 90)
            gro += GROFormat.write(m, residues: m.atoms.indices.map { ("SOL", $0 / 3 + 1) })
            for (k, v) in values.enumerated() { mdcrd += String(format: "%8.3f", v); if k % 10 == 9 || k == values.count - 1 { mdcrd += "\n" } }
            mdcrd += String(format: "%8.3f%8.3f%8.3f\n", 20.0, 22.0, 24.0)
            if f == 0 { first = m }
        }
        return (gro, mdcrd, first)
    }

    static func runMD(call: Call, check: Report, err: (JSON) -> String, dataDirectory: String?) async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-selftest-md-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (gro, mdcrd, first) = mdWaterFrames(frames: 6)
        let groURL = dir.appendingPathComponent("box.gro"), crdURL = dir.appendingPathComponent("box.mdcrd")
        try? gro.write(to: groURL, atomically: true, encoding: .utf8)
        try? mdcrd.write(to: crdURL, atomically: true, encoding: .utf8)

        // GRO document: the first frame is the structure, md.load reads the frames.
        let o = await call("doc.open", ["path": .string(groURL.path)])
        let id = o["result"]?["docId"]?.stringValue ?? ""
        check("md: GRO opens as a structure", o["result"]?["format"]?.stringValue == "gro" && o["result"]?["atomCount"]?.intValue == 12, err(o))
        let l = await call("md.load", ["docId": .string(id), "path": .string(groURL.path)])
        let info = l["result"]
        check("md: multi-frame GRO loads its frames", info?["loaded"]?.boolValue == true && info?["frames"]?.intValue == 6 && info?["atoms"]?.intValue == 12
              && info?["hasBox"]?.boolValue == true && info?["hasTime"]?.boolValue == true && info?["times"]?.arrayValue?.last?.doubleValue == 10
              && info?["format"]?.stringValue == "gro", info?.serialized() ?? err(l))
        check("md: waters fit on their oxygens", info?["fitKind"]?.stringValue == "heavy" && info?["fitAtoms"]?.intValue == 4, info?.serialized() ?? "")

        // Frames: raw (wrapped), whole (water 4 joined) and aligned.
        func xyz(_ r: JSON) -> [Float] {
            guard let b = r["result"]?["positionsB64"]?.stringValue, let d = Data(base64Encoded: b) else { return [] }
            return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        let raw = await call("md.frames", ["docId": .string(id), "start": 1, "count": 3, "whole": false])
        let rawXYZ = xyz(raw)
        check("md.frames: a batch of raw frames", raw["result"]?["count"]?.intValue == 3 && rawXYZ.count == 3 * 12 * 3, err(raw))
        let whole = xyz(await call("md.frames", ["docId": .string(id), "start": 1, "count": 1, "whole": true]))
        func dist(_ v: [Float], _ i: Int, _ j: Int) -> Float {
            guard v.count >= 3 * max(i, j) + 3 else { return .infinity }
            let dx = v[3 * i] - v[3 * j], dy = v[3 * i + 1] - v[3 * j + 1], dz = v[3 * i + 2] - v[3 * j + 2]
            return (dx * dx + dy * dy + dz * dz).squareRoot()
        }
        check("md.frames: molecules made whole across the box", dist(rawXYZ, 9, 10) > 10 && dist(whole, 9, 10) < 1.2 && dist(whole, 9, 11) < 1.2,
              String(format: "O–H %.2f raw, %.2f whole", dist(rawXYZ, 9, 10), dist(whole, 9, 10)))
        let aligned = xyz(await call("md.frames", ["docId": .string(id), "start": 0, "count": 6, "whole": true, "align": true]))
        // Superposed on frame 1 over the oxygens: their centre no longer moves (it drifts 0.5 Å over the raw frames).
        func oxygenCentre(_ v: [Float], frame f: Int) -> [Float] {
            (0..<3).map { d in [0, 3, 6, 9].reduce(Float(0)) { $0 + v[f * 36 + 3 * $1 + d] } / 4 }
        }
        let shift: Float = aligned.count == 6 * 36 ? zip(oxygenCentre(aligned, frame: 5), oxygenCentre(aligned, frame: 0)).map { abs($0 - $1) }.max() ?? 1 : 1
        check("md.frames: drift removed (oxygens stay put)", aligned.count == 6 * 36 && shift < 1e-3, "centre moved \(shift) Å")

        let rmsd = await call("md.series", ["docId": .string(id), "measure": "rmsd"])
        let ys = rmsd["result"]?["y"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        check("md.series: RMSD from frame 1", ys.count == 6 && ys[0] < 1e-6 && ys[5] > ys[1] && rmsd["result"]?["xLabel"]?.stringValue == "Time (ps)", err(rmsd))
        let rg = await call("md.series", ["docId": .string(id), "measure": "rg"])
        let rgs = rg["result"]?["y"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        check("md.series: radius of gyration", rgs.count == 6 && rgs.allSatisfy { $0 > 3 && $0 < 15 } && rg["result"]?["yLabel"]?.stringValue == "Rg (Å)", err(rg))

        let fm = await call("md.frameMolecule", ["docId": .string(id), "frame": 5, "whole": true])
        let fmAtoms = fm["result"]?["atoms"]?.arrayValue ?? []
        check("md.frameMolecule: frame 6 as a molecule with the box", fmAtoms.count == 12 && fm["result"]?["cell"]?.objectValue != nil, err(fm))
        let bad = await call("md.frameMolecule", ["docId": .string(id), "frame": 6])
        check("md.frameMolecule: frame out of range", bad["error"]?["code"]?.stringValue == "bad_request", err(bad))

        // AMBER mdcrd on the same structure (atom count from the structure), then a wrong-size structure.
        let c = await call("md.load", ["docId": .string(id), "path": .string(crdURL.path)])
        check("md.load: AMBER mdcrd onto the structure", c["result"]?["frames"]?.intValue == 6 && c["result"]?["format"]?.stringValue == "mdcrd"
              && c["result"]?["hasBox"]?.boolValue == true, err(c))
        let small = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "water.xyz"])
        let sid = small["result"]?["docId"]?.stringValue ?? ""
        let mis = await call("md.load", ["docId": .string(sid), "path": .string(crdURL.path)])
        check("md.load: wrong topology is reported", mis["error"]?["code"]?.stringValue == "bad_request", err(mis))
        let none = await call("md.info", ["docId": .string(sid)])
        check("md.info: no trajectory", none["result"]?["loaded"]?.boolValue == false, err(none))
        _ = await call("doc.close", ["docId": .string(sid)])

        // A single-frame GRO has no frames to play.
        let one = dir.appendingPathComponent("one.gro")
        try? GROFormat.write(first).write(to: one, atomically: true, encoding: .utf8)
        let single = await call("md.load", ["docId": .string(id), "path": .string(one.path)])
        check("md.load: single-frame GRO", single["result"]?["loaded"]?.boolValue == false, err(single))

        let closed = await call("md.close", ["docId": .string(id)])
        let after = await call("md.frames", ["docId": .string(id), "start": 0, "count": 1])
        check("md.close", closed["result"] != nil && after["error"]?["code"]?.stringValue == "not_found", err(after))
        _ = await call("doc.close", ["docId": .string(id)])

        // macOS a2142de: a water the file itself splits across the box (frame 1 too). The structure has no O–H1 bond;
        // periodic perception adds it (addedBonds), molecules come out whole, and Use This Frame keeps the bond.
        var split = ""
        for f in 0..<2 {
            var m = Molecule(title: "split water t= \(Double(f))")
            let dx = 0.05 * Double(f)
            for (k, p) in [Vec3(19.7 + dx, 5, 5), Vec3(0.5 + dx, 5, 5), Vec3(19.5 + dx, 5.9, 5)].enumerated() {
                var a = Atom(id: k, atomicNumber: k == 0 ? 8 : 1, position: p); a.label = k == 0 ? "OW" : "HW\(k)"
                m.atoms.append(a)
            }
            m.cell = UnitCell(a: 20, b: 22, c: 24, alpha: 90, beta: 90, gamma: 90)
            split += GROFormat.write(m, residues: m.atoms.indices.map { _ in ("SOL", 1) })
        }
        let splitURL = dir.appendingPathComponent("split.gro")
        try? split.write(to: splitURL, atomically: true, encoding: .utf8)
        let so = await call("doc.open", ["path": .string(splitURL.path)])
        let spid = so["result"]?["docId"]?.stringValue ?? ""
        let sl = await call("md.load", ["docId": .string(spid), "path": .string(splitURL.path)])
        let added = sl["result"]?["addedBonds"]?.arrayValue?.compactMap { $0.arrayValue?.compactMap(\.intValue) } ?? []
        check("md.load: bonds across the periodic box (addedBonds)", added.contains([0, 1]), sl["result"]?.serialized() ?? err(sl))
        let sw = xyz(await call("md.frames", ["docId": .string(spid), "start": 0, "count": 2, "whole": true]))
        check("md.frames: a molecule the file splits is made whole", dist(sw, 0, 1) < 1.0 && sw.count == 18 && dist(Array(sw[9...]), 0, 1) < 1.0,
              String(format: "O–H1 %.2f", dist(sw, 0, 1)))
        let sfm = await call("md.frameMolecule", ["docId": .string(spid), "frame": 0, "whole": true])
        let sb = sfm["result"]?["bonds"]?.arrayValue ?? []
        check("md.frameMolecule: the bond across the box is kept", sb.count == 2, err(sfm))
        _ = await call("doc.close", ["docId": .string(spid)])

        // Binary samples (TestData/io/md): XTC, TRR and DCD of the same waters, found from the trajectory.
        guard let data = dataDirectory else { return }
        let md = URL(fileURLWithPath: data).appendingPathComponent("io/md")
        let xtc = md.appendingPathComponent("water_box.xtc")
        guard FileManager.default.fileExists(atPath: xtc.path) else { return }
        let probe = await call("md.probe", ["path": .string(xtc.path)])
        check("data: md.probe finds the topology", probe["result"]?["format"]?.stringValue == "xtc" && probe["result"]?["atomCount"]?.intValue == 30
              && (probe["result"]?["topology"]?.stringValue ?? "").hasSuffix("water_box.gro") && probe["result"]?["topologyAtoms"]?.intValue == 30, err(probe))
        let top = await call("doc.open", ["path": .string(md.appendingPathComponent("water_box.gro").path)])
        let tid = top["result"]?["docId"]?.stringValue ?? ""
        for name in ["water_box.xtc", "water_box.trr", "water_box.dcd"] {
            let r = await call("md.load", ["docId": .string(tid), "path": .string(md.appendingPathComponent(name).path)])
            check("data: \(name)", r["result"]?["frames"]?.intValue == 5 && r["result"]?["atoms"]?.intValue == 30 && r["result"]?["hasBox"]?.boolValue == true, err(r))
        }
        let thin = await call("md.load", ["docId": .string(tid), "path": .string(xtc.path), "every": 2])
        check("data: every 2nd frame", thin["result"]?["frames"]?.intValue == 3 && thin["result"]?["stride"]?.intValue == 2, err(thin))
        let list = await call("files.list", ["folder": .string(md.path)])
        let names = list["result"]?["entries"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        check("data: Files lists trajectories", ["water_box.xtc", "water_box.dcd", "water_box.gro"].allSatisfy(names.contains), names.joined(separator: ", "))
        _ = await call("doc.close", ["docId": .string(tid)])
    }
}
