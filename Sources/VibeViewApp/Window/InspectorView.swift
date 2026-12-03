import simd
import SwiftUI
import MolCore
import MolRender

/// Right sidebar: the inspector for the structure and selection, or the Files browser.
struct InspectorView: View {
    @ObservedObject var editor: EditorModel
    @AppStorage("vibeview.rightSidebar.tab") private var tab = "inspector"

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Inspector").tag("inspector")
                Text("Files").tag("files")
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
            if tab == "files" { FilesBrowserView(editor: editor) } else { details }
        }
        .sidebarBackdrop()
    }

    private var details: some View {
        let m = editor.molecule
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let b = editor.selectedBond, m.bond(between: b.a, and: b.b) != nil {
                    BondSection(editor: editor, a: b.a, b: b.b)
                } else if editor.selection.count == 1, let i = editor.selection.first, m.atoms.indices.contains(i) {
                    AtomSection(editor: editor, index: i)
                } else if editor.selection.count == 2, let a = editor.selection.min(), let b = editor.selection.max(),
                          m.atoms.indices.contains(b), m.bond(between: a, and: b) != nil {
                    BondSection(editor: editor, a: a, b: b)
                } else if editor.selection.count > 1 {
                    MultiSection(editor: editor)
                } else {
                    SummarySection(editor: editor)
                }
                if !m.atoms.isEmpty {
                    Divider().padding(.vertical, 4)
                    SymmetrySection(editor: editor)
                }

            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct NumberField: View {
    let label: String
    let value: Double
    var format = "%.5f"
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        HStack {
            Text(label).frame(width: 24, alignment: .leading)
            TextField("", text: $text).textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if let v = Double(text) { commit(v) }; text = String(format: format, value) }
        }
        .onAppear { text = String(format: format, value) }
        .onChange(of: value) { _, v in if !focused { text = String(format: format, v) } }
    }
}

private struct AtomSection: View {
    @ObservedObject var editor: EditorModel
    let index: Int
    var body: some View {
        let m = editor.molecule
        let a = m.atoms[index]
        Text("Atom \(index + 1)").font(.headline)
        if let tag = editor.viewport.renderer.residueTag(of: index) {
            LabeledContent("Residue", value: (tag.isWater ? "Water · " : "") + tag.label + (tag.atomName.isEmpty ? "" : " · \(tag.atomName)"))
        }
        Picker("Element", selection: Binding(get: { a.atomicNumber }, set: { z in
            editor.apply("Change Element") { BuildOps.setElement(&$0, atom: index, to: z) }
        })) {
            ForEach(1...118, id: \.self) { z in Text("\(ElementInfo.symbol(z))  \(z)").tag(z) }
            if a.atomicNumber == 0 { Text("X").tag(0) }
        }
        GroupBox("Position (Å)") {
            VStack {
                ForEach(0..<3, id: \.self) { k in
                    NumberField(label: ["x", "y", "z"][k], value: a.position[k]) { v in
                        editor.apply("Move Atom") { $0.atoms[index].position[k] = v }
                    }
                }
            }.padding(4)
        }
        LabeledContent("Hybridization", value: BuildOps.hybridization(m, atom: index))
        LabeledContent("Neighbours", value: "\(m.neighbors(of: index).count)")
        LabeledContent("Partial charge", value: String(format: "%+.4f", a.charge))
        AtomColorRow(editor: editor, atoms: [index])
    }
}

private struct BondSection: View {
    @ObservedObject var editor: EditorModel
    let a: Int, b: Int
    var body: some View {
        let m = editor.molecule
        let order = m.bond(between: a, and: b)?.order ?? .single
        Text("Bond \(a + 1) – \(b + 1)").font(.headline)
        NumberField(label: "d", value: m.distance(a, b), format: "%.4f") { v in
            guard v > 0.2 else { return }
            editor.apply("Set Distance") { $0.setDistance(a, b, to: v) }
        }
        Text("Length in Å").font(.caption).foregroundStyle(.secondary)
        Picker("Order", selection: Binding(get: { order }, set: { o in
            editor.apply("Change Bond Order") { BuildOps.setBondOrder(&$0, a, b, o) }
            editor.selectedBond = editor.molecule.bond(between: a, and: b)
        })) {
            Text("Single").tag(BondOrder.single)
            Text("Aromatic").tag(BondOrder.aromatic)
            Text("Double").tag(BondOrder.double)
            Text("Triple").tag(BondOrder.triple)
        }
    }
}

private struct MultiSection: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        let m = editor.molecule
        let pts = editor.selection.filter { m.atoms.indices.contains($0) }.map { m.atoms[$0].position }
        let c = Geometry.centroid(pts)
        Text("\(editor.selection.count) atoms selected").font(.headline)
        LabeledContent("Centroid x", value: String(format: "%.4f", c.x))
        LabeledContent("Centroid y", value: String(format: "%.4f", c.y))
        LabeledContent("Centroid z", value: String(format: "%.4f", c.z))
        AtomColorRow(editor: editor, atoms: editor.selection)
        Button("Delete Selection") { editor.deleteSelection() }
    }
}

private struct SummarySection: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        let m = editor.molecule
        Text("Molecule").font(.headline)
        TextField("Title", text: Binding(get: { m.title }, set: { t in editor.apply("Edit Title") { $0.title = t } }))
            .textFieldStyle(.roundedBorder)
        if !m.atoms.isEmpty {
            LabeledContent("Formula", value: hillFormula(m))
            LabeledContent("Mass", value: String(format: "%.2f g/mol", m.molecularWeight))
            LabeledContent("Size", value: "\(m.atoms.count) atoms · \(m.bonds.count) bonds")
        }
        Stepper("Charge: \(m.charge)", value: Binding(get: { m.charge }, set: { v in editor.apply("Set Charge") { $0.charge = v } }), in: -10...10)
        Stepper("Multiplicity: \(m.multiplicity)", value: Binding(get: { m.multiplicity }, set: { v in editor.apply("Set Multiplicity") { $0.multiplicity = v } }), in: 1...10)
    }
}


/// Point group of the current structure, with a one-click symmetrize.
private struct SymmetrySection: View {
    @ObservedObject var editor: EditorModel
    @StateObject private var state = StateBox<PointGroupResult?>(nil)
    @AppStorage("vibeview.symmetry.tolerance") private var tolerance = 0.1

    /// Elements worth listing (identity left out).
    private var elements: [(Int, SymmetryElement)] {
        (state.value?.elements ?? []).enumerated().filter { if case .identity = $0.element { return false }; return true }.map { ($0.offset, $0.element) }
    }

    var body: some View {
        Text("Symmetry").font(.headline)
        LabeledContent("Point group") {
            if let g = state.value { Text(g.schoenflies).font(.body.weight(.semibold)) + Text("  order \(g.order)").foregroundStyle(.secondary) }
            else { Text(editor.molecule.atoms.count > 400 ? "large structure" : "…").foregroundStyle(.secondary) }
        }
        Picker("Tolerance", selection: $tolerance) {
            Text("Tight 0.01 Å").tag(0.01); Text("Normal 0.1 Å").tag(0.1); Text("Loose 0.3 Å").tag(0.3)
        }
        HStack {
            Button("Symmetrize") {
                let t = tolerance
                editor.apply("Symmetrize") { $0 = Symmetry.symmetrize($0, tolerance: t) }
                editor.statusMessage = "Symmetrized to \(Symmetry.detect(editor.molecule, tolerance: 0.01).schoenflies)"
            }
            .help("Snap the coordinates to the exact point group found at this tolerance")
            Spacer()
        }
        if !elements.isEmpty {
            HStack {
                Text("Elements").font(.subheadline.weight(.semibold))
                Spacer()
                Button("All") { editor.symmetrySelection = Set(elements.map(\.0)) }
                    .help("Draw every symmetry element")
                Button("None") { editor.symmetrySelection = [] }
                    .disabled(editor.symmetrySelection.isEmpty)
            }
            .buttonStyle(.borderless).controlSize(.small)
            VStack(alignment: .leading, spacing: 1) {
                ForEach(elements, id: \.0) { (k, e) in
                    let on = editor.symmetrySelection.contains(k)
                    Button {
                        if on { editor.symmetrySelection.remove(k) } else { editor.symmetrySelection.insert(k) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: on ? "checkmark.square.fill" : "square")
                                .foregroundStyle(on ? Color.accentColor : Color.secondary).frame(width: 14)
                            Image(systemName: symbol(e)).foregroundStyle(color(e)).frame(width: 16)
                            Text(e.title(principal: state.value?.principalAxis)).font(.callout)
                            Spacer()
                        }
                        .padding(.vertical, 3).padding(.horizontal, 6)
                        .background(on ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(on ? "Hide this element" : "Show this element in the view (tick several to compare)")
                }
            }
        }
        Color.clear.frame(height: 0)
            .task(id: TaskKey(molecule: editor.molecule, tolerance: tolerance)) {
                let m = editor.molecule, t = tolerance
                guard m.atoms.count <= 400 else { state.value = nil; push(); return }
                try? await Task.sleep(for: .milliseconds(150))
                if Task.isCancelled { return }
                let r = await Task.detached(priority: .utility) { Symmetry.detect(m, tolerance: t) }.value
                // A different structure/point group: the old ticks no longer mean anything (first detection keeps them).
                if let old = state.value, old.elements != r.elements { editor.symmetrySelection = [] }
                state.value = r
                push()
            }
            .onChange(of: editor.symmetrySelection) { _, _ in push() }
            .onDisappear { editor.viewport.renderer.symmetryOverlay = nil }
    }

    /// Send the elements to the 3D view (or clear them).
    private func push() {
        guard !editor.symmetrySelection.isEmpty, let r = state.value, !editor.molecule.atoms.isEmpty else {
            editor.viewport.renderer.symmetryOverlay = nil; return
        }
        let m = editor.molecule
        let pos = m.atoms.map(\.position)
        let c = Geometry.centerOfMass(pos, masses: m.atoms.map { Elements.element($0.atomicNumber).mass })
        let radius = (pos.map { simd_distance($0, c) }.max() ?? 1) + 0.8
        editor.viewport.renderer.symmetryOverlay = SymmetryOverlay(center: c, radius: radius, elements: r.elements.map { Symmetry.refined($0, molecule: m, center: c) },
                                                                    shown: editor.symmetrySelection)
    }

    private func symbol(_ e: SymmetryElement) -> String {
        switch e {
        case .rotation: "arrow.triangle.2.circlepath"; case .reflection: "square.split.diagonal"
        case .improperRotation: "arrow.uturn.down.circle"; case .inversion: "smallcircle.filled.circle"; case .identity: "circle"
        }
    }

    private func color(_ e: SymmetryElement) -> Color {
        let c: RGBA
        switch e {
        case .rotation: c = SymmetryOverlay.axisColor; case .reflection: c = SymmetryOverlay.planeColor
        case .improperRotation: c = SymmetryOverlay.improperColor; case .inversion, .identity: c = SymmetryOverlay.inversionColor
        }
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    private struct TaskKey: Equatable { let molecule: Molecule; let tolerance: Double }
}
