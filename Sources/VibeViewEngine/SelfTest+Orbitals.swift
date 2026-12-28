import Foundation
import MolCore
import MolIO
import MolAnalysis

// `--selftest` checks for the orbital features: localisation methods, isovalues from an enclosed share, make-up,
// `orbital …` console steps, kept orbitals in sessions, and orbitals followed along a path
// (Methods+Localization, +OrbitalMakeup, +OrbitalCommand, +OrbitalPath, +Session). Inline: the water .wfn of
// SelfTest+Wavefunction. With --data: STO-3G water and five points of the HCN isomerisation (TestData/analysis).

extension SelfTest {
    static func runOrbitals(call: Call, check: Report, err: (JSON) -> String, dataDirectory: String?) async {
        func docId(_ r: JSON) -> String { r["result"]?["docId"]?.stringValue ?? "" }
        func code(_ r: JSON) -> String { r["error"]?["code"]?.stringValue ?? "" }
        func triangles(_ r: JSON) -> Int { (r["result"]?["meshes"]?.arrayValue ?? []).reduce(0) { $0 + ($1["triangleCount"]?.intValue ?? 0) } }
        func line(_ r: JSON) -> (ok: Bool, text: String) {
            let x = r["result"]?["results"]?.arrayValue?.last
            return (x?["success"]?.boolValue == true, x?["messages"]?.arrayValue?.first?["text"]?.stringValue ?? "")
        }
        func steps(_ r: JSON) -> [JSON] { r["result"]?["view"]?["orbitalActions"]?.arrayValue ?? [] }

        let w = docId(await call("doc.openText", ["text": .string(waterWFN), "fileName": "water.wfn"]))

        // A share of the density: a larger share needs a lower isovalue.
        let at50 = await call("analysis.orbitalSurface", ["docId": .string(w), "orbital": 4, "quality": "draft", "enclosed": 0.5])
        let at90 = await call("analysis.orbitalSurface", ["docId": .string(w), "orbital": 4, "quality": "draft", "enclosed": 0.9])
        let i50 = at50["result"]?["isovalue"]?.doubleValue ?? 0, i90 = at90["result"]?["isovalue"]?.doubleValue ?? 0
        check("orbitals: surface enclosing a share of the density", i90 > 0 && i50 > 1.5 * i90 && triangles(at50) > 50 && triangles(at90) > triangles(at50),
              "\(i50) \(i90) \(err(at50))")
        let fixed = await call("analysis.orbitalSurface", ["docId": .string(w), "orbital": 4, "quality": "draft", "isovalue": 0.05])
        check("orbitals: a fixed isovalue comes back unchanged", fixed["result"]?["isovalue"]?.doubleValue == 0.05, err(fixed))
        for bad in [0.0, 1.0, 1.5] {
            let r = await call("analysis.orbitalSurface", ["docId": .string(w), "orbital": 4, "enclosed": .number(bad)])
            check("orbitals: share \(bad) refused", code(r) == "bad_request", err(r))
        }

        // Make-up: the HOMO of water is oxygen's out-of-plane p orbital.
        let mk = await call("analysis.orbitalMakeup", ["docId": .string(w)])
        let texts = mk["result"]?["texts"]?.arrayValue?.compactMap(\.stringValue) ?? []
        check("orbitals: make-up of every orbital", texts.count == 5 && texts[4].hasPrefix("O1") && texts[4].contains("p"), "\(texts) \(err(mk))")

        // Console steps, in the order typed.
        let c1 = await call("command.execute", ["docId": .string(w), "line": "orbital homo; orbital keep; orbital 2; orbital look glass; orbital iso 85%; orbital iso 0.03"])
        let s1 = steps(c1)
        check("console: orbital steps in order", s1.count == 6 && s1[0]["index"]?.intValue == 4 && s1[1]["keep"]?["index"]?.intValue == 4
              && s1[2]["index"]?.intValue == 1 && s1[3]["look"]?.stringValue == "glass" && s1[4]["enclosed"]?.doubleValue == 0.85
              && s1[5]["iso"]?.doubleValue == 0.03, "\(s1) \(err(c1))")
        let c2 = await call("command.execute", ["docId": .string(w), "line": "orbital keep"])
        check("console: orbital keep without a shown orbital", !line(c2).ok, line(c2).text)
        let c3 = await call("command.execute", ["docId": .string(w), "line": "orbital keep",
                                               "shownOrbital": ["index": 2, "spin": "alpha", "label": "HOMO−2 (MO 3)"]])
        check("console: orbital keep takes the shown one", line(c3).ok && steps(c3).last?["keep"]?["index"]?.intValue == 2, line(c3).text)
        let c4 = await call("command.execute", ["docId": .string(w), "line": "orbital keep off; orbital off"])
        check("console: orbital keep off, orbital off", steps(c4).count == 2 && steps(c4)[0]["keep"]?.stringValue == "off" && steps(c4)[1]["off"]?.boolValue == true, err(c4))
        let c5 = await call("command.execute", ["docId": .string(w), "line": "orbital path xtb"])
        check("console: orbital path needs several geometries", !line(c5).ok && line(c5).text.contains("no path"), line(c5).text)
        let c6 = await call("command.execute", ["docId": .string(w), "line": "orbital localised pm"])
        check("console: orbital localised pm", steps(c6).last?["localized"]?.boolValue == true && steps(c6).last?["method"]?.stringValue == "pm", err(c6))
        let p1 = await call("analysis.pathOrbitals", ["docId": .string(w), "program": "xtb"])
        check("path orbitals: a single geometry is refused", code(p1) == "bad_request", err(p1))
        let p2 = await call("analysis.pathOrbitals", ["docId": .string(w), "program": "qchem"])
        check("path orbitals: unsupported program", code(p2) == "bad_request", err(p2))
        let p3 = await call("analysis.orbitalSurface", ["docId": .string(w), "track": 0, "pathFrame": 0])
        check("path orbitals: no track before a run", code(p3) == "not_found", err(p3))

        // Sessions carry the kept orbitals and the localisation under the macOS app's names.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-selftest-orbitals-\(UUID().uuidString).vibeview")
        defer { try? FileManager.default.removeItem(at: file) }
        let kept: JSON = [["index": 5, "beta": false, "localized": true, "color": ["r": 0.9, "g": 0.5, "b": 0.1, "a": 1]]]
        let sv = await call("session.save", ["path": .string(file.path), "docs": [.string(w)],
                                             "views": .object([w: ["keptOrbitals": kept, "localizedOrbitals": true, "localizationMethod": "pipekMezey"]])])
        let sl = await call("session.load", ["path": .string(file.path)])
        let view = sl["result"]?["docs"]?.arrayValue?.first?["view"] ?? .null
        check("session: kept orbitals and localisation", view["keptOrbitals"]?.arrayValue?.first?["index"]?.intValue == 5
              && view["keptOrbitals"]?.arrayValue?.first?["localized"]?.boolValue == true && view["localizedOrbitals"]?.boolValue == true
              && view["localizationMethod"]?.stringValue == "pipekMezey", "\(err(sv)) \(err(sl)) \(sl)")

        guard let dir = dataDirectory else { return }
        do {   // the user chooses the checkpoint of an output
            let wfn = URL(fileURLWithPath: dir).appendingPathComponent("io/wfn"), fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("vv-attach-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: tmp) }
            try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            for n in ["w2.log"] { try? fm.copyItem(at: wfn.appendingPathComponent(n), to: tmp.appendingPathComponent("run.log")) }
            let d = await call("doc.open", ["path": .string(tmp.appendingPathComponent("run.log").path)])["result"]?["docId"]?.stringValue ?? ""
            check("formchk: what its errors mean", Formchk.unreadable("Error termination in NtrErr:\nNtrErr Called from FileIO.", name: "a.chk")?.contains("another Gaussian version") == true
                  && Formchk.unreadable("Missing data for FChkPn.", name: "a.chk") != nil && Formchk.unreadable("disk full", name: "a.chk") == nil, "")
            func attach(_ n: String, _ force: Bool = false) async -> JSON {
                await call("doc.attachCheckpoint", ["docId": .string(d), "path": .string(wfn.appendingPathComponent(n).path), "force": .bool(force)])
            }
            let atoms = await attach("w4.fchk", true), energy = await attach("w3.fchk"), kind = await attach("w2.log"), right = await attach("w2.fchk")
            check("data: attach a checkpoint", right["result"]?["hasWavefunction"]?.boolValue == true && right["result"]?["companions"]?.arrayValue?.contains { $0["fileName"]?.stringValue == "w2.fchk" } == true, err(right))
            check("data: attach another calculation's checkpoint", atoms["error"] != nil && energy["error"]?["code"]?.stringValue == "other_calculation" && kind["error"]?["code"]?.stringValue == "bad_request",
                  "\(err(atoms)) \(err(energy)) \(err(kind))")
        }
        let base = URL(fileURLWithPath: dir).appendingPathComponent("analysis")

        // Both localisations of STO-3G water: a core, two O–H bonds and two lone pairs.
        let o = docId(await call("doc.open", ["path": .string(base.appendingPathComponent("water_sto3g.molden").path)]))
        for method in ["ibo", "pm"] {
            let l = await call("analysis.localizedOrbitals", ["docId": .string(o), "method": .string(method)])
            let labels = l["result"]?["orbitals"]?.arrayValue?.compactMap { $0["label"]?.stringValue } ?? []
            check("data: \(method) orbitals of water", l["result"]?["methodUsed"]?.stringValue == method && labels.count == 5
                  && labels.filter { $0.contains("H") }.count == 2, "\(labels) \(err(l))")
            let s = await call("analysis.orbitalSurface", ["docId": .string(o), "orbital": 2, "localized": true, "method": .string(method), "quality": "draft"])
            check("data: \(method) orbital surface", triangles(s) > 50, err(s))
        }
        let badMethod = await call("analysis.localizedOrbitals", ["docId": .string(o), "method": "boys"])
        check("data: unknown localisation refused", code(badMethod) == "bad_request", err(badMethod))
        // Valence-only xtb orbitals localise too.
        let x = docId(await call("doc.open", ["path": .string(base.appendingPathComponent("h2co_xtb.molden").path)]))
        let xl = await call("analysis.localizedOrbitals", ["docId": .string(x)])
        check("data: intrinsic bond orbitals from valence-only xtb", xl["result"]?["methodUsed"]?.stringValue == "ibo"
              && (xl["result"]?["orbitals"]?.arrayValue?.count ?? 0) == 6, err(xl))

        // Elements outside the minimal basis: the Pipek–Mezey orbitals come back, and the reason with them.
        let water = (try? String(contentsOf: base.appendingPathComponent("water_sto3g.molden"), encoding: .utf8)) ?? ""
        let iodine = water.replacingOccurrences(of: "O    1   8 ", with: "I    1  53 ")
        let i = docId(await call("doc.openText", ["text": .string(iodine), "fileName": "iodine.molden"]))
        let il = await call("analysis.localizedOrbitals", ["docId": .string(i), "method": "ibo"])
        check("data: element without a minimal basis falls back to Pipek–Mezey", iodine != water && il["result"]?["methodUsed"]?.stringValue == "pm"
              && (il["result"]?["note"]?.stringValue ?? "").contains("not I"), err(il))

        // HCN → HNC: the orbitals of five points matched, one track drawn at each of them.
        let files = (0..<5).map { base.appendingPathComponent("hcn_path_\($0).molden") }
        do {
            var frames: [Molecule] = [], wfs: [Wavefunction] = []
            for f in files {
                let r = try MoldenFile.read(url: f)
                frames.append(r.molecule)
                if let wf = r.wavefunction { wfs.append(wf) }
            }
            let xyz = frames.map { m in
                (["\(m.atoms.count)", "point"] + m.atoms.map { "\(Elements.symbol($0.atomicNumber)) \($0.position.x) \($0.position.y) \($0.position.z)" }).joined(separator: "\n")
            }.joined(separator: "\n")
            let h = docId(await call("doc.openText", ["text": .string(xyz), "fileName": "hcn_path.xyz"]))
            let set = await call("analysis.pathOrbitalSettings", ["docId": .string(h)])
            check("data: path settings", set["result"]?["frameCount"]?.intValue == 5 && set["result"]?["fromProfile"]?.boolValue == false
                  && set["result"]?["method"]?.stringValue == "B3LYP", err(set))
            let prog = GridProgress()
            let steps = Array(0..<5)
            let tracked = try await Engine.trackOrbitals(wfs, steps: steps, progress: prog)
            await PathOrbitalStore.shared.put(h, steps: steps, result: tracked)
            let j = Engine.pathJSON(tracked, steps: steps, program: .xtb, frameCount: 5, defaultFrame: nil, fromProfile: false)
            let changes = j["tracks"]?.arrayValue?.compactMap { $0["change"]?.doubleValue } ?? []
            check("data: followed orbitals, the reacting ones first", !changes.isEmpty && changes == changes.sorted(by: >)
                  && !(j["reacting"]?.arrayValue ?? []).isEmpty && j["defaultFrame"]?.intValue == 4, "\(j)")
            var sizes: [Int] = []
            for k in 0..<5 {
                sizes.append(triangles(await call("analysis.orbitalSurface", ["docId": .string(h), "track": 0, "pathFrame": .number(Double(k)), "quality": "draft"])))
            }
            check("data: a followed orbital drawn at every point", sizes.allSatisfy { $0 > 50 } && Set(sizes).count > 1, "\(sizes)")
            let off = await call("analysis.orbitalSurface", ["docId": .string(h), "track": 0, "pathFrame": 5, "quality": "draft"])
            check("data: a point outside the path is refused", code(off) == "bad_request", err(off))
            prog.cancel()
            var cancelled = false
            do { _ = try await Engine.trackOrbitals(wfs, steps: steps, progress: prog) } catch { cancelled = error is CancellationError || (error as? RPCError)?.code == "cancelled" }
            check("data: matching stops when cancelled", cancelled, "")
            _ = await call("analysis.clearPathOrbitals", ["docId": .string(h)])
            let gone = await call("analysis.orbitalSurface", ["docId": .string(h), "track": 0, "pathFrame": 0])
            check("data: cleared path orbitals", code(gone) == "not_found", err(gone))
        } catch { check("data: path orbitals", false, "\(error)") }
    }
}
