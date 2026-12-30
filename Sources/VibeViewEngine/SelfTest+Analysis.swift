import Foundation

// `--selftest` checks for the dipole arrow, the extrema of the potential, the density of states, cube files, measured NMR shifts
// and clipping (Methods+Dipole, +ESPExtrema, +DOS, +Cube, +NMR, RayTracer; MolCommand/AnalysisCommands.swift).

extension SelfTest {
    static func runAnalysis(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String, dataDirectory: String?) async {
        func open(_ text: String, _ name: String) async -> String { await call("doc.openText", ["text": .string(text), "fileName": .string(name)])["result"]?["docId"]?.stringValue ?? "" }
        func run(_ doc: String, _ line: String) async -> (ok: Bool, text: String, view: JSON?, raw: JSON) {
            let r = await call("command.execute", ["docId": .string(doc), "line": .string(line)])
            let x = r["result"]?["results"]?.arrayValue?.first
            return (x?["success"]?.boolValue == true, (x?["messages"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n"), r["result"]?["view"], r)
        }
        func numbers(_ j: JSON?) -> [Double] { (j?.arrayValue ?? []).compactMap(\.doubleValue) }
        func code(_ r: JSON) -> String? { r["error"]?["code"]?.stringValue }
        /// Cosine between a vector and the line from atom `a` to the middle of atoms `b`, in the coordinates the document shows now.
        func along(_ doc: String, _ v: [Double], from a: Int, to b: [Int]) async -> Double {
            let m = await call("doc.molecule", ["docId": .string(doc)])
            let atoms = (m["result"]?["molecule"] ?? m["result"])?["atoms"]?.arrayValue ?? []
            let pos = atoms.map { numbers($0["pos"]) }
            guard v.count == 3, pos.count > max(a, b.max() ?? 0), pos.allSatisfy({ $0.count == 3 }) else { return .nan }
            let d = (0..<3).map { k in b.reduce(0.0) { $0 + pos[$1][k] } / Double(b.count) - pos[a][k] }
            func n(_ x: [Double]) -> Double { x.reduce(0) { $0 + $1 * $1 }.squareRoot() }
            return zip(v, d).reduce(0) { $0 + $1.0 * $1.1 } / (n(v) * n(d))
        }

        // Dipole of water HF/STO-3G: 1.7204 D (io/wfn/w1.log), from O (negative) towards the hydrogens, also after turning the molecule.
        let w = await open(waterWFN, "water.wfn")
        let d1 = await call("analysis.dipole", ["docId": .string(w)])["result"], v1 = numbers(d1?["vector"])
        let c1 = await along(w, v1, from: 0, to: [1, 2])
        check("dipole of water", abs((d1?["magnitude"]?.doubleValue ?? 0) - 1.7204) < 1e-3 && c1 > 0.9999 && d1?["source"]?.stringValue == "wavefunction", "\(v1) cos \(c1)")
        _ = await call("edit.apply", ["docId": .string(w), "op": ["type": "rotateAtoms", "atoms": [0, 1, 2], "axis": [1, 0, 0], "degrees": 90]])
        let d2 = await call("analysis.dipole", ["docId": .string(w)]), v2 = numbers(d2["result"]?["vector"])
        let c2 = await along(w, v2, from: 0, to: [1, 2])
        check("dipole turns with the molecule", c2 > 0.9999 && abs(v2.last ?? 1) < 1e-3, "\(v2) cos \(c2) \(err(d2))")
        let show = await run(w, "dipole show")
        check("console dipole show", show.ok && show.text.contains("1.720 D") && show.view?["dipole"]?["show"]?.boolValue == true, show.text + err(show.raw))
        _ = await call("edit.apply", ["docId": .string(w), "op": ["type": "deleteAtoms", "atoms": [1]]])
        let d3 = await call("analysis.dipole", ["docId": .string(w)])["result"]
        check("no dipole for another structure", d3?["available"]?.boolValue == false && (d3?["reason"]?.stringValue ?? "").contains("not the one"), "\(d3 ?? .null)")
        let xyz = await open(waterXYZ, "water.xyz")
        let none = await run(xyz, "dipole")
        check("console dipole without data", !none.ok && none.text.contains("no dipole moment"), none.text)

        // Extrema of the potential: the console, the request, and what it refuses.
        let e = await open(waterWFN, "water2.wfn")
        let ex = await call("analysis.espExtrema", ["docId": .string(e)]), pts = ex["result"]?["points"]?.arrayValue ?? []
        func atomsOf(_ kind: String) -> Set<Int> { Set(pts.filter { $0["kind"]?.stringValue == kind }.compactMap { $0["atom"]?.intValue }) }
        check("analysis.espExtrema", atomsOf("max").isSuperset(of: [1, 2]) && atomsOf("min").contains(0)
              && pts.allSatisfy { abs(($0["kcal"]?.doubleValue ?? 0) - 627.5095 * ($0["value"]?.doubleValue ?? 1)) < 1e-2 }, err(ex) + "\(pts.count)")
        let exOn = await run(e, "esp extrema on 0.001"), exOff = await run(e, "esp extrema off"), exBad = await run(xyz, "esp extrema")
        check("console esp extrema", exOn.ok && exOn.view?["espExtrema"]?["isovalue"]?.doubleValue == 0.001 && exOn.text.contains("kcal/mol")
              && exOff.view?["espExtrema"]?["show"]?.boolValue == false && !exBad.ok, exOn.text + exBad.text)

        // Density of states: five orbitals in this file, so ten states.
        let dos = await call("analysis.dos", ["docId": .string(e), "partial": "element", "xMin": -600, "xMax": 100, "points": 20000])
        let ch = dos["result"]?["channels"]?.arrayValue?.first
        check("analysis.dos", ch?["states"]?.doubleValue == 10 && ch?["partial"]?.arrayValue?.count == 2 && dos["result"]?["hasShares"]?.boolValue == true
              && dos["result"]?["pointCount"]?.intValue == 20000, err(dos))
        let dosBad = await call("analysis.dos", ["docId": .string(e), "fwhm": -1]), dosNone = await call("analysis.dos", ["docId": .string(xyz)])
        check("analysis.dos refuses", code(dosBad) == "bad_request" && code(dosNone) != nil, err(dosBad) + err(dosNone))

        // Cube files: written, opened again, subtracted (nothing left), and not combined on another grid.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv cube-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func file(_ n: String) -> String { dir.appendingPathComponent(n).path }
        func exists(_ n: String) -> Bool { FileManager.default.fileExists(atPath: file(n)) }
        let a = file("a.cube"), b = file("b.cube")
        let sa = await call("cube.save", ["docId": .string(e), "path": .string(a), "what": ["orbital": 4], "quality": "draft"])
        let head = ((try? String(contentsOfFile: a, encoding: .utf8)) ?? "").split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false)
        check("cube.save orbital", sa["error"] == nil && head.count == 4 && head[2].split(separator: " ").first == "-3", err(sa))
        let sb = await run(e, "cube save \"\(b)\" total")
        check("console cube save", sb.ok && exists("b.cube"), sb.text)
        let cu = await call("doc.open", ["path": .string(a)]), cId = cu["result"]?["docId"]?.stringValue ?? "", vol = cu["result"]?["volumeNames"]?.arrayValue?.first?.stringValue ?? ""
        let zero = await call("cube.combine", ["docId": .string(cId), "a": ["volume": .string(vol)], "b": ["path": .string(a)], "scaleB": -1])
        check("cube.combine a − a", (zero["result"]?["info"]?.stringValue ?? "").hasPrefix("0 to 0") && zero["result"]?["summary"]?["volumeNames"]?.arrayValue?.count == 2, err(cu) + err(zero) + (zero["result"]?["info"]?.stringValue ?? ""))
        let sub = await run(cId, "cube subtract \"\(a)\" \"\(b)\"")
        check("console cube subtract, other grid", !sub.ok && sub.text.contains("not on the same grid"), sub.text)
        let half = await run(cId, "cube scale \"\(a)\" 0.5")
        check("console cube scale", half.ok && (half.view?["volume"]?["show"]?.stringValue ?? "").hasPrefix("0.5"), half.text)
        // Sums stay in the document. AgentPolicy lets agents run them at View & build because no form of them writes a file.
        for line in ["subtract \"\(a)\" \"\(a)\" \"\(file("no.cube"))\"", "add \"\(a)\" \"\(a)\" 1 \"\(file("no.cube"))\"", "scale \"\(a)\" 2 \"\(file("no.cube"))\"", "subtract \"\(a)\" \"\(a)\" 1 1 \"\(file("no.cube"))\""] {
            let r = await run(cId, "cube " + line)
            check("console cube \(line.prefix(8)) writes no file", !r.ok && !exists("no.cube"), r.text)
        }
        for (name, what) in [("orbital 99", ["orbital": 98] as JSON), ("spin of a closed shell", ["density": "spin"]), ("nothing", [:]), ("no volume", ["volume": "x"])] {
            let r = await call("cube.save", ["docId": .string(e), "path": .string(file("no.cube")), "what": what])
            check("cube.save refuses \(name)", r["error"] != nil && !exists("no.cube"), err(r))
        }

        // Clipping: the console, and the ray tracer leaves out what is on the cut side.
        let clip = await run(xyz, "clip x 1.5 flip"), clipBad = await run(xyz, "clip nan")
        check("console clip", clip.ok && clip.view?["clip"]?["axis"]?.stringValue == "x" && clip.view?["clip"]?["position"]?.doubleValue == 1.5
              && clip.view?["clip"]?["flip"]?.boolValue == true && !clipBad.ok, clip.text + clipBad.text)
        let ball = Binary.float32([-2, 0, 0, 1, 1, 0, 0, 1, 2, 0, 0, 1, 1, 0, 0, 1] as [Float])
        func cut(_ c: JSON?) async -> (left: Int, right: Int, raw: JSON) {
            var q: [String: JSON] = ["width": 60, "height": 30, "samples": 1, "aoRays": 0, "background": [0, 0, 0, 0], "spheresB64": .string(ball),
                                     "camera": ["origin": [0, 0, 12], "forward": [0, 0, -1], "up": [0, 1, 0], "orthographic": true, "orthoHalfHeight": 2]]
            q["clip"] = c
            let r = await call("render.rayTrace", .object(q))
            let px = (r["result"]?["rgbaB64"]?.stringValue).flatMap { Data(base64Encoded: $0) }.map { [UInt8]($0) } ?? []
            guard px.count == 7200 else { return (-1, -1, r) }
            return (Int(px[(15 * 60 + 15) * 4 + 3]), Int(px[(15 * 60 + 45) * 4 + 3]), r)
        }
        let whole = await cut(nil), right = await cut(["normal": [1, 0, 0], "constant": 0]), bad = await cut(["normal": [0, 0, 0], "constant": 0])
        check("render.rayTrace clip", whole.left == 255 && whole.right == 255 && right.left == 0 && right.right == 255 && code(bad.raw) == "bad_request",
              "\(whole.left) \(whole.right) | \(right.left) \(right.right) | \(err(bad.raw))")

        guard let data = dataDirectory else { return }
        let base = URL(fileURLWithPath: data)
        // ORCA prints 2.165960 D for this formaldehyde; carbon is the positive end.
        let f = await call("doc.open", ["path": .string(base.appendingPathComponent("io/orca/h2co_tddft.out").path)]), fId = f["result"]?["docId"]?.stringValue ?? ""
        let fm = await call("doc.molecule", ["docId": .string(fId)]), z = ((fm["result"]?["molecule"] ?? fm["result"])?["atoms"]?.arrayValue ?? []).compactMap { $0["z"]?.intValue }
        let fd = await call("analysis.dipole", ["docId": .string(fId)]), fv = numbers(fd["result"]?["vector"])
        if let o = z.firstIndex(of: 8), let c = z.firstIndex(of: 6) {
            let cos = await along(fId, fv, from: o, to: [c])
            check("data: dipole of formaldehyde", abs((fd["result"]?["magnitude"]?.doubleValue ?? 0) - 2.16596) < 2e-3 && cos > 0.999 && fd["result"]?["source"]?.stringValue == "file", "\(fv) cos \(cos) \(err(fd))")
        } else { check("data: dipole of formaldehyde", false, err(f) + err(fm)) }
        // A log whose input orientation is turned against the standard orientation, in which the dipole is printed.
        let log = (try? String(contentsOf: base.appendingPathComponent("io/gaussian/water_optfreq_td.log"), encoding: .utf8)) ?? ""
        var inInput = false
        let turned = log.components(separatedBy: "\n").map { line -> String in
            if line.contains("orientation:") { inInput = line.contains("Input") }
            let t = line.split(separator: " ")
            guard inInput, t.count == 6, let n = Int(t[0]), let el = Int(t[1]), let x = Double(t[3]), let y = Double(t[4]), let zz = Double(t[5]) else { return line }
            return String(format: " %6d %10d %11d     %12.6f%12.6f%12.6f", n, el, 0, zz, y, -x)
        }.joined(separator: "\n")
        let g = await open(turned, "turned.log")
        let gd = await call("analysis.dipole", ["docId": .string(g)]), gc = await along(g, numbers(gd["result"]?["vector"]), from: 0, to: [1, 2])
        check("data: dipole in the standard orientation", turned != log && abs((gd["result"]?["magnitude"]?.doubleValue ?? 0) - 1.7094) < 1e-3 && gc > 0.999, "cos \(gc) \(err(gd))")

        // Ethanol: three ¹H signals (CH3, CH2, OH), each an average over equivalent atoms.
        let n = await call("doc.open", ["path": .string(base.appendingPathComponent("io/orca/ethanol_nmr_sscc.out").path)]), nId = n["result"]?["docId"]?.stringValue ?? ""
        let cmp = await call("analysis.nmrCompare", ["docId": .string(nId), "element": 1, "text": "3.69, 1.22, 2.6"]), pairs = cmp["result"]?["pairs"]?.arrayValue ?? []
        check("data: analysis.nmrCompare", pairs.count == 3 && pairs.compactMap { $0["atoms"]?.arrayValue?.count }.sorted() == [1, 2, 3]
              && pairs.allSatisfy { $0["assigned"]?.boolValue == false } && cmp["result"]?["slope"]?.doubleValue != nil, err(cmp))
        let few = await call("analysis.nmrCompare", ["docId": .string(nId), "element": 1, "text": "3.69"])
        check("data: analysis.nmrCompare too few shifts", code(few) == "bad_request" && err(few).contains("without an atom"), err(few))
    }
}
