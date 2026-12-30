import Foundation
import MolSIMD
import MolCore
import MolIO
import MolBuild
import MolCompute
import MolCommand

// What a structure is: InChI and InChIKey (MolCore InChI.swift), CIP labels (CIP.swift), and the edits that change it without
// touching its bonds: isotopes and the inversion of a stereocentre.

extension Engine {
    /// `analysis.identity {docId | molecule | smiles, frame?}` → `{inchi, inchiKey, inchiNote, inchiError, hydrogensAdded,
    /// isotopicFormula, stereo: {centers: [{atom, label}], doubleBonds: [{a, b, label}]}}`. Nothing goes online.
    func analysisIdentity(_ p: Params) async throws -> JSON {
        var mol: Molecule, spec: StereoSpec?, ordersFromFile = true
        if let s = p.optString("smiles") {
            let r = try SMILES.parse(s)
            (mol, spec) = (r.molecule, r.stereo)
        } else if p.has("docId") {
            let d = try await store.get(try p.docId())
            ordersFromFile = Engine.ordersComeFromFile(d.format)
            if let k = p.optInt("frame"), let f = d.frame(k) { mol = d.preparedFrame(f) } else { mol = d.molecule }
        } else if let j = p["molecule"] { mol = try JSONShapes.molecule(from: j) } else {
            throw RPCError.badRequest("analysis.identity needs docId, molecule or smiles")
        }
        return try await Offload.run(AsyncCapture((mol, spec, ordersFromFile))) { input, _ -> JSON? in
            let (mol, spec, ordersFromFile) = input.value
            // (a SMILES says which hydrogens there are)
            let (work, added) = spec == nil ? Engine.withHydrogens(mol, ordersFromFile: ordersFromFile) : (mol, 0)
            var o: [String: (any JSONConvertible)?] = ["hydrogensAdded": added, "isotopicFormula": mol.hasIsotopes ? work.isotopicFormula : nil]
            do {
                let r = try InChI.make(work, spec: spec)
                o["inchi"] = r.inchi; o["inchiKey"] = r.key; o["inchiNote"] = r.note
            } catch { o["inchiError"] = "\(error)" }
            o["stereo"] = Engine.stereoJSON(Engine.stereoLabels(work, spec: spec, atoms: mol.atoms.count))
            return obj(o)
        }
    }

    static func stereoJSON(_ s: CIP.Labels) -> JSON {
        obj(["centers": JSON.array(s.centers.map { obj(["atom": $0.atom, "label": $0.label?.rawValue]) }),
             "doubleBonds": JSON.array(s.doubleBonds.map { obj(["a": $0.a, "b": $0.b, "label": $0.label?.rawValue]) })])
    }

    /// CIP labels of a structure with hydrogens. `atoms`: how many of them the document has (the rest were added here).
    static func stereoLabels(_ m: Molecule, spec: StereoSpec? = nil, atoms: Int) -> CIP.Labels {
        guard m.atoms.count <= 5000 else { return CIP.Labels() }   // (as SMILES: no stereo in larger structures)
        var s = CIP.labels(SMILES.identificationCopy(m), spec: spec)
        s.centers.removeAll { $0.atom >= atoms }
        s.doubleBonds.removeAll { $0.a >= atoms || $0.b >= atoms }
        return s
    }

    static func ordersComeFromFile(_ format: MoleculeFileFormat?) -> Bool {
        format.map { [.pdb, .mol, .sdf, .mol2, .cml].contains($0) } ?? true
    }

    /// The structure with its valences filled when it has no hydrogens at all (PDB ligands, heavy-atom sketches), and how many
    /// were added, so that under-valent atoms are not read as radicals or charges.
    static func withHydrogens(_ mol: Molecule, ordersFromFile: Bool) -> (molecule: Molecule, added: Int) {
        guard mol.atoms.contains(where: { $0.atomicNumber > 1 }), !mol.atoms.contains(where: { $0.atomicNumber == 1 }) else { return (mol, 0) }
        // Nothing is missing in a salt of single ions, nor in CO, NO and O₂.
        if mol.bonds.isEmpty, mol.atoms.contains(where: \.element.isMetal), mol.atoms.allSatisfy({ $0.element.isMetal || [9, 17, 35, 53].contains($0.atomicNumber) }) { return (mol, 0) }
        if mol.atoms.count == 2, mol.atoms.contains(where: { $0.atomicNumber == 8 }), mol.atoms.allSatisfy({ (6...8).contains($0.atomicNumber) }),
           simd_distance(mol.atoms[0].position, mol.atoms[1].position) < (mol.atoms.allSatisfy { $0.atomicNumber == 8 } ? 1.3 : 1.18) {
            var m = mol
            if !m.bonds.isEmpty, m.atoms.contains(where: { $0.atomicNumber == 6 }) { m.bonds[0].order = .triple }
            return (m, 0)
        }
        var work = mol
        // Orders perceived without hydrogens fill every valence with multiple bonds (ethanol reads as ethynol):
        // use bond lengths instead.
        if !ordersFromFile { geometryBondOrders(&work) }
        Editing.addHydrogens(&work)
        return (work, work.atoms.count - mol.atoms.count)
    }
}

extension EditOps {
    /// `setIsotope {atoms, isotope: int|null}` and `invertCenter {atom}`. Nil for other op types.
    static func applyIdentityOp(_ type: String, _ op: Params, to m0: Molecule) throws -> (String, Molecule)? {
        var m = m0
        switch type {
        case "setIsotope":
            guard let atoms = try op.optInts("atoms") else { throw RPCError.badRequest("setIsotope needs 'atoms'") }
            try checkAtoms(atoms, in: m)
            let mass = op["isotope"].flatMap { $0.isNull ? nil : $0 }
            if let mass, mass.intValue == nil { throw RPCError.badRequest("'isotope' must be a mass number or null") }
            do { try m.setIsotope(mass?.intValue, atoms: atoms) } catch let e as IsotopeError { throw RPCError.badRequest(e.description) }
            return (mass == nil ? "Natural Isotopes" : "Set Isotope", m)
        case "invertCenter":
            guard let c = op.optInt("atom") else { throw RPCError.badRequest("invertCenter needs 'atom'") }
            do { return ("Invert Centre", try InvertCenter.invert(m, center: c).molecule) } catch let e as InvertCenter.Refusal { throw RPCError.badRequest(e.description) }
        default: return nil
        }
    }
}

extension EngineCommandContext: IdentityCommandHost {
    func inchi() throws -> InChI.Result {
        try InChI.make(Engine.withHydrogens(molecule, ordersFromFile: Engine.ordersComeFromFile(doc.format)).molecule)
    }

    func stereoLabels() -> CIP.Labels {
        Engine.stereoLabels(Engine.withHydrogens(molecule, ordersFromFile: Engine.ordersComeFromFile(doc.format)).molecule, atoms: molecule.atoms.count)
    }

    func showStereoLabels(_ on: Bool) { stereoLabelsShown = on }

    func invertCenter(_ atom: Int) throws -> String? {
        let r = try InvertCenter.invert(molecule, center: atom)
        setMolecule(r.molecule, actionName: "Invert Centre")
        return r.relaxed ? "The groups that moved were relaxed (UFF)" : nil
    }
}
