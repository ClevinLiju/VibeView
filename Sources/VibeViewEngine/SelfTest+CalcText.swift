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
