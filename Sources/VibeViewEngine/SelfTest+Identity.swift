import Foundation

// `--selftest` checks for InChI, CIP labels, isotopes and the inversion of centres (Methods+Identity.swift). The InChIs are
// PubChem's. Copy/paste, sessions and undo must keep an isotope.

extension SelfTest {
    static func runIdentity(call: Call, check: Report, err: (JSON) -> String) async {
        let alanine = "InChI=1S/C3H7NO2/c1-2(4)3(5)6/h2H,4H2,1H3,(H,5,6)/t2-/m0/s1"
        let flat = await call("analysis.identity", ["smiles": "C[C@@H](C(=O)O)N"])
        check("analysis.identity: L-alanine from SMILES",
              flat["result"]?["inchi"]?.stringValue == alanine && flat["result"]?["inchiKey"]?.stringValue == "QNAYBMKLOCPYGJ-REOHCLBHSA-N"
              && flat["result"]?["stereo"]?["centers"]?.arrayValue?.first?["label"]?.stringValue == "S", err(flat))

        let opened = await call("doc.new", [:])
        let id = opened["result"]?["docId"]?.stringValue ?? ""
        func identity() async -> JSON { await call("analysis.identity", ["docId": .string(id)])["result"] ?? .null }
        func edit(_ op: [String: JSON]) async -> JSON { await call("edit.apply", ["docId": .string(id), "op": .object(op)]) }
        func run(_ line: String) async -> JSON { await call("command.execute", ["docId": .string(id), "line": .string(line)]) }

        // The InChI as the input of the console's `smiles`.
        let built = await run("smiles '\(alanine)'")
        let first = await identity()
        check("an InChI builds its structure", first["inchi"]?.stringValue == alanine, err(built) + " \(first)")
        guard let centre = first["stereo"]?["centers"]?.arrayValue?.first?["atom"]?.intValue else { check("the centre of alanine is found", false, "\(first)"); return }

        let inverted = await edit(["type": "invertCenter", "atom": .number(Double(centre))])
        let mirror = await identity()
        check("invertCenter: D-alanine", mirror["inchi"]?.stringValue == alanine.replacingOccurrences(of: "/m0/", with: "/m1/")
              && mirror["stereo"]?["centers"]?.arrayValue?.first?["label"]?.stringValue == "R", err(inverted) + " \(mirror)")
        _ = await call("doc.undo", ["docId": .string(id)])
        let undone = await identity()
        check("invertCenter: undo", undone["inchi"]?.stringValue == alanine, "\(undone)")
        for (op, what) in [(["type": "invertCenter", "atom": 9999] as [String: JSON], "no such atom"), (["type": "invertCenter", "atom": -1], "negative atom"),
                           (["type": "invertCenter"], "no atom"), (["type": "setIsotope", "atoms": [0], "isotope": 900], "impossible isotope"),
                           (["type": "setIsotope", "atoms": [9999], "isotope": 13], "isotope of no atom")] {
            let r = await edit(op)
            check("identity edits: \(what) is refused", r["error"]?["message"]?.stringValue?.isEmpty == false, "\(r)")
        }

        let labelled = await edit(["type": "setIsotope", "atoms": [.number(Double(centre))], "isotope": 13])
        check("setIsotope", labelled["result"]?["molecule"]?["atoms"]?.arrayValue?[centre]["isotope"]?.intValue == 13, err(labelled))
        let iso = await identity()
        check("setIsotope: InChI and formula", iso["inchi"]?.stringValue == alanine + "/i2+1" && iso["isotopicFormula"]?.stringValue == "C2[13C]H7NO2", "\(iso)")
        let grown = await edit(["type": "cleanUp", "steps": 5])
        check("an isotope survives other edits", grown["result"]?["molecule"]?["atoms"]?.arrayValue?[centre]["isotope"]?.intValue == 13, err(grown))
        let off = await run("isotope \(centre + 1) off")
        let natural = await identity()
        check("isotope off", natural["inchi"]?.stringValue == alanine, err(off))

        for (line, part) in [("inchi", "QNAYBMKLOCPYGJ-REOHCLBHSA-N"), ("stereo", "S"), ("isotope 1 2000", "isotope"), ("stereo invert 1", "stereocentre"), ("stereo labels maybe", "labels")] {
            let r = await run(line)
            check("console: \(line)", "\(r)".contains(part), "\(r)")
        }
        let shown = await run("stereo labels on")
        check("console: stereo labels on", "\(shown)".contains("stereoLabels"), "\(shown)")
        _ = await call("doc.close", ["docId": .string(id)])
    }
}
