import Foundation

// `--selftest` checks for electron / spin densities and excited-state pictures (Methods+Density.swift,
// MolCommand/DensityCommand.swift). Inline: the water .wfn of SelfTest+Wavefunction. With --data: the ORCA TD-DFT
// formaldehyde output (amplitudes) with its Molden companion, and the OH radical (UHF) for the spin density.

extension SelfTest {
    static func runDensity(call: Call, check: Report, err: (JSON) -> String, dataDirectory: String?) async {
        func docId(_ r: JSON) -> String { r["result"]?["docId"]?.stringValue ?? "" }
        func line(_ r: JSON) -> (ok: Bool, text: String) {
            let x = r["result"]?["results"]?.arrayValue?.first
            return (x?["success"]?.boolValue == true, x?["messages"]?.arrayValue?.first?["text"]?.stringValue ?? "")
        }
        func triangles(_ meshes: [JSON]?) -> Int { (meshes ?? []).reduce(0) { $0 + ($1["triangleCount"]?.intValue ?? 0) } }

        // Closed-shell .wfn: electron density at the factory isovalue, no spin density, no excited states.
        let w = await call("doc.openText", ["text": .string(waterWFN), "fileName": "water.wfn"])
        let wId = docId(w)
        let tot = await call("analysis.densitySurface", ["docId": .string(wId), "kind": "total", "quality": "draft"])
        check("density: total at the default isovalue", triangles(tot["result"]?["meshes"]?.arrayValue) > 50
              && tot["result"]?["isovalue"]?.doubleValue == 0.02 && (tot["result"]?["info"]?.stringValue ?? "").hasPrefix("Electron density"), err(tot))
        let tot2 = await call("analysis.densitySurface", ["docId": .string(wId), "kind": "total", "quality": "draft", "isovalue": 0.1])
        let inner = triangles(tot2["result"]?["meshes"]?.arrayValue)
        check("density: cached grid, new isovalue gives a smaller surface", inner > 0 && inner < triangles(tot["result"]?["meshes"]?.arrayValue), err(tot2))
        let spin0 = await call("analysis.densitySurface", ["docId": .string(wId), "kind": "spin", "quality": "draft"])
        check("density: closed shell has no spin density", spin0["error"]?["code"]?.stringValue == "not_found"
              && (spin0["error"]?["message"]?.stringValue ?? "").contains("Closed shell"), err(spin0))
        let ex0 = await call("analysis.excitedStates", ["docId": .string(wId)])
        check("excited: none in a ground-state file", ex0["result"]?["states"]?.arrayValue?.isEmpty == true
              && ex0["result"]?["hasWavefunction"]?.boolValue == true && ex0["result"]?["hasSpin"]?.boolValue == false, err(ex0))
        let exBad = await call("analysis.excitedDensity", ["docId": .string(wId), "state": 0])
        check("excited: no such state", exBad["error"]?["code"]?.stringValue == "bad_request", err(exBad))
        let cTot = await call("command.execute", ["docId": .string(wId), "line": "density total 0.05"])
        check("console density total", cTot["result"]?["view"]?["density"]?["kind"]?.stringValue == "total"
              && cTot["result"]?["view"]?["density"]?["isovalue"]?.doubleValue == 0.05, err(cTot))
        let cSpin = await call("command.execute", ["docId": .string(wId), "line": "density spin"])
        check("console density spin refused for a closed shell", !line(cSpin).ok && line(cSpin).text.contains("closed shell"), err(cSpin))
        let cOff = await call("command.execute", ["docId": .string(wId), "line": "density off"])
        check("console density off", cOff["result"]?["view"]?["density"]?["off"]?.boolValue == true, err(cOff))
        let cEx = await call("command.execute", ["docId": .string(wId), "line": "excited 1"])
        check("console excited without states", !line(cEx).ok && line(cEx).text.contains("no excited states"), err(cEx))

        guard let dir = dataDirectory else { return }
        let base = URL(fileURLWithPath: dir).appendingPathComponent("io/orca")
        let td = base.appendingPathComponent("h2co_tddft.out").path
        if FileManager.default.fileExists(atPath: td) {
            let o = await call("doc.open", ["path": .string(td)])
            let id = docId(o)
            check("data: TD-DFT output picks up its Molden wavefunction", o["result"]?["hasWavefunction"]?.boolValue == true, err(o))
            let ls = await call("analysis.excitedStates", ["docId": .string(id)])
            let s0 = ls["result"]?["states"]?.arrayValue?.first
            let a0 = s0?["amplitudes"]?.arrayValue?.first
            check("data: excited states with amplitudes", (ls["result"]?["states"]?.arrayValue?.count ?? 0) >= 3
                  && s0?["canDraw"]?.boolValue == true && a0?["label"]?.stringValue == "HOMO → LUMO"
                  && abs((a0?["coefficient"]?.doubleValue ?? 0) + 0.99900782) < 1e-8, err(ls))
            let diff = await call("analysis.excitedDensity", ["docId": .string(id), "state": 0, "kind": "difference", "quality": "draft"])
            let dm = diff["result"]?["meshes"]?.arrayValue ?? []
            check("data: S1 difference density (both signs)", dm.contains { $0["sign"]?.doubleValue ?? 0 > 0 } && dm.contains { $0["sign"]?.doubleValue ?? 0 < 0 }
                  && triangles(dm) > 50 && abs((diff["result"]?["pairWeight"]?.doubleValue ?? 0) - 1) < 1e-6
                  && (diff["result"]?["info"]?.stringValue ?? "").contains("main NTO pair 100%"), err(diff))
            let he = await call("analysis.excitedDensity", ["docId": .string(id), "state": 0, "kind": "holeElectron", "quality": "draft"])
            let roles = he["result"]?["surfaces"]?.arrayValue?.compactMap { $0["role"]?.stringValue } ?? []
            let dist = he["result"]?["holeElectronDistance"]?.doubleValue ?? -1
            check("data: S1 hole and electron", roles == ["hole", "electron"] && dist >= 0 && dist < 3, "\(roles) \(dist); \(err(he))")
            let nto = await call("analysis.excitedDensity", ["docId": .string(id), "state": 0, "kind": "electronNTO", "quality": "draft"])
            check("data: S1 electron NTO (two lobes)", (nto["result"]?["meshes"]?.arrayValue?.count ?? 0) == 2
                  && (nto["result"]?["info"]?.stringValue ?? "").contains("NTO pair 1 of 1"), err(nto))
            let c = await call("command.execute", ["docId": .string(id), "line": "excited 2 nto"])
            check("console excited 2 nto", c["result"]?["view"]?["density"]?["state"]?.intValue == 1
                  && c["result"]?["view"]?["density"]?["kind"]?.stringValue == "holeNTO" && line(c).text.contains("NTO pair weights"), err(c))
            let c9 = await call("command.execute", ["docId": .string(id), "line": "excited 99"])
            check("console excited out of range", !line(c9).ok && line(c9).text.contains("from 1 to"), err(c9))
        }
        let oh = base.appendingPathComponent("oh_uhf.out").path
        if FileManager.default.fileExists(atPath: oh) {
            let o = await call("doc.open", ["path": .string(oh)])
            let id = docId(o)
            let ls = await call("analysis.excitedStates", ["docId": .string(id)])
            check("data: OH radical has a spin density", ls["result"]?["hasSpin"]?.boolValue == true, err(ls))
            let sp = await call("analysis.densitySurface", ["docId": .string(id), "kind": "spin", "quality": "draft"])
            check("data: OH spin density surface", triangles(sp["result"]?["meshes"]?.arrayValue) > 50, err(sp))
            let c = await call("command.execute", ["docId": .string(id), "line": "density spin"])
            check("console density spin (open shell)", c["result"]?["view"]?["density"]?["kind"]?.stringValue == "spin", err(c))
        }
    }
}
