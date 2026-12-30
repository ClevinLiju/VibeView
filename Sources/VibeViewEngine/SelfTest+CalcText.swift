import Foundation

// `--selftest` checks for a Calculation Setup without a document: calc.parseGeometry (XYZ, bare Cartesian lines,
// Z-matrix, Gaussian / ORCA / Q-Chem inputs, errors with line numbers, charge / multiplicity) and calc.preview /
// calc.run taking `geometry` text instead of a docId.

extension SelfTest {
    static func runCalcText(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String) async {
        func parse(_ text: String, _ fileName: String? = nil) async -> JSON {
            var p: [String: JSON] = ["text": .string(text)]
            if let f = fileName { p["fileName"] = .string(f) }
            return await call("calc.parseGeometry", .object(p))["result"] ?? .null
        }
        func summary(_ r: JSON) -> String {
            "ok=\(r["ok"]?.boolValue ?? false) n=\(r["atomCount"]?.intValue ?? -1) \(r["formula"]?.stringValue ?? "") \(r["format"]?.stringValue ?? "") "
                + "errors=\(r["errors"]?.arrayValue?.map { "\($0["line"]?.intValue ?? 0):\($0["message"]?.stringValue ?? "")" } ?? [])"
        }
        func firstError(_ r: JSON) -> (Int?, String) {
            let e = r["errors"]?.arrayValue?.first
            return (e?["line"]?.intValue, e?["message"]?.stringValue ?? "")
        }

        // XYZ with a count line
        let x = await parse(waterXYZ)
        check("calc.parseGeometry XYZ", x["ok"]?.boolValue == true && x["atomCount"]?.intValue == 3 && x["formula"]?.stringValue == "H2O"
              && x["format"]?.stringValue == "xyz" && x["electrons"]?.intValue == 10 && x["consistent"]?.boolValue == true, summary(x))

        // bare Cartesian lines with a charge / multiplicity line, a Gaussian freeze flag and a CRLF line end
        let cart = "\n0 2\r\nC   0.0 0.0 0.0\nH 0 1.09 0.0 0.0\nH  -0.545 0.944 0.0\nH -0.545 -0.944 0.0\n\n"
        let c = await parse(cart)
        check("calc.parseGeometry Cartesian lines", c["ok"]?.boolValue == true && c["atomCount"]?.intValue == 4 && c["formula"]?.stringValue == "CH3"
              && c["format"]?.stringValue == "cartesian" && c["multiplicity"]?.intValue == 2 && c["chargeGiven"]?.boolValue == true
              && c["consistent"]?.boolValue == true, summary(c))

        // charge / multiplicity that don't fit the electron count
        let bad = await parse("0 1\nC 0 0 0\nH 1.09 0 0\nH -0.545 0.944 0\nH -0.545 -0.944 0\n")
        check("calc.parseGeometry inconsistent multiplicity", bad["ok"]?.boolValue == true && bad["consistent"]?.boolValue == false
              && bad["electrons"]?.intValue == 9, summary(bad))

        // a bad Cartesian line is named by its line number
        let typo = await parse("O 0.0 0.0 0.117\nH 0.0 0.757 -0.469\nH 0.0 -0.757 x\n")
        let (tl, tm) = firstError(typo)
        check("calc.parseGeometry error line (Cartesian)", typo["ok"]?.boolValue == false && tl == 3 && tm.contains("Element x y z"), summary(typo))
        let unk = await parse("O 0 0 0.117\nQq 0 0.757 -0.469\nH 0 -0.757 -0.469\n")
        check("calc.parseGeometry unknown element line", unk["ok"]?.boolValue == false && firstError(unk).0 == 2, summary(unk))

        // a word that only begins like an element is no atom
        let word = await parse("garbage"), helium = await parse("He")
        check("calc.parseGeometry a word is no atom", word["ok"]?.boolValue == false && firstError(word).1.contains("garbage")
              && helium["ok"]?.boolValue == true && helium["formula"]?.stringValue == "He", summary(word) + summary(helium))

        // Gaussian Z-matrix with variables
        let zm = "0 1\nO\nH 1 r\nH 1 r 2 a\n\nr 0.96\na 104.5\n"
        let z = await parse(zm)
        check("calc.parseGeometry Z-matrix", z["ok"]?.boolValue == true && z["atomCount"]?.intValue == 3 && z["formula"]?.stringValue == "H2O"
              && z["format"]?.stringValue == "zmatrix", summary(z))
        // a missing variable points at the row that uses it
        let zbad = await parse("0 1\nO\nH 1 r\nH 1 r 2 a\n\nr 0.96\n")
        let (zl, zmsg) = firstError(zbad)
        check("calc.parseGeometry Z-matrix error line", zbad["ok"]?.boolValue == false && zl == 4 && zmsg.contains("'a'"), summary(zbad))
        // ORCA "* int" block
        let oi = await parse("* int 0 1\nO 0 0 0 0.0 0.0 0.0\nH 1 0 0 0.96 0.0 0.0\nH 1 2 0 0.96 104.5 0.0\n*\n")
        check("calc.parseGeometry ORCA * int", oi["ok"]?.boolValue == true && oi["atomCount"]?.intValue == 3, summary(oi))

        // whole input files: program, route hints, charge / multiplicity
        let gjf = "%chk=w.chk\n#p B3LYP/6-31G(d) Opt Freq\n\nwater cation\n\n1 2\nO 0.0 0.0 0.117\nH 0.0 0.757 -0.469\nH 0.0 -0.757 -0.469\n\n"
        let g = await parse(gjf, "w.gjf")
        check("calc.parseGeometry Gaussian input", g["ok"]?.boolValue == true && g["program"]?.stringValue == "gaussian"
              && g["method"]?.stringValue?.uppercased() == "B3LYP" && g["basis"]?.stringValue == "6-31G(d)"
              && g["task"]?.stringValue == "optimizeAndFrequencies" && g["charge"]?.intValue == 1 && g["multiplicity"]?.intValue == 2
              && g["title"]?.stringValue == "water cation" && g["consistent"]?.boolValue == true, summary(g) + " \(g["method"] ?? .null) \(g["task"] ?? .null)")
        let inp = "! B3LYP D3BJ def2-SVP Opt\n\n* xyz 0 1\nO 0.0 0.0 0.117\nH 0.0 0.757 -0.469\nH 0.0 -0.757 -0.469\n*\n"
        let o = await parse(inp, "w.inp")
        let kw = o["keywords"]?.arrayValue?.compactMap(\.stringValue) ?? []
        check("calc.parseGeometry ORCA input", o["ok"]?.boolValue == true && o["program"]?.stringValue == "orca" && kw.contains("def2-SVP")
              && o["task"]?.stringValue == "optimize", summary(o) + " \(kw)")
        let qin = "$molecule\n0 1\nO 0.0 0.0 0.117\nH 0.0 0.757 -0.469\nH 0.0 -0.757 -0.469\n$end\n\n$rem\n  JOBTYPE opt\n  METHOD b3lyp\n  BASIS def2-svp\n$end\n"
        let q = await parse(qin, "w.in")
        check("calc.parseGeometry Q-Chem input", q["ok"]?.boolValue == true && q["program"]?.stringValue == "qchem"
              && q["method"]?.stringValue?.lowercased() == "b3lyp" && q["task"]?.stringValue == "optimize", summary(q))
        // the rest of an input file's setup (CalcInputSetup): cores, memory, reference, dispersion, solvation, TD, limits, extras
        let gfull = "%nprocshared=8\n%mem=16GB\n#p UB3LYP/def2-TZVP Opt(Tight,MaxCycles=50) TD(NStates=6) EmpiricalDispersion=GD3BJ "
            + "SCRF=(SMD,Solvent=Acetonitrile) Int=UltraFine SCF=(MaxCycle=200,XQC)\n\ncation\n\n1 2\nO 0.0 0.0 0.117\nH 0.0 0.757 -0.469\nH 0.0 -0.757 -0.469\n\n"
        let gs = (await parse(gfull, "c.gjf"))["setup"] ?? .null
        let gx = gs["extraKeywords"]?.arrayValue?.compactMap(\.stringValue) ?? []
        check("calc.parseGeometry Gaussian setup", gs["nprocs"]?.intValue == 8 && gs["memoryMB"]?.intValue == 16384 && gs["unrestricted"]?.boolValue == true
              && gs["dispersion"]?.stringValue == "d3bj" && gs["solvation"]?["model"]?.stringValue == "smd" && gs["solvation"]?["solvent"]?.stringValue == "Acetonitrile"
              && gs["excitedStates"]?["roots"]?.intValue == 6 && gs["tightOptimization"]?.boolValue == true && gs["maxIterations"]?.intValue == 50
              && gs["scfMaxIter"]?.intValue == 200 && gx == ["Int=UltraFine", "SCF=XQC"] && gs["notCarried"]?.arrayValue?.isEmpty == true, "\(gs)")
        // what has no field: other tasks stay as keywords, options and sections that would be lost are named
        let godd = "#p TDA(NStates=4,Root=2)=(Singlets) B3LYP/6-31G(d) Opt=(TS,CalcFC,NoEigenTest,ModRedundant) Polar NMR=GIAO\n\nwater\n\n0 1\n"
            + "O -1 0.0 0.0 0.117\nH 0 0.0 0.757 -0.469\nH 0 0.0 -0.757 -0.469\n\nB 1 2 F\n\n"
        let gu = (await parse(godd, "u.gjf"))["setup"] ?? .null
        let lost = gu["notCarried"]?.arrayValue?.compactMap(\.stringValue) ?? [], kept = gu["extraKeywords"]?.arrayValue?.compactMap(\.stringValue) ?? []
        check("calc.parseGeometry Gaussian: nothing lost unnoticed", gu["excitedStates"]?["roots"]?.intValue == 4 && gu["excitedStates"]?["tammDancoff"]?.boolValue == true
              && kept == ["Polar", "NMR=GIAO"] && lost.count == 1 && lost[0].contains("Root=2") && gu["frozenAtoms"] == [0] && gu["frozenCoordinates"] == [[0, 1]], "\(gu)")
        let ofull = "! UKS PBE0 D4 def2-TZVP RIJCOSX def2/J TightOpt Freq CPCM(water) TightSCF\n%pal nprocs 4 end\n%maxcore 3000\n"
            + "%tddft\n  nroots 8\n  tda false\nend\n%scf\n  MaxIter 300\n  DIISMaxEq 10\nend\n* xyz 0 1\nO 0.0 0.0 0.117\nH 0.0 0.757 -0.469\nH 0.0 -0.757 -0.469\n*\n"
        let os = (await parse(ofull, "o.inp"))["setup"] ?? .null
        let ox = os["extraKeywords"]?.arrayValue?.compactMap(\.stringValue) ?? []
        check("calc.parseGeometry ORCA setup", os["nprocs"]?.intValue == 4 && os["memoryMB"]?.intValue == 12000 && os["unrestricted"]?.boolValue == true
              && os["dispersion"]?.stringValue == "d4" && os["aux"]?.stringValue == "rijcosx" && os["solvation"]?["model"]?.stringValue == "cpcm"
              && os["excitedStates"]?["roots"]?.intValue == 8 && os["excitedStates"]?["tammDancoff"]?.boolValue == false && os["tightOptimization"]?.boolValue == true
              && os["scfMaxIter"]?.intValue == 300 && ox == ["PBE0", "def2-TZVP", "TightSCF"]
              && (os["extraInput"]?.stringValue ?? "").contains("DIISMaxEq 10"), "\(os)")
        let qfull = "$molecule\n0 1\nO 0.0 0.0 0.117\nH 0.0 0.757 -0.469\nH 0.0 -0.757 -0.469\n$end\n\n$rem\n  JOBTYPE sp\n  METHOD wb97x-d\n  BASIS def2-tzvp\n"
            + "  MEM_TOTAL 8000\n  SOLVENT_METHOD pcm\n  SCF_CONVERGENCE 8\n$end\n\n$solvent\nSolventName dmso\n$end\n"
        let qs = (await parse(qfull, "q.in"))["setup"] ?? .null
        check("calc.parseGeometry Q-Chem setup", qs["memoryMB"]?.intValue == 8000 && qs["solvation"]?["model"]?.stringValue == "pcm"
              && qs["solvation"]?["solvent"]?.stringValue == "dmso" && qs["extraKeywords"]?.arrayValue?.compactMap(\.stringValue) == ["SCF_CONVERGENCE 8"]
              && qs["notCarried"]?.arrayValue?.isEmpty == true, "\(qs)")
        let qscan = (await parse(qfull.replacingOccurrences(of: "JOBTYPE sp", with: "JOBTYPE pes_scan"), "q.in"))["setup"] ?? .null
        check("calc.parseGeometry Q-Chem: another task is named", qscan["notCarried"]?.arrayValue?.compactMap(\.stringValue) == ["JOBTYPE pes_scan"], "\(qscan)")
        // cores / memory left out: nothing written (the program's defaults)
        for (prog, banned) in [("orca", ["%pal", "%maxcore"]), ("gaussian", ["%nprocshared", "%mem"]), ("qchem", ["MEM_TOTAL"])] {
            let r = await call("calc.preview", ["geometry": ["text": .string(waterXYZ)],
                                                "spec": ["program": .string(prog), "task": "energy", "method": "B3LYP", "basis": "def2-SVP", "charge": 0, "multiplicity": 1]])
            let text = r["result"]?["input"]?.stringValue ?? ""
            check("calc.preview \(prog) without cores / memory", !text.isEmpty && !banned.contains { text.contains($0) }, String(text.prefix(200)) + err(r))
        }
        let rs = await call("calc.preview", ["geometry": ["text": .string(waterXYZ)], "spec": ["program": "orca", "task": "energy", "method": "B3LYP",
                                             "basis": "def2-SVP", "charge": 0, "multiplicity": 1, "nprocs": 4, "memoryMB": 8000]])
        let rst = rs["result"]?["input"]?.stringValue ?? ""
        check("calc.preview orca with cores / memory", rst.contains("%pal nprocs 4 end") && rst.contains("%maxcore 2000"), String(rst.prefix(200)) + err(rs))
        // .txt holding an XYZ block: the content decides
        let t = await parse(waterXYZ, "notes.txt")
        check("calc.parseGeometry .txt", t["ok"]?.boolValue == true && t["atomCount"]?.intValue == 3, summary(t))
        let empty = await parse("  \n\n")
        check("calc.parseGeometry empty", empty["ok"]?.boolValue == false && firstError(empty).1.contains("No geometry"), summary(empty))

        // calc.preview / calc.run with geometry text instead of a document
        let spec: JSON = ["program": "orca", "task": "energy", "method": "B3LYP", "basis": "def2-SVP", "charge": 0, "multiplicity": 1]
        let pv = await call("calc.preview", ["geometry": ["text": .string(zm)], "spec": spec])
        let pin = pv["result"]?["input"]?.stringValue ?? ""
        check("calc.preview from geometry text", pin.contains("* xyz 0 1") && pin.contains("B3LYP") && pin.components(separatedBy: "\n").filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("H ") }.count == 2,
              String(pin.prefix(160)) + err(pv))
        let pe = await call("calc.preview", ["geometry": ["text": "0 1\nC 0 0 0\nH 1.09 0 0\nH -0.545 0.944 0\nH -0.545 -0.944 0\n"],
                                             "spec": ["program": "orca", "task": "energy", "method": "B3LYP", "basis": "def2-SVP", "charge": 0, "multiplicity": 1]])
        let pErr = pe["result"]?["errors"]?.arrayValue?.compactMap(\.stringValue).joined() ?? ""
        check("calc.preview geometry text charge/multiplicity check", pErr.contains("inconsistent"), pErr + err(pe))
        let pb = await call("calc.preview", ["geometry": ["text": "O 0 0 0\nH 0 0.757 x\n"], "spec": spec])
        check("calc.preview bad geometry text", pb["error"]?["code"]?.stringValue == "parse_error" && (pb["error"]?["message"]?.stringValue ?? "").contains("line 2"), err(pb))

        // open the geometry as a document
        let op = await call("calc.parseGeometry", ["text": .string(zm), "open": true, "title": "typed water"])
        let oid = op["result"]?["docId"]?.stringValue ?? ""
        let om = await call("doc.molecule", ["docId": .string(oid)])
        check("calc.parseGeometry open", !oid.isEmpty && om["result"]?["atoms"]?.arrayValue?.count == 3, err(op) + err(om))
    }
}
