import Foundation
import MolCore
import MolBuild
@testable import MolCompute

// Structure -> name (Inspector ▸ Name): what is sent to PubChem, and how its answer is read. Offline.
extension Checks {
    static let computeIdentify: [Check] = [
        Check("compute.identify.canonicalSmilesIgnoresAtomOrder") {
            let m = try SMILES3D.build("CC(=O)Oc1ccccc1C(=O)O")   // aspirin
            var shuffled = Molecule()
            let order = Array(m.atoms.indices.reversed())
            var newIndex = [Int](repeating: 0, count: m.atoms.count)
            for (k, i) in order.enumerated() { shuffled.atoms.append(m.atoms[i]); newIndex[i] = k }
            shuffled.bonds = m.bonds.map { Bond(newIndex[$0.a], newIndex[$0.b], order: $0.order) }
            let a = PubChemIdentify.prepare(m), b = PubChemIdentify.prepare(shuffled)
            try expect(!a.smiles.isEmpty && a.smiles == b.smiles, "\(a.smiles) vs \(b.smiles)")
            try expect(a.hydrogensAdded == 0 && a.formula == "C9H8O4", a.formula)
        },
        Check("compute.identify.heavyAtomsOnlyGetHydrogens") {
            // A PDB-style ligand without hydrogens: bond orders come from the lengths, then valences are filled.
            var m = try SMILES3D.build("c1ccccc1O")
            m.atoms = m.atoms.filter { $0.atomicNumber > 1 }
            m.bonds = []
            let p = PubChemIdentify.prepare(m)
            try expect(p.formula == "C6H6O", "phenol formula \(p.formula)")
            try expect(p.hydrogensAdded == 6, "added \(p.hydrogensAdded)")
            try expect(p.smiles.contains("c") || p.smiles.contains("="), "aromatic ring kept: \(p.smiles)")
        },
        Check("compute.identify.molfileAndCAS") {
            let m = try SMILES3D.build("C[NH3+]")
            let p = PubChemIdentify.prepare(m)
            try expect(p.molfile.contains("V2000") && p.molfile.contains("M  CHG  1") && p.molfile.hasSuffix("M  END\n$$$$\n"), p.molfile)
            try expect(PubChemIdentify.isCAS("50-78-2") && PubChemIdentify.isCAS("7732-18-5"))
            try expect(!PubChemIdentify.isCAS("50-78-3") && !PubChemIdentify.isCAS("1-2-3") && !PubChemIdentify.isCAS("water"))
        },
        Check("compute.identify.parseAnswer") {
            let json = """
            {"PropertyTable":{"Properties":[{"CID":2244,"MolecularFormula":"C9H8O4","MolecularWeight":"180.16",
            "SMILES":"CC(=O)OC1=CC=CC=C1C(=O)O","ConnectivitySMILES":"CC(=O)OC1=CC=CC=C1C(=O)O",
            "InChIKey":"BSYNRYMUTXBXSQ-UHFFFAOYSA-N","IUPACName":"2-acetyloxybenzoic acid","Title":"Aspirin"}]}}
            """
            guard let id = PubChemIdentify.parse(Data(json.utf8), matchedBy: "sdf") else { throw CheckFailure(description: "not parsed") }
            try expect(id.cid == 2244 && id.title == "Aspirin" && id.iupacName == "2-acetyloxybenzoic acid")
            try expect(id.molecularWeight.map { abs($0 - 180.16) < 1e-6 } ?? false && id.inchiKey == "BSYNRYMUTXBXSQ-UHFFFAOYSA-N")
            let syn = PubChemIdentify.parseSynonyms(Data(#"{"InformationList":{"Information":[{"CID":2244,"Synonym":["aspirin","50-78-2","Acetylsalicylic acid"]}]}}"#.utf8))
            try expect(syn.first(where: PubChemIdentify.isCAS) == "50-78-2")
        },
    ]
}
