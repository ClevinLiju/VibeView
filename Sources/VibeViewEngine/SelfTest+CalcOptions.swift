import Foundation

// `--selftest` checks for the setup options that are read back from an input: a spec goes to calc.preview, the text it
// gives to calc.parseGeometry, and the setup that is read must ask for the same input again. Also calc.solvents, what is
// named under "Not carried over", and the populations of a GOAT ensemble.

extension SelfTest {
    static func runCalcOptions(call: Call, check: Report, err: (JSON) -> String) async {
        let peroxide = "4\nchain\nH 0.95 0 0\nO 0 0 0\nO 0 1.45 0\nH -0.95 1.45 0\n"
        func preview(_ spec: [String: JSON]) async -> (text: String, reply: JSON) {
            let r = await call("calc.preview", ["geometry": ["text": .string(peroxide)], "spec": .object(spec)])
            return (r["result"]?["input"]?.stringValue ?? "", r)
        }
        func setup(_ text: String, _ file: String) async -> (JSON, String?) {
            let r = await call("calc.parseGeometry", ["text": .string(text), "fileName": .string(file)])["result"] ?? .null
            return (r["setup"] ?? .null, r["task"]?.stringValue)
        }
        let files = ["gaussian": "a.gjf", "orca": "a.inp", "qchem": "a.in"]
        let base: [String: JSON] = ["method": "B3LYP", "basis": "def2-SVP", "charge": 0, "multiplicity": 1]
        let ethanol: JSON = ["epsilon": 24.852, "refractiveIndex": 1.3611, "acidity": 0.37, "basicity": 0.48, "surfaceTension": 31.62, "aromaticity": 0, "halogenicity": 0.25]
        let pcm: JSON = ["epsilon": 10.5, "refractiveIndex": 1.4]
        let frozen: [String: JSON] = ["frozenAtoms": [0, 3], "frozenCoordinates": [[1, 2], [0, 1, 2], [0, 1, 2, 3]]]
        let path: [String: JSON] = ["direction": "both", "maxPoints": 35, "stepSize": 0.12, "hessian": "calculate", "massWeighted": true]
        var cases: [(String, String, [String: JSON])] = []
        for p in ["gaussian", "orca", "qchem"] {
            cases.append((p, "frozen", ["task": "optimize"].merging(frozen) { a, _ in a }))
            cases.append((p, "frozen TS", ["task": "transitionState"].merging(frozen) { a, _ in a }))
            cases.append((p, "state", ["task": "optimizeAndFrequencies", "excitedStates": ["roots": 6, "tammDancoff": true, "root": 3]]))
            cases.append((p, "triplet state", ["task": "optimize", "excitedStates": ["roots": 4, "root": 1, "rootTriplet": true]]))
            cases.append((p, "path", ["task": "irc", "irc": .object(path)]))
            cases.append((p, "custom PCM", ["task": "energy", "solvation": ["model": "cpcm", "custom": pcm]]))
        }
        cases.append(("gaussian", "custom SMD", ["task": "energy", "solvation": ["model": "smd", "custom": ethanol]]))
        cases.append(("orca", "custom SMD", ["task": "energy", "solvation": ["model": "smd", "custom": ethanol]]))
        cases.append(("orca", "solvent with a space", ["task": "energy", "solvation": ["model": "cpcm", "solvent": "formic acid"]]))
        cases.append(("gaussian", "path from a file", ["task": "irc", "irc": ["direction": "reverse", "hessian": "read", "hessianFile": "ts.chk", "algorithm": "GS2"]]))
        cases.append(("orca", "path from a file", ["task": "irc", "irc": ["direction": "downhill", "hessian": "read", "hessianFile": "my ts.hess", "algorithm": "Morokuma"]]))
        cases.append(("orca", "followed state", ["task": "optimize", "excitedStates": ["roots": 4, "root": 2, "followRoot": true]]))
        for (p, name, options) in cases {
            let spec = base.merging(options) { _, b in b }.merging(["program": .string(p)]) { _, b in b }
            let first = await preview(spec)
            let (s, task) = await setup(first.text, files[p]!)
            // What the dialog sends for the setup it was filled with.
            var again = spec
            for k in ["frozenAtoms", "frozenCoordinates", "excitedStates", "irc", "solvation"] { again[k] = s[k].flatMap { $0 == .null ? nil : $0 } }
            again["extraInput"] = s["extraInput"]
            again["extraKeywords"] = p == "orca" ? .array((s["extraKeywords"]?.arrayValue ?? []).filter { !["B3LYP", "def2-SVP"].contains($0.stringValue ?? "") }) : s["extraKeywords"]
            again["task"] = task.map { .string($0) }
            let second = await preview(again)
            check("calc options \(p): \(name) is read back", !first.text.isEmpty && first.text == second.text && s["notCarried"]?.arrayValue?.isEmpty == true
                  && (s["extraInput"]?.stringValue ?? "").isEmpty, "\(s)\n--- written\n\(first.text)--- again\n\(second.text)" + err(first.reply) + err(second.reply))
        }
        let (fs, _) = await setup((await preview(base.merging(["program": "orca", "task": "optimize"].merging(frozen) { a, _ in a }) { _, b in b })).text, "a.inp")
        check("calc options: frozen atoms as sent", fs["frozenAtoms"] == [0, 3] && fs["frozenCoordinates"] == [[1, 2], [0, 1, 2], [0, 1, 2, 3]], "\(fs)")

        // Files written by hand.
        let xyz = "H 0.95 0 0\nO 0 0 0\nO 0 1.45 0\nH -0.95 1.45 0\n"
        func dropped(_ s: JSON) -> [String] { s["notCarried"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        var (h, _) = await setup("# B3LYP/6-31G(d) Opt=ModRedundant\n\nt\n\n0 1\nH -1 0.95 0 0\nO 0 0 0 0\nO 0 0 1.45 0\nH 0 -0.95 1.45 0\n\nB 2 3 1.60 F\n2 3 F\nD * 2 3 * F\nB 1 2 S 5 0.1\n\n", "a.gjf")
        check("calc options: Gaussian freeze codes and ModRedundant", h["frozenAtoms"] == [0] && h["frozenCoordinates"] == [[1, 2]] && dropped(h).count == 3
              && dropped(h).contains { $0.contains("1.60") } && dropped(h).contains { $0.contains("*") } && dropped(h).contains { $0.contains("S 5") }, "\(h)")
        (h, _) = await setup("! B3LYP def2-SVP Opt\n%geom Constraints\n  { C 0:1 C }\n  { B 1 2 1.45 C }\nend\n  MaxStep 0.1\nend\n* xyz 0 1\n\(xyz)*\n", "a.inp")
        check("calc options: ORCA ranges and values", h["frozenAtoms"] == [0, 1] && h["frozenCoordinates"] == [[1, 2]] && (h["extraInput"]?.stringValue ?? "").contains("MaxStep 0.1")
              && !(h["extraInput"]?.stringValue ?? "").contains("Constraints"), "\(h)")
        (h, _) = await setup("! B3LYP def2-SVP Opt\n%geom\n  Constraints\n    { B * * C }\n  end\nend\n* xyz 0 1\n\(xyz)*\n", "a.inp")
        check("calc options: ORCA constraints it can't hold stay as input", (h["extraInput"]?.stringValue ?? "").contains("{ B * * C }") && h["frozenAtoms"] == [], "\(h)")
        (h, _) = await setup("$molecule\n0 1\n\(xyz)$end\n$rem\nJOBTYPE opt\nMETHOD hf\nBASIS sto-3g\n$end\n$opt\nFIXED\n1:2 XYZ\nENDFIXED\n$end\n", "a.in")
        check("calc options: Q-Chem ranges", h["frozenAtoms"] == [0, 1] && (h["extraInput"]?.stringValue ?? "").isEmpty, "\(h)")
        (h, _) = await setup("$molecule\n0 1\n\(xyz)$end\n$rem\nJOBTYPE opt\nMETHOD hf\nBASIS sto-3g\n$end\n$opt\nFIXED\n1 XY\nENDFIXED\n$end\n", "a.in")
        check("calc options: Q-Chem partly fixed atoms stay as input", (h["extraInput"]?.stringValue ?? "").contains("1 XY") && h["frozenAtoms"] == [], "\(h)")
        (h, _) = await setup("# B3LYP/6-31G(d) SCRF=(PCM,Solvent=Water,Read)\n\nt\n\n0 1\n\(xyz)\nEps=60.0\nRadii=UFF\n\n", "a.gjf")
        check("calc options: a PCM section it can't hold is named", dropped(h).contains { $0.contains("Read") }, "\(h)")

        // The solvent lists.
        func solvents(_ p: String, _ model: String, _ name: String) async -> JSON {
            await call("calc.solvents", ["program": .string(p), "model": .string(model), "solvent": .string(name)])["result"] ?? .null
        }
        let g = await solvents("gaussian", "smd", "dcm"), x = await solvents("xtb", "alpb", "formamide")
        check("calc.solvents", (g["solvents"]?.arrayValue?.count ?? 0) > 175 && g["match"]?.stringValue == "Dichloromethane" && x["match"] == .null
              && x["solvents"]?.arrayValue?.count == 25, "\(g["match"] ?? .null) \(x)")
        let bad = await call("calc.solvents", ["program": "orca", "model": "nonsense"])
        check("calc.solvents: unknown model", bad["error"]?["code"]?.stringValue == "bad_request", err(bad))
        let odd = await preview(base.merging(["program": "orca", "task": "energy", "solvation": ["model": "smd", "solvent": "phenol"]]) { _, b in b })
        check("calc.preview names a solvent the program doesn't know", odd.reply["result"]?["notes"]?.arrayValue?.first?.stringValue?.contains("phenol") == true, "\(odd.reply)")

        // GOAT's ensemble opens on its lowest conformer with populations. Two conformers 1 kcal/mol (0.00159360 Eh) apart at
        // 298.15 K: 1/(1 + exp(-1/0.592484)) = 84.4 %.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-goat-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let frames = "2\n-1.00000000\nH 0 0 0\nH 0 0 0.74\n2\n-0.99840640\nH 0 0 0\nH 0 0 0.80\n"
        for (name, kind) in [("bu.finalensemble.xyz", "conformers"), ("bu.scan.xyz", "trajectory")] {
            let file = dir.appendingPathComponent(name)
            try? frames.write(to: file, atomically: true, encoding: .utf8)
            let o = await call("doc.open", ["path": .string(file.path)])
            let f = await call("doc.frames", ["docId": o["result"]?["docId"] ?? .null])["result"] ?? .null
            let share = f["populations"]?.arrayValue?.first?.doubleValue
            check("doc.frames \(name)", f["kind"]?.stringValue == kind && (kind == "conformers" ? abs((share ?? 0) - 0.8439) < 0.0005 && f["home"]?.intValue == 0 : share == nil), "\(f)" + err(o))
        }
    }
}
