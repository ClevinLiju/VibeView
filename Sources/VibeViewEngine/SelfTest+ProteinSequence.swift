import Foundation

// `--selftest` checks for the sequence viewer (protein.sequence) and biological assemblies as atoms (protein.setAssembly).

extension SelfTest {
    static func runProteinSequence(call: Call, check: Report, err: (JSON) -> String, dataDirectory: String?) async {
        func body(_ s: String) -> [String] { s.split(separator: "\n").map(String.init).filter { $0.hasPrefix("ATOM") } }
        // Chain A: residues 1-12 without 5-6, residue 8 a selenomethionine; a ligand and two waters after its TER.
        var a = body(backbonePDB(residues: 12, phi: -57, psi: -47, chain: "A")).filter { l in ![5, 6].contains(Int(l.dropFirst(22).prefix(4).trimmingCharacters(in: .whitespaces)) ?? 0) }
        a = a.map { $0.dropFirst(22).hasPrefix("   8") ? "HETATM" + $0.dropFirst(6).replacingOccurrences(of: " GLY A", with: " MSE A") : $0 }
        let het = ["HETATM 9001  C1  LIG A 301      20.000   0.000   0.000  1.00  0.00           C", "HETATM 9002  O1  LIG A 301      21.400   0.000   0.000  1.00  0.00           O",
                   "HETATM 9003  O   HOH A 401      60.000  10.000   0.000  1.00  0.00           O", "HETATM 9004  O   HOH A 402      50.000   0.000   0.000  1.00  0.00           O"]
        let head = """
        HEADER    TEST                                    01-JAN-00   9TST
        COMPND    MOL_ID: 1;
        COMPND   2 MOLECULE: TEST HELIX;
        COMPND   3 CHAIN: A;
        REMARK 350 BIOMOLECULE: 1
        REMARK 350 AUTHOR DETERMINED BIOLOGICAL UNIT: DIMERIC
        REMARK 350 APPLY THE FOLLOWING TO CHAINS: A
        REMARK 350   BIOMT1   1  1.000000  0.000000  0.000000        0.00000
        REMARK 350   BIOMT2   1  0.000000  1.000000  0.000000        0.00000
        REMARK 350   BIOMT3   1  0.000000  0.000000  1.000000        0.00000
        REMARK 350   BIOMT1   2 -1.000000  0.000000  0.000000      100.00000
        REMARK 350   BIOMT2   2  0.000000 -1.000000  0.000000        0.00000
        REMARK 350   BIOMT3   2  0.000000  0.000000  1.000000        0.00000
        SEQRES   1 A   13  GLY GLY GLY GLY ALA SER GLY MSE GLY GLY GLY GLY LYS
        HETNAM     LIG TEST LIGAND
        HELIX    1   1 GLY A    1  GLY A    4  1                                   4

        """
        let text = head + (a + ["TER"] + het).joined(separator: "\n") + "\nEND\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-selftest-seq-\(ProcessInfo.processInfo.processIdentifier).pdb")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let o = await call("doc.open", ["path": .string(url.path)])
        let id = o["result"]?["docId"] ?? .null
        let r = await call("protein.sequence", ["docId": id])
        let c = r["result"]?["chains"]?.arrayValue?.first
        func ints(_ j: JSON?) -> [Int] { j?.arrayValue?.map { $0.intValue ?? -99 } ?? [] }
        check("sequence: SEQRES with the unresolved residues", c?["letters"]?.stringValue == "GGGGASGMGGGGK" && c?["full"]?.boolValue == true
              && ints(c?["seq"]) == Array(1...13) && ints(c?["group"]) == [0, 1, 2, 3, -1, -1, 4, 5, 6, 7, 8, 9, -1] && ints(c?["modified"]) == [7]
              && c?["name"]?.stringValue == "TEST HELIX" && c?["kind"]?.stringValue == "protein", c.map { $0.serialized() } ?? err(r))
        check("sequence: secondary structure along it", c?["ss"]?.stringValue?.hasPrefix("HHHH--L") == true && c?["ss"]?.stringValue?.hasSuffix("-") == true, c?["ss"]?.stringValue ?? "none")
        let lig = r["result"]?["ligands"]?.arrayValue ?? [], waters = r["result"]?["waters"]?.arrayValue ?? []
        check("sequence: ligands and waters apart", lig.count == 1 && lig[0]["name"]?.stringValue == "LIG" && lig[0]["compound"]?.stringValue == "TEST LIGAND"
              && lig[0]["atoms"]?.intValue == 2 && waters.count == 1 && waters[0]["count"]?.intValue == 2, "\(lig.count) \(waters.count)")

        let list = await call("protein.assemblies", ["docId": id])
        let choice = list["result"]?["assemblies"]?.arrayValue?.first
        let n = a.count + het.count
        check("assemblies: listed", list["result"]?["current"]?.isNull == true && choice?["details"]?.stringValue == "dimer (author)" && choice?["chains"]?.intValue == 2
              && choice?["atoms"]?.intValue == 2 * n, choice.map { $0.serialized() } ?? err(list))
        let built = await call("protein.setAssembly", ["docId": id, "id": "1"])
        let m = built["result"]?["molecule"]
        // The water at (50, 0) is on the axis: kept once.
        check("assemblies: built as atoms", m?["atoms"]?.arrayValue?.count == 2 * n - 1 && m?["assembly"]?.stringValue == "1"
              && built["result"]?["summary"]?["undoName"]?.stringValue == "Assembly 1", built["result"]?["message"]?.stringValue ?? err(built))
        let s = await call("analysis.secondaryStructure", ["docId": id])
        let names = s["result"]?["chains"]?.arrayValue?.compactMap(\.stringValue) ?? [], ss = s["result"]?["ss"]?.stringValue ?? ""
        check("assemblies: chain names and secondary structure of the copy", names == ["A", "A-2"] && ss.count == 20 && ss.prefix(10) == ss.suffix(10) && ss.hasPrefix("HHHH")
              && s["result"]?["assembly"]?.isNull == true && s["result"]?["segments"]?.arrayValue?.count == 4, "\(names) \(ss) \(err(s))")
        let q = await call("protein.sequence", ["docId": id])
        let two = q["result"]?["chains"]?.arrayValue ?? []
        check("assemblies: the copy's sequence", two.count == 2 && two[1]["id"]?.stringValue == "A-2" && two[1]["letters"]?.stringValue == "GGGGASGMGGGGK"
              && two[1]["name"]?.stringValue == "TEST HELIX", err(q))
        let undone = await call("doc.undo", ["docId": id])
        check("assemblies: undo", undone["result"]?["molecule"]?["atoms"]?.arrayValue?.count == n && undone["result"]?["molecule"]?["assembly"]?.isNull == true, err(undone))
        let redone = await call("command.execute", ["docId": id, "line": "assembly 1; assembly list; assembly asu"])
        let texts = redone["result"]?["results"]?.arrayValue?.flatMap { $0["messages"]?.arrayValue?.compactMap { $0["text"]?.stringValue } ?? [] } ?? []
        check("assemblies: console", texts.count == 4 && texts[0].contains("dimer (author)") && texts[1].hasPrefix("  asu") && texts[2].hasPrefix("* 1") && texts[3].contains("\(n) atoms")
              && redone["result"]?["view"]?["assembly"]?["id"]?.isNull == true, "\(texts) \(err(redone))")
        let bad = await call("protein.setAssembly", ["docId": id, "id": "7"])
        check("assemblies: unknown id", bad["error"]?["message"]?.stringValue?.contains("no assembly '7'") == true, err(bad))
        // The ligand is far from the chain: drawn, without contacts.
        let dia = await call("protein.ligandDiagram", ["docId": id, "name": "lig 301"])
        check("ligand diagram: drawing without contacts", dia["result"]?["status"]?.stringValue == "ok" && dia["result"]?["ligand"]?["label"]?.stringValue == "LIG 301 A"
              && dia["result"]?["drawing"]?["svg"]?.stringValue?.contains("<svg") == true && dia["result"]?["choices"]?.arrayValue?.count == 1, err(dia))
        let unknown = await call("protein.ligandDiagram", ["docId": id, "name": "XYZ"])
        check("ligand diagram: unknown name", unknown["result"]?["status"]?.stringValue == "none" && unknown["result"]?["message"]?.stringValue?.contains("LIG 301 A") == true, err(unknown))
        // Imidazole on a zinc ion, without hydrogens: drawn with its C=N and one N–H, on the nitrogen away from the metal.
        let imd = """
        HETATM    1 ZN    ZN A   1       2.150   2.020   0.000  1.00  0.00          ZN
        HETATM    2  N1  IMD A   2       0.700   0.572   0.000  1.00  0.00           N
        HETATM    3  C2  IMD A   2      -0.590   0.932   0.000  1.00  0.00           C
        HETATM    4  N3  IMD A   2      -1.340  -0.160   0.000  1.00  0.00           N
        HETATM    5  C4  IMD A   2      -0.500  -1.250   0.000  1.00  0.00           C
        HETATM    6  C5  IMD A   2       0.780  -0.790   0.000  1.00  0.00           C
        CONECT    1    2
        CONECT    2    1    3    6
        CONECT    3    2    4
        CONECT    4    3    5
        CONECT    5    4    6
        CONECT    6    5    2
        END
        """
        let azole = await call("doc.openText", ["text": .string(imd), "format": "pdb"])
        let az = await call("drawing.depict", ["docId": azole["result"]?["docId"] ?? .null, "atoms": [1, 2, 3, 4, 5]])
        check("2D drawing: imidazole on a metal", az["result"]?["smiles"]?.stringValue == "c1c[nH]cn1", az["result"]?["smiles"]?.stringValue ?? err(az))
        // Haem of 4HHB: the nitrogens on the iron are drawn without hydrogens; His 45 and Lys 61 hold the propionates.
        if let dir = dataDirectory {
            let haem = await call("doc.open", ["path": .string(dir + "/io/pdb/4hhb_haem_a_site.pdb")])
            let h = haem["result"]?["docId"]?.stringValue ?? ""
            let d = await call("protein.ligandDiagram", ["docId": .string(h), "name": "HEM"])
            let kinds = (d["result"]?["contacts"]?.arrayValue ?? []).compactMap { $0["kind"]?.stringValue }
            check("ligand diagram: haem", kinds.filter { $0 == "metal" }.count == 1 && kinds.filter { $0 == "saltBridge" }.count == 3
                  && d["result"]?["drawing"]?["svg"]?.stringValue?.contains("NH") == false, "\(kinds) " + err(d))
        }
        // Without SEQRES a dot stands for every number skipped.
        let plain = await call("doc.openText", ["text": .string((a + ["END", ""]).joined(separator: "\n")), "format": "pdb"])
        let topo = await call("protein.sequence", ["docId": plain["result"]?["docId"] ?? .null])
        check("sequence: without a file, from the bonds", topo["result"]?["chains"]?.arrayValue?.count == 2, err(topo))
        let url2 = url.deletingPathExtension().appendingPathExtension("ent")
        try? (a + ["TER", "END", ""]).joined(separator: "\n").write(to: url2, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url2) }
        let o2 = await call("doc.open", ["path": .string(url2.path)])
        let r2 = await call("protein.sequence", ["docId": o2["result"]?["docId"] ?? .null])
        let c2 = r2["result"]?["chains"]?.arrayValue?.first
        check("sequence: numbering gaps without SEQRES", c2?["letters"]?.stringValue == "GGGG··GMGGGG" && c2?["full"]?.boolValue == false, c2.map { $0.serialized() } ?? err(r2))
    }
}
