import Foundation
import MolCore
import MolIO
import MolBuild
import MolSIMD

// Copy / paste of fragments (MolBuild/ClipboardFragment.swift; Windows only).
//
// edit.copyFragment {docId, atoms, frame?} → {fragment, atoms, text, xyz, smiles, formula, attachments}
//   Pure (the document is not changed). `fragment` is the internal clipboard JSON
//   {format: "vibeview.fragment", version: 1, molecule, attachments: [{atom, direction, element, order}], smiles, formula};
//   `text` is an MDL molfile of the fragment with its cut bonds capped by hydrogens (SMILES in the comment line),
//   for pasting into other programs.
// edit.parseFragment {text} → {fragment, source, formula, smiles}: a fragment from clipboard text: our JSON, a SMILES
//   string (built in 3D offline, SMILES3D), or any structure text the file readers know (XYZ, MOL/SDF, PDB, …).
// edit.pasteFragment {docId, fragment | text, replaceAtom?, attachHydrogen?, direction?, relax?, capHydrogens?}
//   → {summary, molecule, newAtoms, message}: one undo step. Without replaceAtom the fragment is added beside the
//   structure (`direction`: unit vector, e.g. the screen's right); with it, terminal atom `replaceAtom` is replaced.

extension Engine {
    func editCopyFragment(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        var m = d.molecule
        if let k = p.optInt("frame"), !d.frames.isEmpty, let f = d.frame(k) { m = f }
        let atoms = try p.ints("atoms")
        try checkAtoms(atoms, in: m)
        let frag = try ClipboardEdit.extract(m, atoms: atoms)
        return ClipboardJSON.copyReply(frag, copied: ClipboardEdit.copiedAtoms(m, selection: atoms))
    }

    func editParseFragment(_ p: Params) async throws -> JSON {
        let (frag, source) = try ClipboardJSON.fragment(fromText: try p.string("text"))
        return obj(["fragment": ClipboardJSON.json(frag), "source": source, "formula": frag.molecule.formula,
                    "smiles": SMILES.write(ClipboardEdit.capped(frag)), "atomCount": frag.molecule.atoms.count])
    }

    func editPasteFragment(_ p: Params) async throws -> JSON {
        let id = try p.docId()
        let frag: ClipboardFragment
        var source = "fragment"
        if let fj = p["fragment"], !fj.isNull { frag = try ClipboardJSON.fragment(from: fj) }
        else { (frag, source) = try ClipboardJSON.fragment(fromText: try p.string("text")) }
        let snapshot = try await store.get(id)
        let m = snapshot.molecule
        let replace = p.optInt("replaceAtom")
        let result: (molecule: Molecule, newAtoms: Range<Int>)
        let name: String
        var message: String
        do {
            if let r = replace {
                try checkAtoms([r], in: m, name: "replaceAtom")
                let label = "\(Elements.symbol(m.atoms[r].atomicNumber))\(r + 1)"
                result = try ClipboardEdit.replace(atom: r, in: m, with: frag, attachHydrogen: p.optInt("attachHydrogen"),
                                                   relax: p.bool("relax", default: false))
                name = "Replace Atom with Fragment"
                message = "Replaced \(label) with \(frag.molecule.formula)"
                if frag.attachments.isEmpty { message += " (attached in place of one of its hydrogens)" }
            } else {
                result = try ClipboardEdit.pasteSeparate(frag, into: m, direction: try p.optVec3("direction"),
                                                         capHydrogens: p.bool("capHydrogens", default: true))
                name = "Paste"
                message = "Pasted \(result.newAtoms.count) atom\(result.newAtoms.count == 1 ? "" : "s")"
            }
        } catch let e as ClipboardError {
            throw RPCError.badRequest(e.errorDescription ?? "\(e)")
        }
        try Task.checkCancellation()
        let d = try await store.commit(id, name: name, molecule: result.molecule)
        return obj(["summary": d.summary(), "molecule": JSONShapes.molecule(d.molecule), "newAtoms": Array(result.newAtoms),
                    "message": message, "source": source])
    }
}

/// The clipboard JSON shapes and text detection.
enum ClipboardJSON {
    static func json(_ f: ClipboardFragment) -> JSON {
        let capped = ClipboardEdit.capped(f)
        return obj([
            "format": "vibeview.fragment", "version": 1,
            "molecule": JSONShapes.molecule(f.molecule),
            "attachments": JSON.array(f.attachments.map { a in
                obj(["atom": a.atom, "direction": JSONShapes.vec3(a.direction), "element": a.neighborElement, "order": a.order.rawValue])
            }),
            "smiles": SMILES.write(capped), "formula": capped.formula,
        ])
    }

    static func fragment(from j: JSON) throws -> ClipboardFragment {
        guard j.objectValue != nil, let mj = j["molecule"] else { throw RPCError.badRequest("'fragment' must be {molecule, attachments}") }
        let m = try JSONShapes.molecule(from: mj)
        var att = [FragmentAttachment]()
        for (k, aj) in (j["attachments"]?.arrayValue ?? []).enumerated() {
            guard let a = aj["atom"]?.intValue, m.atoms.indices.contains(a), let dj = aj["direction"] else {
                throw RPCError.badRequest("attachment \(k) has no valid 'atom' / 'direction'")
            }
            let dir = try JSONShapes.vec3(dj, name: "attachments[\(k)].direction")
            guard simd_length(dir) > 1e-9 else { throw RPCError.badRequest("attachment \(k) direction is zero") }
            att.append(FragmentAttachment(atom: a, direction: simd_normalize(dir), neighborElement: aj["element"]?.intValue ?? 6,
                                          order: try JSONShapes.bondOrder(aj["order"])))
        }
        guard !m.atoms.isEmpty else { throw RPCError.badRequest(ClipboardError.emptyFragment.errorDescription!) }
        return ClipboardFragment(molecule: m, attachments: att)
    }

    static func copyReply(_ f: ClipboardFragment, copied: [Int]) -> JSON {
        let capped = ClipboardEdit.capped(f)
        let smiles = SMILES.write(capped)
        var mol = capped
        mol.title = capped.formula
        var text = (try? MolecularFileLoader.write(mol, format: .mol)) ?? ""
        // Comment line (line 3) of the molfile: the SMILES.
        var lines = text.components(separatedBy: "\n")
        if lines.count > 3 { lines[2] = "SMILES: \(smiles)"; text = lines.joined(separator: "\n") }
        let xyz = (try? MolecularFileLoader.write(mol, format: .xyz)) ?? ""
        return obj(["fragment": json(f), "atoms": copied, "text": text, "xyz": xyz, "smiles": smiles,
                    "formula": capped.formula, "attachments": f.attachments.count, "atomCount": f.molecule.atoms.count])
    }

    /// A one-line string that looks like SMILES (optionally followed by a name).
    static func smilesCandidate(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains("\n") else { return nil }
        let tok = String(t.split(whereSeparator: { $0 == " " || $0 == "\t" }).first ?? "")
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789@+-[]()=#$:/\\%.*")
        guard !tok.isEmpty, tok.unicodeScalars.allSatisfy({ allowed.contains($0) }), tok.contains(where: { $0.isLetter }) else { return nil }
        return tok
    }

    /// Fragment from clipboard text; `source` names what it was read as.
    static func fragment(fromText text: String) throws -> (ClipboardFragment, String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw RPCError.badRequest("The clipboard is empty.") }
        if t.hasPrefix("{") {
            let j = try JSON.parse(t)
            if j["format"]?.stringValue == "vibeview.fragment" || j["molecule"] != nil { return (try fragment(from: j), "fragment") }
        }
        // macOS 412ed36 ClipboardStructure: bare "symbol x y z" lines (no count line; Gaussian/ORCA blocks), one-line
        // SMILES (rejects plain words and "C 0 0 0"), or whole file texts (Gaussian/ORCA outputs, CIF, POSCAR …).
        switch ClipboardStructure.classify(t) {
        case .coordinates(let m)?:
            return (ClipboardFragment(molecule: Preparation.prepared(m)), "coordinates")
        case .smiles(let s)?:
            do {
                let m = try SMILES3D.build(s)
                if !m.atoms.isEmpty { return (ClipboardFragment(molecule: m), "smiles") }
            } catch {}
        case .file(let f)?:
            if let m0 = f.molecules.last(where: { !$0.atoms.isEmpty }) {
                return (ClipboardFragment(molecule: Preparation.prepared(m0)), f.format.rawValue)
            }
        case nil: break
        }
        if let smi = smilesCandidate(t) {
            do {
                let m = try SMILES3D.build(smi)
                guard !m.atoms.isEmpty else { throw RPCError.parse("empty SMILES") }
                return (ClipboardFragment(molecule: m), "smiles")
            } catch let e as SMILESError {
                throw RPCError.parse("Not a structure the app can read (as SMILES: \(e.description)).")
            }
        }
        let file: LoadedMolecularFile
        do { file = try MolecularFileLoader.load(text: t + "\n") } catch {
            throw RPCError.parse("The clipboard text is not a structure (XYZ, MOL/SDF, PDB, SMILES …): \(error)")
        }
        guard let m0 = file.molecules.last, !m0.atoms.isEmpty else { throw RPCError.parse("The clipboard text has no atoms.") }
        return (ClipboardFragment(molecule: Preparation.prepared(m0)), file.format.rawValue)
    }
}
