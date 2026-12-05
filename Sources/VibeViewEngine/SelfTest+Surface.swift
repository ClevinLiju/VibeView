import Foundation

// `--selftest` checks for molecular surfaces (Methods+Surface.swift, MolCommand/SurfaceCommand.swift):
// analysis.molecularSurface kinds, colourings and errors, and the console `surface` command.

extension SelfTest {
    static func runSurface(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String, dataDirectory: String?) async {
        let w = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "water.xyz"])
        let id = w["result"]?["docId"]?.stringValue ?? ""
        func b64Count(_ j: JSON?, bytes: Int) -> Int { (j?.stringValue).flatMap { Data(base64Encoded: $0) }.map { $0.count / bytes } ?? -1 }

        // Water: SES is between the vdW and SA surfaces in volume; every vertex has an owner atom.
        var vols: [String: Double] = [:]
        for kind in ["vdw", "ses", "sas"] {
            let r = await call("analysis.molecularSurface", ["docId": .string(id), "kind": .string(kind)])
            let res = r["result"]
            let nv = res?["mesh"]?["vertexCount"]?.intValue ?? 0
            vols[kind] = res?["volume"]?.doubleValue ?? 0
            check("analysis.molecularSurface \(kind)", nv > 100 && b64Count(res?["ownersB64"], bytes: 4) == nv
                  && (res?["area"]?.doubleValue ?? 0) > 10 && res?["kind"]?.stringValue == kind
                  && b64Count(res?["mesh"]?["positionsB64"], bytes: 12) == nv, err(r))
        }
        check("molecular surface volumes vdW < SES < SAS", (vols["vdw"] ?? 0) < (vols["ses"] ?? 0) && (vols["ses"] ?? 0) < (vols["sas"] ?? 0),
              "\(vols)")

        // Electrostatics from given charges: one value per vertex, a positive range.
        let q = await call("analysis.molecularSurface", ["docId": .string(id), "kind": "vdw", "colouring": "charge",
                                                         "charges": [-0.8, 0.4, 0.4]])
        let nq = q["result"]?["mesh"]?["vertexCount"]?.intValue ?? 0
        check("molecular surface charge colouring", nq > 0 && b64Count(q["result"]?["valuesB64"], bytes: 4) == nq
              && (q["result"]?["valueRange"]?.doubleValue ?? 0) > 0, err(q))
        let noq = await call("analysis.molecularSurface", ["docId": .string(id), "colouring": "charge"])
        check("molecular surface charge colouring needs charges", noq["error"]?["code"]?.stringValue == "not_found", err(noq))
        let sel = await call("analysis.molecularSurface", ["docId": .string(id), "kind": "vdw", "atoms": [0]])
        check("molecular surface of a selection", sel["result"]?["atomCount"]?.intValue == 1
              && abs((sel["result"]?["area"]?.doubleValue ?? 0) - 4 * Double.pi * 1.52 * 1.52) < 1.5, err(sel))
        let bad = await call("analysis.molecularSurface", ["docId": .string(id), "kind": "nope"])
        check("molecular surface rejects a bad kind", bad["error"]?["code"]?.stringValue == "bad_request", err(bad))

        // Console: options come back as a view change; charge colouring without charges is refused.
        let c = await call("command.execute", ["docId": .string(id), "line": "surface sas transparent uniform probe=1.2"])
        let s = c["result"]?["view"]?["surface"]
        check("console surface", s?["kind"]?.stringValue == "sas" && s?["mode"]?.stringValue == "transparent"
              && s?["colouring"]?.stringValue == "uniform" && s?["probe"]?.doubleValue == 1.2, err(c))
        let off = await call("command.execute", ["docId": .string(id), "line": "surface off"])
        check("console surface off", off["result"]?["view"]?["surface"]?["off"]?.boolValue == true, err(off))
        let cq = await call("command.execute", ["docId": .string(id), "line": "surface charge"])
        check("console surface charge without charges", cq["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == false, err(cq))
        let cx = await call("command.execute", ["docId": .string(id), "line": "surface bogus"])
        check("console surface rejects unknown options", cx["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == false, err(cx))

        // A protein (crambin, mmCIF): chains and hydropathy from the file's residues.
        guard let dir = dataDirectory else { return }
        let path = URL(fileURLWithPath: dir).appendingPathComponent("io/mmcif_1crn.cif").path
        guard FileManager.default.fileExists(atPath: path) else { return }
        let o = await call("doc.open", ["path": .string(path)])
        let pid = o["result"]?["docId"]?.stringValue ?? ""
        let h = await call("analysis.molecularSurface", ["docId": .string(pid), "colouring": "hydrophobicity"])
        let vals: [Float] = (h["result"]?["valuesB64"]?.stringValue).flatMap { Data(base64Encoded: $0) }.map { d in
            d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        } ?? []
        let finite = vals.filter { $0.isFinite }
        check("protein surface hydropathy", !vals.isEmpty && finite.count > vals.count / 2
              && (finite.max() ?? 0) >= 4 && (finite.min() ?? 0) <= -3, "\(finite.count)/\(vals.count) " + err(h))
    }
}
