import Foundation
import MolCore
import MolIO

// Coordinates tab ▸ XYZ (macOS 506a568, 78d12bb, 28876fd; MolIO `XYZText`): the structure as XYZ text, checked as
// the user types (first problem as "Line N: …") and applied back as one undo step.
//
//   xyztext.get   {docId, full?}                           -> {text?, atomCount, editable, maxEditableAtoms}
//   xyztext.parse {text}                                   -> {ok, atomCount, title, error?: {line, message, text}}
//   xyztext.apply {docId?, text, newDocument?, title?}     -> {summary, molecule, mode: positions|replace|new, docId, message}
//
// `xyztext.parse` never fails on bad text: it reports the problem so the editor can show it under the text.
// Same atom count and element order → only positions change (bonds, colours, labels kept); otherwise the structure
// is rebuilt from the text (bonds from distances; title, charge, multiplicity and cell kept).

extension Engine {
    /// Above this the text is not offered for editing (macOS ZMatrixView.xyzEditableAtoms): copy / new document only.
    static let xyzEditableAtoms = 5_000

    func xyztextGet(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let m = d.molecule
        let editable = m.atoms.count <= Self.xyzEditableAtoms
        // Large structures: the text only on request (`full`), not on every structure change.
        let text: String? = editable || p.bool("full", default: false) ? XYZText.make(m) : nil
        return obj(["text": text, "atomCount": m.atoms.count, "editable": editable,
                    "maxEditableAtoms": Self.xyzEditableAtoms])
    }

    func xyztextParse(_ p: Params) async throws -> JSON {
        let text = try p.string("text")
        do {
            let m = try XYZText.parse(text)
            return obj(["ok": true, "atomCount": m.atoms.count, "title": m.title])
        } catch let e as XYZTextError {
            return obj(["ok": false, "error": obj(["line": e.line, "message": e.message, "text": e.localizedDescription])])
        }
    }

    func xyztextApply(_ p: Params) async throws -> JSON {
        let text = try p.string("text")
        let parsed: Molecule
        do { parsed = try XYZText.parse(text) } catch let e as XYZTextError { throw RPCError.parse(e.localizedDescription) }
        let docId = p.has("docId") ? try p.docId() : nil
        if docId == nil || p.bool("newDocument", default: false) {
            var m = parsed
            m.perceiveBonds()
            m.perceiveBondOrders()
            if let t = p.optString("title"), m.title.isEmpty { m.title = t }
            if m.title.isEmpty { m.title = "Coordinates" }
            let id = await store.newId()
            let d = EngineDocument(id: id, molecule: m, title: m.title)
            await store.insert(d)
            return ["summary": d.summary(), "molecule": JSONShapes.molecule(d.molecule), "mode": "new", "docId": .string(id),
                    "message": .string("Opened \(m.atoms.count) atoms as a new document")]
        }
        let id = docId!
        let snapshot = try await store.get(id)
        let (newMol, mode) = XYZText.apply(parsed, onto: snapshot.molecule)
        let d = try await store.commit(id, name: mode == .positions ? "Edit Coordinates" : "Replace from XYZ", molecule: newMol)
        let msg = mode == .positions ? "Applied: \(newMol.atoms.count) atoms moved"
                                     : "Replaced the structure: \(newMol.atoms.count) atoms from the XYZ text"
        return ["summary": d.summary(), "molecule": JSONShapes.molecule(d.molecule), "mode": .string(mode.rawValue),
                "docId": .string(id), "message": .string(msg)]
    }
}
