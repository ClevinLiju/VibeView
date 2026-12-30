import Foundation
import MolCore
import MolIO
#if os(Windows)
import WinSDK
#endif

// Regressions from the engine review: saving Gaussian inputs, the Calculation Setup's remembered defaults, what is kept
// for closed documents, sessions with odd contents, the Files browser's format cache.
extension SelfTest {
    static let gaussianTwoSteps = """
    %nprocshared=8
    %mem=2GB
    %chk=water.chk
    #p wB97XD/def2TZVP opt=modredundant scrf=(smd,solvent=water)

    water, two steps

    0 1
    O    0.000000    0.000000    0.117300
    H    0.000000    0.757200   -0.469200
    H    0.000000   -0.757200   -0.469200

    B 1 2 F

    --Link1--
    %chk=water.chk
    #p wB97XD/def2TZVP freq geom=allcheck guess=read


    """

    static func runAudit(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String) async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-audit-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func read(_ name: String) -> String { ((try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "").replacingOccurrences(of: "\r\n", with: "\n") }

        // Gaussian input: open, edit, save. Route, Link 0, ModRedundant line and the second step stay.
        let gjf = dir.appendingPathComponent("w.gjf")
        try? gaussianTwoSteps.write(to: gjf, atomically: true, encoding: .utf8)
        let o = await call("doc.open", ["path": .string(gjf.path)])
        let id = o["result"]?["docId"]?.stringValue ?? ""
        _ = await call("edit.apply", ["docId": .string(id), "op": ["type": "setDistance", "atoms": [0, 1], "value": 1.25]])
        let saved = await call("doc.save", ["docId": .string(id), "path": .string(dir.appendingPathComponent("w2.gjf").path), "format": "gaussianInput"])
        let t = read("w2.gjf"), low = t.lowercased()
        let jobs = (try? GaussianInputReader.parse(t)) ?? []
        check("audit: saved Gaussian input keeps its setup", low.contains("wb97xd/def2tzvp opt=modredundant") && low.contains("%nprocshared=8") && low.contains("%mem=2gb")
              && low.contains("solvent=water") && t.contains("B 1 2 F") && low.contains("--link1--") && low.contains("geom=allcheck") && t.contains("water, two steps"), err(saved) + (t.isEmpty ? "nothing written" : ""))
        check("audit: saved Gaussian input has the edited structure", jobs.count == 2 && jobs[0].molecule.atoms.count == 3
              && abs(jobs[0].molecule.distance(0, 1) - 1.25) < 1e-4, "\(jobs.count) jobs")
        for (method, key) in [("doc.export", "text"), ("doc.exportAs", "text")] {
            let e = await call(method, ["docId": .string(id), "format": "gaussianInput"])
            check("audit: \(method) keeps the Gaussian setup", e["result"]?[key]?.stringValue?.lowercased().contains("freq geom=allcheck") == true, err(e))
        }
        let console = await call("command.execute", ["docId": .string(id), "line": .string("save \"" + dir.appendingPathComponent("w3.gjf").path + "\"")])
        check("audit: console save keeps the Gaussian setup", read("w3.gjf").lowercased().contains("freq geom=allcheck") && read("w3.gjf").contains("B 1 2 F"), err(console))
        let s2 = await call("doc.summary", ["docId": .string(id)])
        check("audit: saved document is unmodified", s2["result"]?["isDirty"]?.boolValue == false, err(s2))

        // Remembered defaults of the Calculation Setup in files written outside it.
        CalcDefaults.install(ProgramPaths())
        let w = await call("doc.openText", ["text": .string(waterXYZ), "fileName": "water.xyz"])
        let wid = w["result"]?["docId"]?.stringValue ?? ""
        func written(_ f: String) async -> String { await call("doc.export", ["docId": .string(wid), "format": .string(f)])["result"]?["text"]?.stringValue ?? "" }
        let plain = await written("gaussianInput")
        check("audit: no cores or memory until chosen", !plain.isEmpty && !plain.contains("%nproc") && !plain.contains("%mem"), String(plain.prefix(60)))
        let set = await call("calc.setDefaults", ["programs": ["gaussian": ["method": "M062X", "basis": "6-311+G(d,p)"], "orca": ["method": "PBE0", "basis": "def2-TZVP"]],
                                                  "nprocs": 6, "memoryMB": 3000])
        let g = await written("gaussianInput"), orca = await written("orcaInput"), qc = await written("qchemInput")
        check("audit: remembered defaults", g.contains("M062X/6-311+G(d,p)") && g.contains("%nprocshared=6") && orca.contains("PBE0") && orca.contains("def2-TZVP")
              && qc.contains("$molecule"), err(set))
        let badDefaults = await call("calc.setDefaults", ["nprocs": -4])
        check("audit: bad defaults refused", badDefaults["error"]?["code"]?.stringValue == "bad_request", "")
        _ = await call("calc.setDefaults", [:])
        let reset = await written("gaussianInput")
        check("audit: defaults reset", reset == plain, "")

        // Layers go with their document.
        let la = await call("layer.add", ["docId": .string(wid), "name": "a"])
        let layer = la["result"]?["layer"]?["layerId"]?.stringValue ?? ""
        _ = await call("doc.close", ["docId": .string(wid)])
        let ls = await call("layer.remove", ["docId": .string(wid), "layerId": .string(layer)])
        check("audit: layers released on close", !layer.isEmpty && ls["error"]?["code"]?.stringValue == "not_found", "'\(layer)' " + err(la) + err(ls))

        // Sessions: bonds to atoms that don't exist, an unknown element, a NaN charge.
        let session = #"{"format":"vibeview-session","version":1,"documents":[{"title":"odd","molecule":{"atoms":[{"id":0,"atomicNumber":6,"position":[0,0,0],"charge":0},{"id":1,"atomicNumber":4000,"position":[0,0,1.4],"charge":0}],"bonds":[{"a":0,"b":1,"order":1},{"a":7,"b":0,"order":1},{"a":-3,"b":1,"order":2}],"charge":0,"multiplicity":1,"title":"odd"}}]}"#
        let sp = dir.appendingPathComponent("odd.vibeview")
        try? session.write(to: sp, atomically: true, encoding: .utf8)
        let sl = await call("session.load", ["path": .string(sp.path)])
        let sid = sl["result"]?["docs"]?.arrayValue?.first?["docId"]?.stringValue ?? ""
        let sm = await call("doc.molecule", ["docId": .string(sid)])
        check("audit: session with odd bonds", sm["result"]?["atoms"]?.arrayValue?.count == 2 && sm["result"]?["bonds"]?.arrayValue?.count == 1, err(sl) + err(sm))
        var m = Molecule(atoms: [Atom(id: 0, atomicNumber: 6, position: .zero)])
        m.atoms[0].charge = .nan
        let back = try? JSON.parse(JSON.encode(m).serialized()).decode(Molecule.self)
        check("audit: NaN charge survives a session", back?.atoms.first?.charge.isNaN == true, "")

        // An edit that throws atoms out of range is refused and leaves the document alone.
        let far = await call("edit.apply", ["docId": .string(id), "op": ["type": "moveAtoms", "atoms": [0], "delta": [1e300, 0, 0]]])
        check("audit: absurd move refused", far["error"]?["code"]?.stringValue == "bad_request", "")

        // Files browser: same answer twice, a rewritten file is looked at again, cloud attributes are recognised.
        let f = dir.appendingPathComponent("job.out")
        try? "nothing yet".write(to: f, atomically: true, encoding: .utf8)
        func format() async -> String? {
            await call("files.list", ["folder": .string(dir.path)])["result"]?["entries"]?.arrayValue?.first { $0["name"]?.stringValue == "job.out" }?["format"]?.stringValue
        }
        let f1 = await format(), f2 = await format()
        try? " Entering Gaussian System, Link 0=g16\n Initial command:\n Gaussian 16:  ES64L-G16RevC.01  3-Jul-2019\n".write(to: f, atomically: true, encoding: .utf8)
        let f3 = await format()
        check("audit: file formats are looked up again after a change", f1 == f2 && f3 == "gaussianOutput", "\(f1 ?? "nil") → \(f3 ?? "nil")")
        check("audit: online-only files", FormatCache.isOnline(attributes: 0x40_0020) && FormatCache.isOnline(attributes: 0x1000) && !FormatCache.isOnline(attributes: 0x20)
              && FormatCache.info(f)?.online == false && FormatCache.byName(URL(fileURLWithPath: "C:/a/CONTCAR")) == .poscar, "")

        // A request that works on a thread of its own leaves no handle behind.
        #if os(Windows)
        func handles() -> Int { var n: DWORD = 0; _ = GetProcessHandleCount(GetCurrentProcess(), &n); return Int(n) }
        let methanol: JSON = ["smiles": "CO", "target": "none"]
        for _ in 0..<5 { _ = await call("structure.fromSMILES", methanol) }
        let h0 = handles()
        for _ in 0..<200 { _ = await call("structure.fromSMILES", methanol) }
        let h1 = handles()
        check("audit: no thread handles left", h1 - h0 < 50, "\(h0) → \(h1) after 200 requests")
        #endif

        // A NUL character in a path ended the program; every method with a path refuses it.
        for m in ["session.save", "session.load", "doc.open", "doc.save", "files.list", "files.convert", "md.load", "layer.load", "collection.open"] {
            let k = m == "files.list" ? "folder" : "path"
            let r = await call(m, ["docId": .string(wid), "docs": .array([.string(wid)]), "format": "xyz", k: "\0x"])
            check("audit: NUL in the path of \(m)", r["error"]?["code"]?.stringValue == "bad_request", err(r))
        }
        let nulLine = await call("command.execute", ["docId": .string(wid), "line": "open \0x.xyz"])
        check("audit: NUL in a console line", nulLine["error"]?["code"]?.stringValue == "bad_request", err(nulLine))
        let vv = dir.appendingPathComponent("nul.vibeview")
        try? #"{"format":"vibeview-session","version":1,"documents":[{"sourceFile":"\u0000x","molecule":null}]}"#.write(to: vv, atomically: true, encoding: .utf8)
        let nulSession = await call("session.load", ["path": .string(vv.path)])
        check("audit: NUL in a session's source file", nulSession["result"] != nil, err(nulSession))

        // A session may not lead to another computer unless the user agrees (Windows would sign in there).
        let net = dir.appendingPathComponent("net.vibeview")
        try? #"{"format":"vibeview-session","version":1,"documents":[{"sourceFile":"\\\\192.0.2.1\\s\\x.xyz","molecule":null,"view":{"trajectoryFile":"//192.0.2.1/s/x.xtc"}}]}"#.write(to: net, atomically: true, encoding: .utf8)
        let t0 = Date()
        let asked = await call("session.load", ["path": .string(net.path)])
        let skipped = await call("session.load", ["path": .string(net.path), "network": "skip"])
        check("audit: network files in a session are asked about", asked["error"]?["code"]?.stringValue == "needs_approval"
              && skipped["result"] != nil && Date().timeIntervalSince(t0) < 2, err(asked))
        let gro = await call("doc.openText", ["text": "water\n    1\n    1SOL     OW    1   0.1x0   0.100   0.100\n   1.0 1.0 1.0\n", "fileName": "water.gro"])
        check("audit: a damaged .gro file says what is wrong", gro["error"]?["code"]?.stringValue == "parse_error"
              && gro["error"]?["message"]?.stringValue == "GRO line 3: bad coordinates", err(gro))
        let atom = await call("doc.openText", ["text": "1\nx\nO 0 0 0\n", "format": "xyz"])["result"]?["docId"]?.stringValue ?? ""
        let ext = await call("calc.run", ["docId": .string(atom), "spec": ["program": "orca", "method": "HF", "basis": "def2-SVP"],
                                          "directory": .string(dir.appendingPathComponent("never").path), "inputText": "! ExtOpt\n%method ProgExt \"x.cmd\" end\n* xyz 0 1\nO 0 0 0\n*\n"])
        check("audit: inputs that start programs are asked about", ext["error"]?["code"]?.stringValue == "needs_approval"
              && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("never").path), err(ext))

        let far2 = await call("calc.run", ["docId": .string(atom), "spec": ["program": "gaussian", "method": "HF", "basis": "3-21G"],
                                           "directory": .string(dir.appendingPathComponent("never").path), "inputText": "%oldchk=\\\\192.0.2.1\\s\\x.chk\n# hf/3-21g\n\nt\n\n0 1\nO 0 0 0\n\n"])
        check("audit: inputs that lead to another computer are asked about", far2["error"]?["code"]?.stringValue == "needs_approval", err(far2))

        // Two jobs started in the same second get a folder each.
        let old = CalcFolders.root
        CalcFolders.set(dir.path)
        let folders = await withTaskGroup(of: String.self) { g in
            for _ in 0..<8 { g.addTask { Engine.defaultJobDirectory(name: "a", program: "xtb").path } }
            return await g.reduce(into: Set<String>()) { $0.insert($1) }
        }
        CalcFolders.set(old == CalcFolders.defaultRoot ? nil : old.path)
        check("audit: job folders are distinct", folders.count == 8, "\(folders.count) of 8")
    }
}
