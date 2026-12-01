import Foundation

// `--selftest` checks for structure -> name (agent "naming", Methods+Naming.swift): the offline part of
// lookup.identify (formula, canonical SMILES, size limit). PubChem itself is not queried here.

extension SelfTest {
    static let namingEthanolXYZ = """
    9
    ethanol
    C    1.1879   -0.3829    0.0000
    C    0.0000    0.5526    0.0000
    O   -1.1867   -0.2472    0.0000
    H   -1.9237    0.3850    0.0000
    H    2.0985    0.2306    0.0000
    H    1.1508   -1.0236    0.8875
    H    1.1508   -1.0236   -0.8875
    H    0.0464    1.1971    0.8889
    H    0.0464    1.1971   -0.8889
    """
    /// The same ethanol with the atoms in another order (the SMILES must not change).
    static let namingEthanolShuffledXYZ = """
    9
    ethanol shuffled
    H    0.0464    1.1971   -0.8889
    O   -1.1867   -0.2472    0.0000
    H    1.1508   -1.0236    0.8875
    C    0.0000    0.5526    0.0000
    H   -1.9237    0.3850    0.0000
    H    1.1508   -1.0236   -0.8875
    C    1.1879   -0.3829    0.0000
    H    0.0464    1.1971    0.8889
    H    2.0985    0.2306    0.0000
    """
    static let namingAceticAcidXYZ = """
    8
    acetic acid
    O    2.1700   -1.1700    0.0000
    C    0.0000    0.0000    0.0000
    H    3.1200   -1.0000    0.0000
    C    1.5000    0.0000    0.0000
    O    2.1100    1.0500    0.0000
    H   -0.3800    1.0200    0.0000
    H   -0.3800   -0.5100    0.8800
    H   -0.3800   -0.5100   -0.8800
    """
    static let namingNitromethaneXYZ = """
    7
    nitromethane
    C    0.0000    0.0000    0.0000
    N    1.4900    0.0000    0.0000
    O    2.1000    1.0700    0.0000
    O    2.1000   -1.0700    0.0000
    H   -0.4000    1.0000    0.0000
    H   -0.4000   -0.5000    0.9000
    H   -0.4000   -0.5000   -0.9000
    """

    static func runNaming(call: Call, check: Report, err: (JSON) -> String) async {
        func identify(_ xyz: String, _ name: String) async -> (JSON, String) {
            let o = await call("doc.openText", ["text": .string(xyz), "fileName": .string(name + ".xyz")])
            let id = o["result"]?["docId"]?.stringValue ?? ""
            return (await call("lookup.identify", ["docId": .string(id), "offline": true]), id)
        }
        let cases: [(String, String, String, String)] = [
            (benzeneTrajectoryXYZ(frames: 1), "benzene", "c1ccccc1", "C6H6"),
            (namingEthanolXYZ, "ethanol", "CCO", "C2H6O"),
            (namingEthanolShuffledXYZ, "ethanol-shuffled", "CCO", "C2H6O"),
            (namingAceticAcidXYZ, "acetic-acid", "CC(=O)O", "C2H4O2"),
            (namingNitromethaneXYZ, "nitromethane", "C[N+](=O)[O-]", "CH3NO2"),
        ]
        var ethanolDoc = ""
        for (xyz, name, smiles, formula) in cases {
            let (r, id) = await identify(xyz, name)
            if name == "ethanol" { ethanolDoc = id }
            let res = r["result"]
            check("naming: \(name) SMILES \(smiles)", res?["smiles"]?.stringValue == smiles
                  && res?["formula"]?.stringValue == formula && res?["status"]?.stringValue == "local",
                  "got \(res?["smiles"]?.stringValue ?? "-") \(res?["formula"]?.stringValue ?? "-"); \(err(r))")
        }

        // Heavy atoms only (as in PDB ligands): hydrogens are completed on a copy before the SMILES is written.
        let (hv, _) = await identify("3\nethanol heavy atoms\nC 1.1879 -0.3829 0.0\nC 0.0 0.5526 0.0\nO -1.1867 -0.2472 0.0\n", "ethanol-heavy")
        check("naming: heavy-atom-only ethanol", hv["result"]?["smiles"]?.stringValue == "CCO" && hv["result"]?["hydrogensAdded"]?.intValue == 6
              && hv["result"]?["formula"]?.stringValue == "C2O", err(hv))

        // The molecule can be passed directly (no document).
        let m = await call("doc.molecule", ["docId": .string(ethanolDoc)])
        let direct = await call("lookup.identify", ["molecule": m["result"] ?? .null, "offline": true])
        check("naming: identify a molecule object", direct["result"]?["smiles"]?.stringValue == "CCO", err(direct))

        // Large systems are skipped with a message (no request to PubChem).
        var big = "300\nchain\n"
        for i in 0..<300 { big += String(format: "C %.4f 0.0 0.0\n", Double(i) * 1.54) }
        let (b, _) = await identify(big, "big-chain")
        check("naming: large systems skipped", b["result"]?["status"]?.stringValue == "skipped"
              && b["result"]?["formula"]?.stringValue == "C300" && b["result"]?["smiles"] == nil, err(b))

        let none = await call("lookup.identify", [:])
        check("naming: needs docId or molecule", none["error"]?["code"]?.stringValue == "bad_request", err(none))
    }
}
