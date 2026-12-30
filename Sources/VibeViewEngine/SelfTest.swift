import Foundation

/// `--selftest`: drives the real request path (JSON text in → engine → JSON text out) in process.
enum SelfTest {
    static let waterXYZ = """
    3
    water
    O    0.000000    0.000000    0.117300
    H    0.000000    0.757200   -0.469200
    H    0.000000   -0.757200   -0.469200
    """

    /// Water geometry plus three harmonic modes (Molden [FREQ] sections) for the spectrum round trip.
    static let waterModesMolden = """
    [Molden Format]
    [Atoms] Angs
    O     1    8     0.000000     0.000000     0.117300
    H     2    1     0.000000     0.757200    -0.469200
    H     3    1     0.000000    -0.757200    -0.469200
    [FREQ]
    1648.5
    3832.2
    3942.5
    [FR-COORD]
    O     0.000000     0.000000     0.221665
    H     0.000000     1.430901    -0.886659
    H     0.000000    -1.430901    -0.886659
    [FR-NORM-COORD]
    vibration     1
       0.000000     0.000000    -0.068700
       0.000000    -0.428900     0.545200
       0.000000     0.428900     0.545200
    vibration     2
       0.000000     0.000000     0.047400
       0.000000     0.585600    -0.376000
       0.000000    -0.585600    -0.376000
    vibration     3
       0.000000     0.068800     0.000000
       0.000000    -0.546000     0.429600
       0.000000    -0.546000    -0.429600
    [INT]
    71.2
    5.1
    44.9
    """

    /// H2 / STO-3G (restricted): basis + two MOs, for an orbital-surface round trip.
    static let h2Molden = """
    [Molden Format]
    [Atoms] AU
    H     1    1     0.0000000000     0.0000000000    -0.6991986157
    H     2    1     0.0000000000     0.0000000000     0.6991986157
    [GTO]
      1 0
     s    3 1.00
          3.42525091             0.15432897
          0.62391373             0.53532814
          0.16885540             0.44463454

      2 0
     s    3 1.00
          3.42525091             0.15432897
          0.62391373             0.53532814
          0.16885540             0.44463454

    [MO]
     Sym=  1a
     Ene= -0.5782
     Spin= Alpha
     Occup= 2.000000
       1   0.548934
       2   0.548934
     Sym=  2a
     Ene= 0.6703
     Spin= Alpha
     Occup= 0.000000
       1   1.211463
       2  -1.211463
    """

    final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return lines.count }
        func from(_ k: Int) -> [String] { lock.lock(); defer { lock.unlock() }; return Array(lines[k...]) }
        func all() -> [String] { lock.lock(); defer { lock.unlock() }; return lines }
    }

    /// What one process runs (--part): the self-test takes minutes in one go, mostly fuzzing.
    enum Part: Equatable {
        case all, main
        case fuzz(share: Int, of: Int)   // share counts from 0

        init?(_ text: String?) {
            guard let text else { self = .all; return }
            if text == "main" { self = .main; return }
            let n = text.hasPrefix("fuzz:") ? text.dropFirst(5).split(separator: "/").compactMap { Int($0) } : []
            guard n.count == 2, n[1] > 0, (1...n[1]).contains(n[0]) else { return nil }
            self = .fuzz(share: n[0] - 1, of: n[1])
        }
    }

    static func run(dataDirectory data: String?, part: Part = .all) async -> Bool {
        setvbuf(stdout, nil, _IONBF, 0)   // a trap must not swallow the lines before it
        // Nothing here may write to the user's folders, or to the folder the test was started from.
        let fm = FileManager.default
        let dataDirectory = data.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let started = fm.currentDirectoryPath
        func userFiles() -> [String] {
            [MyFragmentFiles.directory, CalcFolders.defaultRoot, Engine.downloadDirectory(), UserFolders.home, URL(fileURLWithPath: started)]
                .flatMap { d in ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).map { d.path + "/" + $0 } }.sorted()
        }
        let before = userFiles()
        let sandbox = fm.temporaryDirectory.appendingPathComponent("vv-selftest-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: sandbox.appendingPathComponent("Home"), withIntermediateDirectories: true)
        UserFolders.sandbox = sandbox
        _ = fm.changeCurrentDirectoryPath(sandbox.path)
        defer {
            _ = fm.changeCurrentDirectoryPath(started)
            UserFolders.sandbox = nil
            try? fm.removeItem(at: sandbox)
        }
        let collector = Collector()
        let writer = OutputWriter()
        writer.setSink { collector.add($0) }
        let engine = Engine(out: writer)
        var nextId = 1
        var passed = 0, failed = 0

        func call(_ method: String, _ params: JSON = [:]) async -> JSON {
            let id = nextId; nextId += 1
            let req: JSON = ["id": .number(Double(id)), "method": .string(method), "params": params]
            engine.handleLine(req.serialized())
            await engine.tracker.waitAll()
            for l in collector.all().reversed() {
                if let j = try? JSON.parse(l), j["id"]?.intValue == id { return j }
            }
            return ["error": ["code": "internal", "message": "no response"]]
        }
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if ok { passed += 1; print("PASS \(name)\(detail.isEmpty ? "" : "  (\(detail))")") }
            else { failed += 1; print("FAIL \(name)\(detail.isEmpty ? "" : "  (\(detail))")") }
        }
        func err(_ r: JSON) -> String { r["error"].map { $0.serialized() } ?? "" }

        if case .fuzz(let share, let of) = part {
            await runFuzz(check: check, dataDirectory: dataDirectory, share: share, of: of)
            UserFolders.sandbox = nil
            let added = userFiles().filter { !Set(before).contains($0) }
            UserFolders.sandbox = sandbox
            check("the user's folders are untouched", added.isEmpty, added.prefix(5).joined(separator: ", "))
            print("selftest: \(passed) passed, \(failed) failed")
            return failed == 0
        }

        // JSON codec
        let tricky = "Å µ “quotes” \\ / \n\t 😀"
        let rt = (try? JSON.parse(JSON.string(tricky).serialized()))?.stringValue
        check("json.roundtrip", rt == tricky)
        // Text without anything to escape is written in one piece: each character that needs escaping must prevent that.
        let escapes = ["": "", "Zm9v+/A=": "Zm9v+/A=", "Å 😀": "Å 😀", "a\"b": "a\\\"b", "a\\": "a\\\\", "\n": "\\n", "a\u{1}": "a\\u0001", "\u{1F}": "\\u001f",
                       "é\u{2028}": "é\\u2028", "\u{2029}x": "\\u2029x", "€ →": "€ →"]
        check("json.escapes", escapes.allSatisfy { JSON.string($0.key).serialized() == "\"" + $0.value + "\"" })

        let info = await call("engine.info")
        check("engine.info", info["result"]?["protocol"]?.intValue == protocolVersion, info["result"]?["platform"]?.stringValue ?? err(info))

        // water from text
        let open = await call("doc.openText", ["text": .string(waterXYZ), "format": "xyz", "fileName": "water.xyz"])
        let docId = open["result"]?["docId"]?.stringValue ?? ""
        check("doc.openText", open["result"]?["atomCount"]?.intValue == 3 && open["result"]?["formula"]?.stringValue == "H2O",
              open["result"]?["formula"]?.stringValue ?? err(open))

        let mol = await call("doc.molecule", ["docId": .string(docId)])
        check("doc.molecule", mol["result"]?["atoms"]?.arrayValue?.count == 3 && mol["result"]?["bonds"]?.arrayValue?.count == 2,
              "bonds: \(mol["result"]?["bonds"]?.arrayValue?.count ?? -1)")

        let dist = await call("analysis.measure", ["docId": .string(docId), "atoms": [0, 1]])
        let dv = dist["result"]?["value"]?.doubleValue ?? 0
        check("analysis.measure distance", abs(dv - 0.9572) < 0.01, String(format: "%.4f Å", dv))
        let ang = await call("analysis.measure", ["docId": .string(docId), "atoms": [1, 0, 2]])
        let av = ang["result"]?["value"]?.doubleValue ?? 0
        check("analysis.measure angle", abs(av - 104.5) < 1, String(format: "%.2f°", av))

        let sym = await call("analysis.symmetry", ["docId": .string(docId)])
        check("analysis.symmetry", sym["result"]?["pointGroup"]?.stringValue == "C2v", sym["result"]?["pointGroup"]?.stringValue ?? err(sym))

        let edit = await call("edit.apply", ["docId": .string(docId), "op": ["type": "setDistance", "atoms": [0, 1], "value": 1.1]])
        let d2 = await call("analysis.measure", ["docId": .string(docId), "atoms": [0, 1]])
        check("edit.apply setDistance", abs((d2["result"]?["value"]?.doubleValue ?? 0) - 1.1) < 1e-6
              && edit["result"]?["summary"]?["canUndo"]?.boolValue == true, err(edit))
        _ = await call("doc.undo", ["docId": .string(docId)])
        let d3 = await call("analysis.measure", ["docId": .string(docId), "atoms": [0, 1]])
        check("doc.undo", abs((d3["result"]?["value"]?.doubleValue ?? 0) - dv) < 1e-6)

        let cmd = await call("command.execute", ["docId": .string(docId), "line": "measure distance 1 2; style stick; select O"])
        let cr = cmd["result"]?["results"]?.arrayValue ?? []
        check("command.execute", cr.count == 3 && cr.allSatisfy { $0["success"]?.boolValue == true }
              && cmd["result"]?["view"]?["style"]?.stringValue == "stick",
              cr.first?["messages"]?.arrayValue?.first?["text"]?.stringValue ?? err(cmd))
        let comp = await call("command.complete", ["docId": .string(docId), "line": "sty", "cursor": 3])
        check("command.complete", comp["result"]?["completions"]?.arrayValue?.contains(.string("style")) == true
              && comp["result"]?["replaceFrom"]?.intValue == 0)

        let frags = await call("build.fragments")
        check("build.fragments", (frags["result"]?["fragments"]?.arrayValue?.count ?? 0) > 5)
        let place = await call("edit.apply", ["docId": .string(docId), "op": ["type": "addAtom", "z": 6, "pos": [4, 0, 0]]])
        check("edit.apply addAtom", place["result"]?["summary"]?["formula"]?.stringValue == "CH6O", place["result"]?["summary"]?["formula"]?.stringValue ?? err(place))

        // modes + spectrum
        let mopen = await call("doc.openText", ["text": .string(waterModesMolden), "fileName": "water_modes.molden"])
        let mId = mopen["result"]?["docId"]?.stringValue ?? ""
        check("doc.openText molden", mopen["result"]?["modeCount"]?.intValue == 3, err(mopen))
        let modes = await call("analysis.modes", ["docId": .string(mId)])
        check("analysis.modes", modes["result"]?["modes"]?.arrayValue?.count == 3,
              modes["result"]?["modes"]?.arrayValue?.compactMap { $0["label"]?.stringValue }.joined(separator: ", ") ?? err(modes))
        let spec = await call("analysis.spectrum", ["docId": .string(mId), "kind": "ir", "fwhm": 20])
        let ys = spec["result"]?["yB64"]?.stringValue.flatMap(Binary.decodeFloat32) ?? []
        check("analysis.spectrum ir", ys.count == 2000 && (ys.max() ?? 0) > 50 && spec["result"]?["sticks"]?.arrayValue?.count == 3,
              "\(ys.count) points, max \(ys.max() ?? 0)")
        // line shapes + %T: every shape answers, Voigt reports its own FWHM, sticks-only has no curve, %T stays in 0…100
        for shape in ["gaussian", "lorentzian", "voigt", "pseudoVoigt"] {
            let r = await call("analysis.spectrum", ["docId": .string(mId), "kind": "ir", "shape": .string(shape), "fwhm": 20,
                                                     "gaussianFWHM": 12, "lorentzianFWHM": 10, "eta": 0.3])
            let y = r["result"]?["yB64"]?.stringValue.flatMap(Binary.decodeFloat32) ?? []
            let want = shape == "voigt" ? 0.5346 * 10 + (0.2166 * 100 + 144.0).squareRoot() : 20   // Olivero–Longbothum
            check("analysis.spectrum shape \(shape)", y.count == 2000 && r["result"]?["shape"]?.stringValue == shape
                  && abs((r["result"]?["fwhm"]?.doubleValue ?? 0) - want) < 1e-9, err(r))
        }
        let sticksOnly = await call("analysis.spectrum", ["docId": .string(mId), "kind": "ir", "shape": "sticks"])
        check("analysis.spectrum sticks only", sticksOnly["result"]?["pointCount"]?.intValue == 0
              && sticksOnly["result"]?["sticks"]?.arrayValue?.count == 3, err(sticksOnly))
        let pt = await call("analysis.spectrum", ["docId": .string(mId), "kind": "ir", "fwhm": 20, "transmittance": true])
        let ty = pt["result"]?["yB64"]?.stringValue.flatMap(Binary.decodeFloat32) ?? []
        check("analysis.spectrum transmittance", ty.count == 2000 && (ty.min() ?? 0) > 14.9 && (ty.min() ?? 0) < 16
              && (ty.max() ?? 0) <= 100 && pt["result"]?["transmittance"]?.boolValue == true
              && pt["result"]?["yLabel"]?.stringValue == "Transmittance (%)", "min \(ty.min() ?? 0); \(err(pt))")
        let badShape = await call("analysis.spectrum", ["docId": .string(mId), "kind": "ir", "shape": "triangle"])
        check("analysis.spectrum bad shape", badShape["error"] != nil)

        // orbital surface
        let h2 = await call("doc.openText", ["text": .string(h2Molden), "fileName": "h2.molden"])
        let hId = h2["result"]?["docId"]?.stringValue ?? ""
        check("doc.openText wavefunction", h2["result"]?["hasWavefunction"]?.boolValue == true, err(h2))
        let lv = await call("analysis.orbitals", ["docId": .string(hId)])
        check("analysis.orbitals", lv["result"]?["columns"]?.arrayValue?.first?["levels"]?.arrayValue?.count == 2, err(lv))
        let surf = await call("analysis.orbitalSurface", ["docId": .string(hId), "orbital": 0, "isovalue": 0.05, "quality": "draft"])
        let meshes = surf["result"]?["meshes"]?.arrayValue ?? []
        let tri = meshes.first?["triangleCount"]?.intValue ?? 0
        check("analysis.orbitalSurface", meshes.count == 2 && tri > 50 && surf["result"]?["isHOMO"]?.boolValue == true,
              "+lobe \(tri) triangles, \(meshes.first?["vertexCount"]?.intValue ?? 0) vertices; \(err(surf))")
        // request.progress events (RequestProgress.swift): a slow body under request id 9999 reports its fraction.
        let progressValue = try? await RequestProgress.$requestId.withValue(9999) {
            try await engine.withProgress { p -> Int in
                p.begin(4)
                for _ in 0..<4 { try await Task.sleep(nanoseconds: 120_000_000); p.step() }
                return 4
            }
        }
        let progressEvents = collector.all().compactMap { try? JSON.parse($0) }
            .filter { $0["event"]?.stringValue == "request.progress" && $0["params"]?["id"]?.intValue == 9999 }
            .compactMap { $0["params"]?["fraction"]?.doubleValue }
        check("request.progress", progressValue == 4 && !progressEvents.isEmpty && progressEvents == progressEvents.sorted()
              && progressEvents.allSatisfy { $0 >= 0 && $0 <= 1 }, "\(progressEvents)")

        await runFeatures(call: call, check: check, err: err, waterXYZ: waterXYZ)
        await runProtein(call: call, check: check, err: err)
        await runProteinSequence(call: call, check: check, err: err, dataDirectory: dataDirectory)
        await runBuild(call: call, check: check, err: err)     // SelfTest+Build.swift
        await runMisc(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+Misc.swift
        await runJobs(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+Jobs.swift
        await runCalcText(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+CalcText.swift
        await runCalcOptions(call: call, check: check, err: err)     // SelfTest+CalcOptions.swift (frozen atoms, solvents, IRC, excited state)
        await runNaming(call: call, check: check, err: err)     // SelfTest+Naming.swift
        await runIdentity(call: call, check: check, err: err)     // SelfTest+Identity.swift (InChI, R/S, isotopes)
        await runModify(call: call, check: check, err: err)     // SelfTest+Modify.swift
        await runManipulate(call: call, check: check, err: err)     // SelfTest+Manipulate.swift (tool cards)
        await runAtomColors(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+AtomColors.swift
        await runWavefunction(call: call, check: check, err: err, dataDirectory: dataDirectory)     // SelfTest+Wavefunction.swift
        await runOrbitals(call: call, check: check, err: err, dataDirectory: dataDirectory)     // SelfTest+Orbitals.swift (localisation, make-up, path orbitals)
        await runLayers(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+Layers.swift
        await runDrawing(call: call, check: check, err: err)     // SelfTest+Drawing.swift (2D structure)
        await runSymmetry(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+Symmetry.swift
        await runClipboard(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+Clipboard.swift
        await runMyFragments(call: call, check: check, err: err)     // SelfTest+MyFragments.swift (My Fragments)
        await runSMILES(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+SMILES.swift (SMILES → 3D, sketch, stereo)
        await runCollections(call: call, check: check, err: err, dataDirectory: dataDirectory)     // SelfTest+Collections.swift
        await runFiles(call: call, check: check, err: err, dataDirectory: dataDirectory)     // SelfTest+Files.swift
        await runShell(call: call, check: check, err: err, waterXYZ: waterXYZ, dataDirectory: dataDirectory)     // SelfTest+Shell.swift (convert, paste)
        await runCharges(call: call, check: check, err: err, waterXYZ: waterXYZ, dataDirectory: dataDirectory)     // SelfTest+Charges.swift
        await runCrystal(call: call, check: check, err: err, dataDirectory: dataDirectory)     // SelfTest+Crystal.swift
        await runDisorder(call: call, check: check, err: err)     // SelfTest+Disorder.swift
        await runMD(call: call, check: check, err: err, dataDirectory: dataDirectory)     // SelfTest+MD.swift (MD trajectories)
        await runSurface(call: call, check: check, err: err, waterXYZ: waterXYZ, dataDirectory: dataDirectory)     // SelfTest+Surface.swift
        await runRayTrace(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+RayTrace.swift (ray-traced export)
        await runAnalysis(call: call, check: check, err: err, waterXYZ: waterXYZ, dataDirectory: dataDirectory)     // SelfTest+Analysis.swift (dipole, ESP extrema, DOS, cubes, clipping)
        await runDensity(call: call, check: check, err: err, dataDirectory: dataDirectory)     // SelfTest+Density.swift (densities, excited states)
        await runWfnAnalysis(call: call, check: check, err: err, dataDirectory: dataDirectory)     // SelfTest+WfnAnalysis.swift (Summary ▸ Wavefunction, `wfn`, `name`)
        await runNMR(call: call, check: check, err: err, waterXYZ: waterXYZ, dataDirectory: dataDirectory)     // SelfTest+NMR.swift (NMR tab, `nmr`)
        await runSpectra(call: call, check: check, err: err, waterXYZ: waterXYZ, dataDirectory: dataDirectory)     // SelfTest+Spectra.swift (ECD, VCD, conformer averages)
        await runClusters(check: check, err: err, waterXYZ: waterXYZ, dataDirectory: dataDirectory)     // SelfTest+Clusters.swift (calculations over SSH, made-up server)
        await runXYZText(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+XYZText.swift (Coordinates tab ▸ XYZ)

        await runAudit(call: call, check: check, err: err, waterXYZ: waterXYZ)     // SelfTest+Audit.swift
        if part == .all { await runFuzz(check: check, dataDirectory: dataDirectory) }     // SelfTest+Fuzz.swift (bad parameters to every method)
        UserFolders.sandbox = nil
        let added = userFiles().filter { !Set(before).contains($0) }
        UserFolders.sandbox = sandbox
        check("the user's folders are untouched", added.isEmpty, added.prefix(5).joined(separator: ", "))

        // errors
        let bad = await call("doc.molecule", ["docId": "nope"])
        check("error not_found", bad["error"]?["code"]?.stringValue == "not_found")
        let unk = await call("no.such.method")
        check("error bad_request", unk["error"]?["code"]?.stringValue == "bad_request")

        // optional: real sample files
        if let dir = dataDirectory {
            let base = URL(fileURLWithPath: dir)
            let orca = base.appendingPathComponent("io/orca/water_optfreq.out").path
            if FileManager.default.fileExists(atPath: orca) {
                let o = await call("doc.open", ["path": .string(orca)])
                let oid = o["result"]?["docId"]?.stringValue ?? ""
                check("data: ORCA opt+freq", (o["result"]?["modeCount"]?.intValue ?? 0) >= 3, err(o))
                let th = await call("analysis.thermo", ["docId": .string(oid)])
                check("data: thermo", (th["result"]?["rows"]?.arrayValue?.count ?? 0) >= 9, err(th))
            }
            let mold = base.appendingPathComponent("analysis/water_sto3g.molden").path
            if FileManager.default.fileExists(atPath: mold) {
                let o = await call("doc.open", ["path": .string(mold)])
                let oid = o["result"]?["docId"]?.stringValue ?? ""
                let s = await call("analysis.orbitalSurface", ["docId": .string(oid), "orbital": 4, "quality": "draft"])
                check("data: water HOMO surface", (s["result"]?["meshes"]?.arrayValue?.first?["triangleCount"]?.intValue ?? 0) > 100, err(s))
            }
        }

        print("selftest: \(passed) passed, \(failed) failed")
        return failed == 0
    }
}
