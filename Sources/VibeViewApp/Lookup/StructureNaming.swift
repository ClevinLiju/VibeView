import Foundation
import AppKit
import SwiftUI
import MolCore
import MolCompute

/// Result of identifying a structure: always the local formula and SMILES, plus PubChem's record when found.
struct StructureIdentity: Equatable {
    enum Status: Equatable { case found, notFound, skipped, offline, timeout, error }
    var status: Status
    var formula: String
    var smiles: String?
    var pubchem: PubChemIdentity?
    var hydrogensAdded = 0
    var message: String?
    var name: String? { pubchem.map { $0.title ?? $0.iupacName ?? "CID \($0.cid)" } }
}

/// Structure → name on PubChem (PUG REST). Only the structure itself is sent (a MOL block, else a SMILES).
enum StructureNaming {
    /// Largest structure sent to PubChem (heavy atoms). Proteins and larger systems are skipped.
    static let heavyAtomLimit = 250

    /// Signature of the structure: an identification stays valid while it doesn't change.
    static func key(_ m: Molecule) -> String {
        var s = "\(m.charge)|\(m.atoms.count)|"
        for a in m.atoms { s += "\(a.atomicNumber)," }
        for b in m.bonds { s += "\(b.a)-\(b.b)-\(b.order.rawValue);" }
        return s
    }

    /// What is sent to PubChem (MolCompute `PubChemIdentify.prepare`); a skipped identity when too large or a protein.
    static func prepare(_ mol: Molecule, isProtein: Bool) -> (identity: StructureIdentity, molfile: String?, smiles: String?) {
        let heavy = mol.atoms.filter { $0.atomicNumber > 1 }.count
        var r = StructureIdentity(status: .notFound, formula: mol.formula)
        if heavy > heavyAtomLimit || isProtein {
            r.status = .skipped
            r.message = isProtein ? "Proteins and nucleic acids aren't identified by name; use the PDB ID instead."
                                  : "The structure is too large to identify (\(heavy) heavy atoms; the limit is \(heavyAtomLimit))."
            return (r, nil, nil)
        }
        let q = PubChemIdentify.prepare(mol)
        r.smiles = q.smiles.isEmpty ? nil : q.smiles
        r.formula = q.formula
        r.hydrogensAdded = q.hydrogensAdded
        return (r, q.molfile, q.smiles)
    }

    static func identify(_ mol: Molecule, isProtein: Bool) async -> StructureIdentity {
        var (r, molfile, smiles) = prepare(mol, isProtein: isProtein)
        guard let smiles, r.status != .skipped else { return r }
        do {
            guard let p = try await PubChemIdentify.identify(molfile: molfile, smiles: smiles, timeout: 20) else {
                r.status = .notFound
                r.message = "PubChem has no compound with this structure. It may be new, or the bond orders or charges may be off."
                return r
            }
            r.status = .found
            r.pubchem = p
            if let f = p.formula, f != r.formula {
                r.message = "PubChem's formula (\(f)) differs from the structure's (\(r.formula)): hydrogens may be missing or extra."
            }
        } catch let e as ComputeError {
            r.status = e == .offline ? .offline : e == .timeout ? .timeout : .error
            r.message = e == .offline ? "PubChem couldn't be reached (offline?)."
                : e == .onlineAccessOff ? e.localizedDescription
                : e == .timeout ? "PubChem didn't answer in time."
                : "PubChem couldn't identify the structure (\(e.localizedDescription))."
        } catch {
            r.status = .error
            r.message = "PubChem couldn't identify the structure (\(error.localizedDescription))."
        }
        return r
    }
}

extension EditorModel {
    /// The current identification, if it still belongs to the structure on show.
    var currentIdentity: StructureIdentity? {
        identityKey == StructureNaming.key(molecule) ? identity : nil
    }

    /// Identifies the structure on PubChem (cached while the structure doesn't change).
    func identifyStructure(force: Bool = false) {
        guard !molecule.atoms.isEmpty else { statusMessage = "Nothing to identify: the structure is empty."; return }
        let key = StructureNaming.key(molecule)
        if !force, key == identityKey, identity != nil { return }
        let mol = molecule
        let isProtein = viewport.renderer.residueTag(of: 0) != nil
            && mol.atoms.filter({ $0.atomicNumber == 6 && ($0.label ?? "").trimmingCharacters(in: .whitespaces) == "CA" }).count >= 3
        identifying = true
        statusMessage = "Asking PubChem what this structure is…"
        Task {
            let r = await StructureNaming.identify(mol, isProtein: isProtein)
            self.identifying = false
            self.identity = r
            self.identityKey = key
            self.statusMessage = r.name.map { "PubChem: \($0)" } ?? (r.message ?? "Not identified")
        }
    }
}

/// Inspector ▸ Name: the structure's name, IUPAC name, CAS, InChIKey and SMILES from PubChem.
struct NamingSection: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        let id = editor.currentIdentity
        HStack {
            Text("Name").font(.headline)
            Spacer()
            if editor.identifying { ProgressView().controlSize(.mini) }
            Button(id == nil ? "Identify" : "Again") { editor.identifyStructure(force: true) }
                .controlSize(.small).disabled(editor.identifying)
                .help("Look the structure up on PubChem (only the structure is sent)")
        }
        if let id {
            if let p = id.pubchem {
                if let t = p.title { Text(t).font(.callout.weight(.semibold)).textSelection(.enabled) }
                row("IUPAC", p.iupacName)
                row("CAS", p.casNumber)
                row("Formula", p.formula)
                row("InChIKey", p.inchiKey)
                row("SMILES", p.smiles ?? id.smiles)
                HStack {
                    Link("PubChem CID \(p.cid)", destination: URL(string: p.webURL)!).font(.caption)
                    Spacer()
                    Button("Copy") { copy(p) }.controlSize(.small).buttonStyle(.borderless).font(.caption)
                        .help("Copy the name and identifiers")
                }
                if p.matchedBy == "smiles" {
                    Text("Matched by connectivity only: stereochemistry wasn't checked.").font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                row("Formula", id.formula)
                row("SMILES", id.smiles)
            }
            if id.hydrogensAdded > 0 {
                Text("\(id.hydrogensAdded) hydrogens were added for the lookup.").font(.caption2).foregroundStyle(.secondary)
            }
            if let msg = id.message { Text(msg).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        } else {
            Text("Find out what this structure is called.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func row(_ k: String, _ v: String?) -> some View {
        if let v, !v.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                Text(k).font(.caption2).foregroundStyle(.secondary)
                Text(v).font(.caption).textSelection(.enabled).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func copy(_ p: PubChemIdentity) {
        var lines: [String] = []
        if let t = p.title { lines.append(t) }
        if let v = p.iupacName { lines.append("IUPAC: \(v)") }
        if let v = p.casNumber { lines.append("CAS: \(v)") }
        if let v = p.formula { lines.append("Formula: \(v)") }
        if let v = p.inchiKey { lines.append("InChIKey: \(v)") }
        if let v = p.smiles { lines.append("SMILES: \(v)") }
        lines.append("PubChem CID: \(p.cid)")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}
