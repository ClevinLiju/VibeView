import Foundation

// `--selftest` checks for circular dichroism and conformer averages: analysis.spectrum (vcd, ecd, shift, ensemble),
// analysis.populations and analysis.nmr with an ensemble (Methods+Spectra.swift, Methods+Ensemble.swift).

extension SelfTest {
    static func runSpectra(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String, dataDirectory: String?) async {
        guard let dir = dataDirectory else { return }
        let base = URL(fileURLWithPath: dir)
        func open(_ path: String) async -> String {
            let r = await call("doc.open", ["path": .string(base.appendingPathComponent(path).path)])
            return r["result"]?["docId"]?.stringValue ?? ""
        }
        func ys(_ j: JSON?) -> [Double] {
            guard let d = Data(base64Encoded: j?.stringValue ?? "") else { return [] }
            return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }.map(Double.init)
        }
        func refused(_ r: JSON, _ text: String) -> Bool { r["error"]?["message"]?.stringValue?.contains(text) == true }

        var ids: [String] = []
        for k in 1...3 { ids.append(await open("io/gaussian/synthetic_vcd_ecd_nmr_\(k).log")) }
        let docIds = JSON.array(ids.map { .string($0) })
        let sum = await call("doc.summary", ["docId": .string(ids[0])])
        check("doc.summary hasVCD, hasECD", sum["result"]?["hasVCD"]?.boolValue == true && sum["result"]?["hasECD"]?.boolValue == true, err(sum))

        // One output: signs, gauges, the mirror image, the energy shift.
        let vcd = await call("analysis.spectrum", ["docId": .string(ids[0]), "kind": "vcd", "points": 401])
        let first = vcd["result"]?["sticks"]?.arrayValue?.first?["height"]?.doubleValue ?? 0
        let mirror = await call("analysis.spectrum", ["docId": .string(ids[0]), "kind": "vcd", "points": 401, "enantiomer": true])
        check("analysis.spectrum vcd", first > 0 && mirror["result"]?["sticks"]?.arrayValue?.first?["height"]?.doubleValue == -first
              && vcd["result"]?["xAxisReversed"]?.boolValue == true && ys(vcd["result"]?["yB64"]).count == 401, err(vcd) + err(mirror))
        let ecd = await call("analysis.spectrum", ["docId": .string(ids[1]), "kind": "ecd", "axis": "energyEV"])
        let shifted = await call("analysis.spectrum", ["docId": .string(ids[1]), "kind": "ecd", "axis": "energyEV", "gauge": "velocity", "shift": -0.5])
        let e0 = ecd["result"]?["sticks"]?.arrayValue?.first?["x"]?.doubleValue ?? 0
        let e1 = shifted["result"]?["sticks"]?.arrayValue?.first?["x"]?.doubleValue ?? 0
        check("analysis.spectrum ecd", abs(e0 - 7.72) < 1e-6 && abs(e1 - 7.22) < 1e-6
              && ecd["result"]?["gauge"]?.stringValue == "length" && shifted["result"]?["gauge"]?.stringValue == "velocity"
              && ecd["result"]?["gauges"]?.arrayValue?.count == 2, err(ecd) + err(shifted))
        let water = await open("io/orca/water_optfreq.out")
        for kind in ["vcd", "ecd"] {
            let none = await call("analysis.spectrum", ["docId": .string(water), "kind": .string(kind)])
            check("analysis.spectrum \(kind) without data", none["error"]?["code"]?.stringValue == "not_found", err(none))
        }

        // Populations: G from the frequencies (in the files: −226.762596, −226.762815, −226.760658 Eh), or E.
        func populations(_ r: JSON) -> [Double] { r["result"]?["rows"]?.arrayValue?.compactMap { $0["population"]?.doubleValue } ?? [] }
        func near(_ a: [Double], _ b: [Double], _ tol: Double) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < tol } }
        let g = await call("analysis.populations", ["docIds": docIds])
        check("analysis.populations G", g["result"]?["basis"]?.stringValue == "G" && near(populations(g), [0.4185, 0.5278, 0.0537], 2e-3),
              "\(populations(g))" + err(g))
        let e = await call("analysis.populations", ["docIds": docIds, "basis": "E"])
        check("analysis.populations E", near(populations(e), [0.4230, 0.5209, 0.0561], 1e-3), "\(populations(e))" + err(e))

        // The mean is the weighted sum of the conformers' own curves.
        let mean = await call("analysis.spectrum", ["docId": .string(ids[0]), "kind": "ecd", "points": 201, "ensemble": ["docIds": docIds]])
        let parts = mean["result"]?["conformers"]?.arrayValue?.map { ys($0["yB64"]) } ?? []
        let w = populations(["result": mean["result"]?["ensemble"] ?? .null])
        let m = ys(mean["result"]?["yB64"])
        check("analysis.spectrum ensemble", parts.count == 3 && w.count == 3 && m.count == 201 && m.indices.allSatisfy { i in
            abs(m[i] - (w[0] * parts[0][i] + w[1] * parts[1][i] + w[2] * parts[2][i])) < 1e-4 * (1 + abs(m[i])) }, err(mean))
        let percent = await call("analysis.spectrum", ["docId": .string(ids[0]), "kind": "ir", "transmittance": true, "ensemble": ["docIds": docIds]])
        let t = ys(percent["result"]?["yB64"])
        check("analysis.spectrum ensemble %T", percent["result"]?["transmittance"]?.boolValue == true && (t.min() ?? 0) > 10 && (t.max() ?? 0) <= 100, err(percent))
        let nmr = await call("analysis.nmr", ["docId": .string(ids[0]), "ensemble": ["docIds": docIds, "basis": "E"]])
        let c1 = nmr["result"]?["entries"]?.arrayValue?.first?["sigma"]?.doubleValue ?? 0
        check("analysis.nmr ensemble", abs(c1 - (0.4230 * 190.25 + 0.5209 * 191 + 0.0561 * 190.75)) < 2e-3
              && nmr["result"]?["ensemble"]?["rows"]?.arrayValue?.count == 3
              && nmr["result"]?["spectra"]?["1"]?["multiplets"]?.arrayValue?.isEmpty == false, "\(c1)" + err(nmr))

        // What can't be mixed is refused with the reason.
        let other = await call("analysis.populations", ["docIds": [.string(ids[0]), .string(water)]])
        check("ensemble of different molecules", refused(other, "only conformers of one molecule"), err(other))
        let single = await call("analysis.populations", ["docIds": [.string(ids[0])]])
        check("ensemble of one", refused(single, "at least two"), err(single))
        guard let text = try? String(contentsOf: base.appendingPathComponent("io/gaussian/synthetic_vcd_ecd_nmr_2.log"), encoding: .utf8) else { return }
        func openText(_ s: String, _ name: String) async -> String {
            let r = await call("doc.openText", ["text": .string(s), "fileName": .string(name)])
            return r["result"]?["docId"]?.stringValue ?? ""
        }
        let level = await openText(text.replacingOccurrences(of: "HF/STO-3G", with: "HF/3-21G"), "other-level.log")
        let mixed = await call("analysis.populations", ["docIds": [.string(ids[0]), .string(level)]])
        check("ensemble of different levels", refused(mixed, "different levels of theory"), err(mixed))

        // A TD-DFT single point has no frequencies: its free energy comes from the open output with the same geometry.
        let jobs = text.components(separatedBy: " Normal termination of Gaussian 09.\n")
        let td = await openText(" Entering Gaussian System, Link 0=g09\n" + jobs[1] + " Normal termination of Gaussian 09.\n", "conformer2-td.log")
        let pair = await call("analysis.populations", ["docIds": [.string(ids[0]), .string(td)], "basis": "G"])
        let row = pair["result"]?["rows"]?.arrayValue?.last
        check("ensemble energy from another document", row?["energyFrom"]?.stringValue == "synthetic_vcd_ecd_nmr_2.log"
              && near(populations(pair), [0.4423, 0.5577], 2e-3), "\(populations(pair))" + err(pair))
        // (A geometry of its own: an open output with the same one would lend its energy.)
        let bent = waterXYZ.replacingOccurrences(of: "0.757200", with: "0.857200")
        let xyz = await call("doc.openText", ["text": .string(bent), "fileName": "w.xyz"])
        let noEnergy = await call("analysis.populations", ["docIds": [.string(water), .string(xyz["result"]?["docId"]?.stringValue ?? "")], "basis": "E"])
        check("ensemble member without energy", noEnergy["error"]?["code"]?.stringValue == "bad_request", err(noEnergy))
        for id in ids + [water, level, td] { _ = await call("doc.close", ["docId": .string(id)]) }
    }
}
