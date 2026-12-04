import AppKit
import MolCore
import MolIO
import MolBuild
import MolRender

/// Edit ▸ Copy / Paste on the 3D view: structures go on the clipboard as XYZ text (plus a molfile for chemistry
/// apps), and pasted coordinates, file text or SMILES become atoms.
extension EditorModel {
    static let molfilePasteboardType = NSPasteboard.PasteboardType("chemical/x-mdl-molfile")

    /// The selected atoms, or the whole structure when nothing is selected.
    private var copySource: Molecule {
        let m = displayedMolecule
        guard !selection.isEmpty, selection.count < m.atoms.count else { return m }
        return m.subMolecule(selection.sorted())
    }

    /// Copy the selection (or the structure) as XYZ text and a molfile.
    @discardableResult
    func copyStructure() -> Bool {
        let m = copySource
        guard !m.atoms.isEmpty else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(XYZFormat.write(m), forType: .string)
        if let mol = try? MolecularFileLoader.write(m, format: .mol) { pb.setString(mol, forType: Self.molfilePasteboardType) }
        statusMessage = "Copied \(m.atoms.count) atom\(m.atoms.count == 1 ? "" : "s") as XYZ"
        return true
    }

    func copySMILES() {
        let m = copySource
        guard !m.atoms.isEmpty else { return }
        let s = SMILES.write(m)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        statusMessage = "Copied SMILES \(s)"
    }

    static var clipboardHasText: Bool {
        NSPasteboard.general.availableType(from: [.string, molfilePasteboardType]) != nil
    }

    /// Paste coordinates, structure-file text or a SMILES. An empty window takes the structure; otherwise the
    /// pasted atoms are added beside the current structure and selected, ready to move with Shift.
    @discardableResult
    func pasteStructure() -> Bool {
        let pb = NSPasteboard.general
        guard let text = pb.string(forType: Self.molfilePasteboardType) ?? pb.string(forType: .string) else { return false }
        return pasteStructureText(text, source: "clipboard")
    }

    /// Add the structure in `text` (coordinates, file text or SMILES); `source` names it in messages.
    @discardableResult
    func pasteStructureText(_ text: String, source: String) -> Bool {
        guard let content = ClipboardStructure.classify(text) else {
            statusMessage = "The \(source) doesn't hold coordinates, a structure file or a SMILES"
            return false
        }
        var m: Molecule
        var what: String
        switch content {
        case .coordinates(let c): m = IOBridge.prepared(c); what = "coordinates"
        case .file(let f): m = IOBridge.prepared(f.molecule); what = f.format.displayName
        case .smiles(let s):
            do { m = try SMILES3D.build(s) } catch { statusMessage = "Couldn't build 3D from the SMILES: \(error)"; return false }
            what = "SMILES"
        }
        guard !m.atoms.isEmpty else { return false }
        frameIndex = nil
        if molecule.atoms.isEmpty {
            replaceMolecule(m, actionName: source == "drop" ? "Drop" : "Paste")
            fitView()
        } else {
            // Place the pasted atoms clear of the current structure along +x.
            let maxX = molecule.atoms.map(\.position.x).max() ?? 0
            let minX = m.atoms.map(\.position.x).min() ?? 0
            let shift = Vec3(maxX - minX + 3, 0, 0) + Vec3(0, centreY(molecule) - centreY(m), 0)
            for i in m.atoms.indices { m.atoms[i].position += shift }
            var range = 0..<0
            apply(source == "drop" ? "Drop" : "Paste") { range = $0.merge(m) }
            selection = Set(range)
        }
        statusMessage = "\(source == "drop" ? "Dropped" : "Pasted") \(m.atoms.count) atoms from \(what)"
        return true
    }

    private func centreY(_ m: Molecule) -> Double {
        m.atoms.isEmpty ? 0 : m.atoms.reduce(0) { $0 + $1.position.y } / Double(m.atoms.count)
    }

    /// Wire Copy/Paste on the 3D view (called once from ViewportSync).
    func installClipboardHandlers(on view: MoleculeSCNView) {
        view.onCopy = { [weak self] in self?.copyStructure() ?? false }
        view.onPaste = { [weak self] in self?.pasteStructure() ?? false }
        view.canPaste = { EditorModel.clipboardHasText }
    }
}
