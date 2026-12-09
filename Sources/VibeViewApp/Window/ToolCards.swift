import SwiftUI
import AppKit
import MolCore
import MolBuild
import MolCommand
import MolRender

// The active tool's controls at the top of the inspector (Avogadro-style tool settings). Shift moves or rotates by
// exact amounts (MolBuild `Manipulate`), Pick selects by element / fragment / one bond further / atom numbers, Orbit
// sets the view, Sketch shows what is being placed, Link and Gauge host the controls that otherwise float in the
// 3D view (they still do while the inspector is hidden).

enum ManipulateCentre: Hashable { case origin, selection, atom }
enum ManipulateScope: Hashable { case selection, everything }

extension EditorModel {
    /// Shift card ▸ Apply: rotate (X, then Y, then Z) about the centre, then translate; one undo step.
    func manipulate(translate: Vec3, rotateDegrees: Vec3, about c: ManipulateCentre, atom: Int?, scope: ManipulateScope) {
        let atoms: Set<Int>? = scope == .selection && !selection.isEmpty ? selection : nil
        let moving = atoms.map(Array.init) ?? Array(molecule.atoms.indices)
        let centre: Vec3
        switch c {
        case .origin: centre = .zero
        case .atom where atom.map({ molecule.atoms.indices.contains($0) }) ?? false: centre = molecule.atoms[atom!].position
        default: centre = moving.isEmpty ? .zero : moving.map { molecule.atoms[$0].position }.reduce(.zero, +) / Double(moving.count)
        }
        apply("Move Atoms") { Manipulate.apply(&$0, atoms: atoms, translate: translate, rotateDegrees: rotateDegrees, about: centre) }
    }
    func alignPrincipalAxes() { apply("Align to Principal Axes") { Manipulate.alignToPrincipalAxes(&$0) } }
    func growSelection() { selection = Manipulate.grow(selection, in: molecule) }
    func selectFragments() {
        var out = Set<Int>()
        for i in selection where !out.contains(i) { out.formUnion(molecule.fragment(containing: i)) }
        selection = out
    }
    nonisolated static let cleanUpAtomLimit = 500
    func cleanUpGeometry() {
        guard molecule.atoms.count <= Self.cleanUpAtomLimit else { return }
        apply("Clean Up") { $0 = Cleanup.minimize($0).molecule }
    }
    /// What the Sketch tool places, for its card.
    var payloadTitle: String {
        switch payload {
        case .element(let z): return ElementInfo.name(z)
        case .fragment(let id): return FragmentLibrary.fragment(id: id)?.name ?? id
        case .group(let id): return GroupLibrary.group(id: id)?.name ?? id
        }
    }
}

struct ToolCard: View {
    @ObservedObject var editor: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(editor.tool.title, systemImage: editor.tool.symbol).font(.headline)
            switch editor.tool {
            case .rotate: OrbitCard(editor: editor)
            case .select: PickCard(editor: editor)
            case .move: ShiftCard(editor: editor)
            case .build: SketchCard(editor: editor)
            case .bond: LinkControls(editor: editor)
            case .measure: MeasureControls(editor: editor)
            }
        }
        if editor.tool != .measure && !editor.monitors.isEmpty {
            Divider().padding(.vertical, 4)
            Text("Measurements").font(.headline)
            MeasureControls(editor: editor)
        }
    }
}

private struct OrbitCard: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        HStack {
            Button("Fit") { editor.fitView() }
            Text("Look along").foregroundStyle(.secondary)
            Button("X") { editor.standardView(.alongX) }
            Button("Y") { editor.standardView(.alongY) }
            Button("Z") { editor.standardView(.alongZ) }
        }
        .controlSize(.small)
        Toggle("Orthographic", isOn: Binding(get: { editor.renderOptions.projection == .orthographic }, set: { _ in editor.toggleProjection() }))
            .toggleStyle(.switch)
    }
}

private struct PickCard: View {
    @ObservedObject var editor: EditorModel
    @State private var spec = ""
    @State private var specError: String?

    var body: some View {
        let m = editor.molecule
        HStack {
            Button("All") { editor.selectAll() }
            Button("None") { editor.selection = []; editor.selectedBond = nil }
            Button("Invert") { editor.invertSelection() }
        }
        .controlSize(.small).disabled(m.atoms.isEmpty)
        HStack {
            Menu("Element") {
                ForEach(Array(Set(m.atoms.map(\.atomicNumber))).sorted(), id: \.self) { z in
                    Button("\(ElementInfo.symbol(z)) (\(ElementInfo.name(z)))") { editor.selection = editor.atomsOfElement(z) }
                }
            }
            .fixedSize()
            Group {
                Button("Fragment") { editor.selectFragments() }.help("Extend the selection to the whole molecules it touches")
                Button("Grow") { editor.growSelection() }.help("Add the atoms bonded to the selection")
            }
            .disabled(editor.selection.isEmpty)
        }
        .controlSize(.small).disabled(m.atoms.isEmpty)
        TextField("Atoms, e.g. 1-5, 8 or C,O", text: $spec)
            .textFieldStyle(.roundedBorder)
            .onSubmit {
                do {
                    editor.selection = try AtomSpec.parse(spec).evaluateChecked(in: m, selection: editor.selection)
                    specError = nil
                } catch { specError = error.localizedDescription }
            }
        if let specError { Text(specError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        Text("\(editor.selection.count) of \(m.atoms.count) atoms selected").font(.caption).foregroundStyle(.secondary)
    }
}

private struct ShiftCard: View {
    @ObservedObject var editor: EditorModel
    // Typed text, read when Apply is pressed (a number field only commits on Return / focus loss, so a value typed
    // just before clicking Apply would otherwise be missed or stale).
    @State private var t = ["", "", ""]
    @State private var r = ["", "", ""]
    @State private var centre: ManipulateCentre = .selection
    @State private var atomNumber = 1
    @State private var scope: ManipulateScope = .selection

    var body: some View {
        let hasSel = !editor.selection.isEmpty
        Text("Translate by (Å)").font(.subheadline).foregroundStyle(.secondary)
        axisRow($t)
        Picker("Rotate around", selection: $centre) {
            Text("Origin").tag(ManipulateCentre.origin)
            Text("Centre").tag(ManipulateCentre.selection)
            Text("Atom").tag(ManipulateCentre.atom)
        }
        if centre == .atom {
            Stepper("Atom \(atomNumber)", value: $atomNumber, in: 1...max(1, editor.molecule.atoms.count))
        }
        Text("Rotate by (°)").font(.subheadline).foregroundStyle(.secondary)
        axisRow($r)
        Picker("Move", selection: Binding(get: { hasSel ? scope : .everything }, set: { scope = $0 })) {
            Text("Selected atoms").tag(ManipulateScope.selection)
            Text("Everything").tag(ManipulateScope.everything)
        }
        .disabled(!hasSel)
        HStack {
            Button("Reset") { t = ["", "", ""]; r = ["", "", ""] }
            if tv == nil || rv == nil { Text("Not a number").font(.caption).foregroundStyle(.red) }
            Spacer()
            Button("Apply") {
                guard let tv, let rv else { return }
                editor.manipulate(translate: tv, rotateDegrees: rv, about: centre, atom: atomNumber - 1, scope: hasSel ? scope : .everything)
            }
            .disabled(editor.molecule.atoms.isEmpty || tv == nil || rv == nil || (tv == .zero && rv == .zero))
        }
        Divider()
        HStack {
            Button("Centre at Origin") { editor.centerAtOrigin() }
            Button("Principal Axes") { editor.alignPrincipalAxes() }.help("Centre the structure and turn its principal axes onto x, y and z")
        }
        .controlSize(.small).disabled(editor.molecule.atoms.isEmpty)
    }

    private var tv: Vec3? { Manipulate.vector(from: t) }
    private var rv: Vec3? { Manipulate.vector(from: r) }

    private func axisRow(_ v: Binding<[String]>) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { k in
                VStack(alignment: .leading, spacing: 2) {
                    Text(["X", "Y", "Z"][k]).font(.caption).foregroundStyle(.secondary)
                    TextField("0", text: v[k])
                        .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                }
            }
        }
    }
}

private struct SketchCard: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        LabeledContent("Placing") { SketchPayloadButton(editor: editor) }
        HStack {
            Button("Add Hydrogens") { editor.addHydrogens() }
            Button("Clean Up") { editor.cleanUpGeometry() }
                .disabled(editor.molecule.atoms.count > EditorModel.cleanUpAtomLimit)
                .help(editor.molecule.atoms.count > EditorModel.cleanUpAtomLimit
                      ? "Clean up runs for up to \(EditorModel.cleanUpAtomLimit) atoms; use xtb for larger structures"
                      : "Tidy the geometry with the UFF force field")
        }
        .controlSize(.small).disabled(editor.molecule.atoms.isEmpty)
        Toggle("Auto-optimise while editing", isOn: $editor.autoOptimize)
            .controlSize(.small)
            .help("Relax the structure continuously as you edit (UFF, or SURFF with ORCA 7) (up to \(EditorModel.cleanUpAtomLimit) atoms); atoms moved with the Shift tool stay put. Undo takes back the whole relaxation.")
        if editor.autoOptimize {
            Picker("Force field", selection: Binding(get: { AutoOptimizeEngine.saved }, set: { AutoOptimizeEngine.saved = $0; editor.objectWillChange.send() })) {
                ForEach(AutoOptimizeEngine.allCases) { Text($0.title).tag($0) }
            }
            .controlSize(.small)
            .help("UFF relaxes in small steps you can watch. SURFF (ORCA 7's Simple, Universal and Robust Force Field: every element, polarisable charges, hydrogen bonds) runs ORCA once per edit and is usually more accurate for non-covalent contacts and conformers.")
        }
        Text("Click empty space to place · click a hydrogen to substitute it · click a heavy atom to replace it in place · ⌥-click an atom to grow from it · click a bond to cycle its order")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
