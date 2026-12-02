// State of the 2D panel: the SMILES text, what it draws, the 2D editor's sketch and the tilt view.
// Linux port of DrawingPanelModel in VibeViewApp/Drawing/DrawingPanel.swift (@Published → onChange callbacks).
import Foundation
import MolCore
import MolBuild
import MolRender

@MainActor
final class DrawingPanelModel {
    enum Mode: String, CaseIterable { case flat, edit, tilt
        var title: String { switch self { case .flat: "Flat"; case .edit: "Edit"; case .tilt: "Tilt 3D" } }
    }
    enum Change { case text, status, drawing, mode, sketch, tilt }

    /// The 2D editor's sketch (Edit mode).
    var sketch = Sketch2D() { didSet { emit(.sketch) } }
    private(set) var text = ""
    private(set) var status = "" { didSet { if status != oldValue { emit(.status) } } }
    private(set) var error: String? { didSet { if error != oldValue { emit(.status) } } }
    private(set) var depiction: Depiction?
    var mode: Mode = .flat { didSet { if mode != oldValue { emit(.mode) } } }
    var atomNumbers = false { didSet { if atomNumbers != oldValue { rebuildDrawing() } } }
    var showHydrogens = false { didSet { if showHydrogens != oldValue { redepict() } } }
    var colorByElement = true { didSet { if colorByElement != oldValue { emit(.drawing) } } }
    private(set) var drawing: StructureDrawing?
    /// True while the text is a SMILES typed by the user (not the structure's own).
    private(set) var isTyped = false
    private var structureSMILES = ""
    private var source: Molecule?
    private var sourceCharges: [Int]?
    private var lastPreviewed = ""
    private var observers: [(Change) -> Void] = []

    static let maxHeavyAtoms = 300

    func observe(_ f: @escaping (Change) -> Void) { observers.append(f) }
    private func emit(_ c: Change) { for o in observers { o(c) } }

    var emptyMessage: String {
        source == nil && !isTyped ? "Sketch or open a structure, or type a SMILES above." : (status.isEmpty ? "Nothing to draw" : status)
    }

    /// The editor's structure changed: draw it unless the user is previewing their own SMILES.
    func follow(_ m: Molecule) {
        let heavy = m.atoms.filter { $0.atomicNumber != 1 }.count
        if m.atoms.isEmpty {
            structureSMILES = ""
            if !isTyped { source = nil; setText(""); depiction = nil; status = ""; rebuildDrawing() }
            return
        }
        guard heavy <= Self.maxHeavyAtoms else {
            if !isTyped {
                source = nil; setText(""); depiction = nil
                status = "Too large to draw in 2D (\(heavy) heavy atoms; the limit is \(Self.maxHeavyAtoms))."
                rebuildDrawing()
            }
            return
        }
        structureSMILES = SMILES.write(m)
        guard !isTyped else { return }
        source = m; sourceCharges = nil
        setText(structureSMILES)
        status = "SMILES of the structure (\(m.formula))"
        error = nil
        redepict()
    }

    /// The user edited the SMILES field.
    func textEdited(_ t: String) {
        guard t != text else { return }
        text = t
        if text == structureSMILES && !isTyped { return }
        if text == lastPreviewed { return }
        isTyped = true
        status = "Press Enter to draw this SMILES"
        error = nil
    }

    /// Set the field (as if typed) and draw it.
    func setTyped(_ t: String) {
        textEdited(t)
        emit(.text)
        preview()
    }

    /// Draw the typed SMILES.
    func preview() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { isTyped = false; return }
        lastPreviewed = text
        do {
            let r = try SMILES.parse(t, addHydrogens: true)
            source = r.molecule; sourceCharges = r.formalCharges
            isTyped = t != structureSMILES
            error = nil
            status = "\(r.molecule.formula) · \(r.molecule.atoms.count) atoms" + (isTyped ? " · Build 3D to use it" : "")
            redepict()
        } catch {
            self.error = "\(error)"
            status = "Not a valid SMILES: \(error)"
        }
    }

    /// After building, the structure follows the editor again.
    func adoptTyped() { isTyped = false }

    func buildFailed(_ e: Error) { error = "\(e)"; status = "Can't build: \(e)" }

    private func setText(_ s: String) {
        guard s != text else { return }
        text = s
        emit(.text)
    }

    private func redepict() {
        guard let m = source else { depiction = nil; rebuildDrawing(); return }
        depiction = Depictor.depict(m, formalCharges: sourceCharges, keepHydrogens: showHydrogens)
        rebuildDrawing()
    }

    private func rebuildDrawing() {
        drawing = depiction.map { StructureDrawing($0, options: .init(atomNumbers: atomNumbers)) }
        emit(.drawing)
    }

    /// The flat drawing as sticks for the tilt view (hydrogens folded unless Explicit H).
    var tiltMolecule: Molecule? { depiction?.flatMolecule(hydrogens: !showHydrogens) }

    /// A 3D structure from a SMILES (offline, UFF cleanup), off the main thread.
    nonisolated static func build3D(_ smiles: String) async -> Result<Molecule, Error> {
        await Task.detached(priority: .userInitiated) { Result { try SMILES3D.build(smiles) } }.value
    }
}

extension EditorModel {
    private static var drawingModels: [ObjectIdentifier: DrawingPanelModel] = [:]
    /// The 2D panel's state for this window (kept so commands and test hooks can drive it).
    var drawingModel: DrawingPanelModel {
        if let m = Self.drawingModels[ObjectIdentifier(self)] { return m }
        let m = DrawingPanelModel()
        Self.drawingModels[ObjectIdentifier(self)] = m
        return m
    }
}
