import Foundation
import MolCore
import MolIO
import MolCompute
import MolBuild

// Structure -> name (`lookup.identify`): local formula, mass and canonical SMILES, then PubChem's record for the
// structure (IUPAC name, common name, InChI/InChIKey, CID, CAS). Only the structure is sent to PubChem.

extension Engine {
    /// Largest structure sent to PubChem (heavy atoms). Proteins and larger systems are skipped.
    static let identifyHeavyAtomLimit = 250

    /// `lookup.identify {docId | molecule, frame?, offline?}`.
    func lookupIdentify(_ p: Params) async throws -> JSON {
        var mol: Molecule
        var isPDB = false
        var ordersFromFile = true   // false: bond orders were perceived from a geometry without hydrogens
        if p.has("docId") {
            let id = try p.docId()
            let d = try await store.get(id)
            isPDB = d.format == .pdb
            ordersFromFile = d.format.map { [.pdb, .mol, .sdf, .mol2, .cml].contains($0) } ?? true
            if let k = p.optInt("frame"), let f = d.frame(k) { mol = d.preparedFrame(f) } else { mol = d.molecule }
        } else if let j = p["molecule"] {
            mol = try JSONShapes.molecule(from: j)
        } else {
            throw RPCError.badRequest("lookup.identify needs docId or molecule")
        }
        guard !mol.atoms.isEmpty else { throw RPCError.badRequest("The structure has no atoms.") }
        let heavy = mol.atoms.filter { $0.atomicNumber > 1 }.count
        let residues = mol.atoms.filter { ($0.label ?? "").trimmingCharacters(in: .whitespaces) == "CA" && $0.atomicNumber == 6 }.count
        var local: [String: (any JSONConvertible)?] = [
            "formula": mol.formula, "formulaWithCharge": mol.formula(withCharge: true),
            "molecularWeight": mol.molecularWeight, "atomCount": mol.atoms.count, "heavyAtomCount": heavy,
            "charge": mol.charge,
        ]
        if heavy > Engine.identifyHeavyAtomLimit || (isPDB && residues >= 3) {
            local["status"] = "skipped"
            local["message"] = residues >= 3
                ? "Proteins and nucleic acids are not identified by name; use the PDB ID instead."
                : "The structure is too large to identify (\(heavy) heavy atoms; the limit is \(Engine.identifyHeavyAtomLimit))."
            return obj(local)
        }
        // No hydrogens at all (PDB ligands, heavy-atom sketches): complete the valences on a copy first, so that
        // under-valent atoms are not read as radicals or charges.
        var work = mol
        if heavy > 0, !mol.atoms.contains(where: { $0.atomicNumber == 1 }) {
            // Orders perceived without hydrogens fill every valence with multiple bonds (ethanol reads as ethynol):
            // use bond lengths instead.
            if !ordersFromFile { Engine.geometryBondOrders(&work) }
            Editing.addHydrogens(&work)
            let added = work.atoms.count - mol.atoms.count
            if added > 0 {
                local["hydrogensAdded"] = added
                local["completedFormula"] = work.formula
            }
        }
        let prepared = SMILES.identificationCopy(work)
        let fc = prepared.formalCharges()
        let smiles = SMILES.canonical(prepared, prepared: true)
        local["smiles"] = smiles
        local["fragments"] = smiles.isEmpty ? 0 : smiles.split(separator: ".").count
        if p.optBool("offline") == true {
            local["status"] = "local"
            local["message"] = "Computed locally (PubChem not queried)."
            return obj(local)
        }
        let molfile = PubChemIdentify.molfile(prepared, formalCharges: fc)
        do {
            let r = try await PubChemIdentify.identify(molfile: molfile, smiles: smiles, timeout: 20)
            try Task.checkCancellation()
            guard let r else {
                local["status"] = "notFound"
                local["message"] = "PubChem has no compound with this structure. It may be new, or the bond orders or charges may be off."
                return obj(local)
            }
            local["status"] = "found"
            local["pubchem"] = obj([
                "cid": r.cid, "title": r.title, "iupacName": r.iupacName, "formula": r.formula,
                "molecularWeight": r.molecularWeight, "smiles": r.smiles, "connectivitySMILES": r.connectivitySMILES,
                "inchi": r.inchi, "inchiKey": r.inchiKey, "casNumber": r.casNumber,
                "synonyms": Array(r.synonyms.prefix(8)), "webURL": r.webURL, "matchedBy": r.matchedBy,
            ])
            if let f = r.formula, f != work.formula {
                local["message"] = "PubChem's formula (\(f)) differs from the structure's (\(work.formula)): hydrogens may be missing or extra."
            }
            return obj(local)
        } catch let e as ComputeError {
            if e == .cancelled { throw RPCError.cancelled }
            local["status"] = e == .offline ? "offline" : e == .timeout ? "timeout" : "error"
            local["message"] = e == .offline ? "PubChem could not be reached (offline?). Showing what can be computed locally."
                : e == .timeout ? "PubChem did not answer in time. Showing what can be computed locally."
                : "PubChem could not identify the structure (\(e.errorDescription ?? "\(e)"))."
            return obj(local)
        }
    }
    /// Bond orders from bond lengths alone (structures without hydrogens): short C-C, C-N, C-O, N-N, N-O, C-S
    /// and S-O bonds become double or triple; rings of intermediate C-C / C-N bonds become aromatic.
    static func geometryBondOrders(_ m: inout Molecule) {
        // (double below, triple below, aromatic below) in Å, by sorted element pair.
        let limits: [String: (Double, Double, Double)] = [
            "6-6": (1.365, 1.26, 1.43), "6-7": (1.315, 1.20, 1.39), "6-8": (1.29, 0, 0), "7-7": (1.30, 1.15, 1.38),
            "7-8": (1.27, 0, 0), "6-16": (1.70, 0, 1.76), "8-16": (1.52, 0, 0), "8-15": (1.53, 0, 0),
        ]
        var aromaticCandidate = [Bool](repeating: false, count: m.bonds.count)
        for k in m.bonds.indices {
            let b = m.bonds[k]
            let za = m.atoms[b.a].atomicNumber, zb = m.atoms[b.b].atomicNumber
            m.bonds[k].order = .single
            guard let l = limits["\(min(za, zb))-\(max(za, zb))"] else { continue }
            let d = VecMath.distance(m.atoms[b.a].position, m.atoms[b.b].position)
            if d < l.1 { m.bonds[k].order = .triple } else if d < l.0 { m.bonds[k].order = .double } else if d < l.2 { aromaticCandidate[k] = true }
        }
        var index: [Int64: Int] = [:]
        for (k, b) in m.bonds.enumerated() { index[Int64(min(b.a, b.b)) << 32 | Int64(max(b.a, b.b))] = k }
        for ring in m.smallestSetOfSmallestRings() where (5...6).contains(ring.count) {
            let ks = ring.indices.compactMap { i -> Int? in
                let a = ring[i], b = ring[(i + 1) % ring.count]
                return index[Int64(min(a, b)) << 32 | Int64(max(a, b))]
            }
            guard ks.count == ring.count, ks.allSatisfy({ aromaticCandidate[$0] || m.bonds[$0].order == .aromatic || m.bonds[$0].order == .double }),
                  ks.contains(where: { aromaticCandidate[$0] }) else { continue }
            for k in ks { m.bonds[k].order = .aromatic }
        }
    }
}
