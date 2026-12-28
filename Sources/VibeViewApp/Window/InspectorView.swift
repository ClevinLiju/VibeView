import simd
import SwiftUI
import MolCore
import MolRender
import MolAnalysis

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
            .controlSize(.large)
            .frame(maxWidth: .infinity)   // macOS 26 sizes segments to their text; spread them across the card
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
            if tab == "files" { FilesBrowserView(editor: editor) } else { details }
        }
        .sidebarBackdrop()
    }

    private var details: some View {
        let m = editor.molecule
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ToolCard(editor: editor)
                Divider().padding(.vertical, 4)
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
                if BiomoleculeSection.applies(editor) {
                    Divider().padding(.vertical, 4)
                    BiomoleculeSection(editor: editor)
                }
                if !editor.chargeSchemes.isEmpty {
                    Divider().padding(.vertical, 4)
                    ChargesSection(editor: editor)
                }
                if !m.atoms.isEmpty {
                    Divider().padding(.vertical, 4)
                    SurfaceSection(editor: editor)
                }
                if m.cell != nil {
                    Divider().padding(.vertical, 4)
                    CellSection(editor: editor)
                }
                if !m.atoms.isEmpty && m.cell == nil {
                    Divider().padding(.vertical, 4)
                    SymmetrySection(editor: editor)
                }
                if !m.atoms.isEmpty && m.cell == nil {
                    Divider().padding(.vertical, 4)
                    NamingSection(editor: editor)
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
    // This view can re-render with the new molecule before its parent drops a selection the molecule no longer
    // has (undo removing atoms), so the index is checked here too.
    var body: some View {
        if editor.molecule.atoms.indices.contains(index) { content }
    }
    @ViewBuilder private var content: some View {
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
                        editor.apply("Move Atom") { m in
                            guard m.atoms.indices.contains(index) else { return }   // atom gone since the field was shown
                            m.atoms[index].position[k] = v
                        }
                    }
                }
            }.padding(4)
        }
        LabeledContent("Hybridisation", value: BuildOps.hybridization(m, atom: index))
        LabeledContent("Neighbours", value: "\(m.neighbors(of: index).count)")
        if let s = editor.activeChargeScheme, editor.activeCharges.indices.contains(index) {
            LabeledContent("Charge (\(s))", value: String(format: "%+.4f", editor.activeCharges[index]))
        } else if a.charge != 0 {
            LabeledContent("Partial charge", value: String(format: "%+.4f", a.charge))
        }
        AtomColorRow(editor: editor, atoms: [index])
    }
}

private struct BondSection: View {
    @ObservedObject var editor: EditorModel
    let a: Int, b: Int
    var body: some View {
        if editor.molecule.atoms.indices.contains(max(a, b)) { content }   // see AtomSection
    }
    @ViewBuilder private var content: some View {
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
        // No title field: the window's title bar already names the file (the title still comes from the file or
        // a name lookup, and is written to files and job inputs).
        if !m.atoms.isEmpty {
            LabeledContent("Formula", value: hillFormula(m))
            LabeledContent("Mass", value: String(format: "%.2f g/mol", m.molecularWeight))
            LabeledContent("Size", value: "\(m.atoms.count) atoms · \(m.bonds.count) bonds")
        }
        Stepper("Charge: \(m.charge)", value: Binding(get: { m.charge }, set: { v in editor.apply("Set Charge") { $0.charge = v } }), in: -10...10)
        Stepper("Multiplicity: \(m.multiplicity)", value: Binding(get: { m.multiplicity }, set: { v in editor.apply("Set Multiplicity") { $0.multiplicity = v } }), in: 1...10)
    }
}


/// Atomic charges from the output: pick the scheme, colour or label the atoms, and compare schemes for one atom.
private struct ChargesSection: View {
    @ObservedObject var editor: EditorModel

    private static let ranges: [Double?] = [nil, 0.1, 0.25, 0.5, 1.0]

    var body: some View {
        let schemes = editor.chargeSchemes
        let q = editor.activeCharges
        Text("Atomic Charges").font(.headline)
        Picker("Scheme", selection: Binding(get: { editor.activeChargeScheme ?? "" }, set: { editor.showCharges($0, colour: false) })) {
            ForEach(schemes, id: \.self) { s in Text(s).tag(s).help(ChargeScheme.help(s)) }
        }
        .help(editor.activeChargeScheme.map(ChargeScheme.help) ?? "")
        Toggle("Colour atoms by charge", isOn: Binding(get: { editor.colorsByCharge }, set: { on in
            editor.renderOptions.colorScheme = on ? .charge(range: nil) : .element
        }))
        Toggle("Show charges as labels", isOn: Binding(get: { editor.renderOptions.labelMode == .charge }, set: { on in
            editor.setLabels(on ? .charge : .none)
        }))
        if editor.colorsByCharge {
            Picker("Colour range", selection: Binding(get: { editor.chargeRange }, set: { editor.chargeRange = $0 })) {
                ForEach(Self.ranges, id: \.self) { r in
                    Text(r.map { String(format: "±%.2f", $0) } ?? "Auto (largest |q|)").tag(r)
                }
            }
            ChargeLegend(range: editor.effectiveChargeRange)
        }
        if !q.isEmpty {
            let sum = q.reduce(0, +)
            LabeledContent("Range", value: String(format: "%+.3f … %+.3f", q.min() ?? 0, q.max() ?? 0))
            LabeledContent("Sum", value: String(format: "%+.3f e", sum))
        }
        // One atom selected: its charge in every scheme, side by side.
        if editor.selection.count == 1, let i = editor.selection.first, schemes.count > 1 {
            let all = editor.result?.atomicCharges(atomCount: editor.displayedMolecule.atoms.count) ?? [:]
            Text("Atom \(i + 1) in each scheme").font(.subheadline).foregroundStyle(.secondary).padding(.top, 2)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                ForEach(schemes, id: \.self) { s in
                    if let v = all[s], v.indices.contains(i) {
                        GridRow {
                            Text(s).foregroundStyle(s == editor.activeChargeScheme ? .primary : .secondary)
                            Text(String(format: "%+.4f", v[i])).monospacedDigit()
                        }
                    }
                }
            }
            .font(.callout)
        }
    }
}

/// Red (negative) – white – blue (positive) bar matching the 3D colours.
private struct ChargeLegend: View {
    let range: Double
    var body: some View {
        VStack(spacing: 2) {
            LinearGradient(colors: [Color(red: 0.84, green: 0.10, blue: 0.11), .white, Color(red: 0.13, green: 0.30, blue: 0.86)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(height: 10)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary.opacity(0.4), lineWidth: 0.5))
            HStack {
                Text(String(format: "−%.2f", range)); Spacer(); Text("0"); Spacer(); Text(String(format: "+%.2f", range))
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// Molecular surface: kind, colouring, look; area and volume when done.
private struct SurfaceSection: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        let on = editor.molSurface != nil
        HStack {
            Text("Surface").font(.headline)
            Spacer()
            Toggle("", isOn: Binding(get: { on }, set: { $0 ? editor.showSurface(ResultDefaults.surface.kind) : editor.hideSurface() }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                .help("Show a molecular surface")
        }
        if let s = editor.molSurface {
            Picker("Type", selection: binding(\.kind, s)) {
                ForEach(MolecularSurfaceKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("Solvent excluded: what a water molecule (1.4 Å probe) touches. Solvent accessible: where its centre can go. Van der Waals: the atoms' spheres.")
            Picker("Colour", selection: binding(\.colouring, s)) {
                ForEach(SurfaceColouring.allCases) { c in
                    Text(c.title).tag(c).disabled(c == .charge && editor.activeCharges.isEmpty)
                }
            }
            .help(s.colouring.help)
            Picker("Look", selection: binding(\.mode, s)) {
                Text("Solid").tag(SurfaceDisplayMode.solid)
                Text("Transparent").tag(SurfaceDisplayMode.transparent)
                Text("Mesh").tag(SurfaceDisplayMode.wireframe)
                Text("Dots").tag(SurfaceDisplayMode.points)
            }
            if s.mode == .transparent {
                HStack {
                    Text("Opacity").font(.caption).foregroundStyle(.secondary)
                    Slider(value: binding(\.opacity, s), in: 0.15...0.9)
                    SliderValueField(value: binding(\.opacity, s), format: "%.0f", range: 0.15...0.9, scale: 100, suffix: "%", width: 50)
                }
            }
            if s.colouring == .charge { SurfaceLegend(left: "−", right: "+", colours: [.init(red: 0.84, green: 0.10, blue: 0.11), .white, .init(red: 0.13, green: 0.30, blue: 0.86)]) }
            if s.colouring == .hydrophobicity { SurfaceLegend(left: "hydrophilic", right: "hydrophobic", colours: [.init(red: 0.15, green: 0.62, blue: 0.66), .white, .init(red: 0.93, green: 0.55, blue: 0.16)]) }
            HStack {
                if let atoms = s.atoms {
                    Text("\(atoms.count) selected atoms").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Whole Structure") { editor.molSurface?.atoms = nil }.controlSize(.small)
                } else {
                    Button("Selection Only") { editor.molSurface?.atoms = editor.selection.sorted() }
                        .controlSize(.small).disabled(editor.selection.isEmpty)
                        .help("Make the surface around the selected atoms only")
                }
            }
            if !editor.molSurfaceInfo.isEmpty { Text(editor.molSurfaceInfo).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
        }
    }

    private func binding<T>(_ kp: WritableKeyPath<MolSurfaceSettings, T>, _ s: MolSurfaceSettings) -> Binding<T> {
        Binding(get: { (editor.molSurface ?? s)[keyPath: kp] }, set: { v in editor.molSurface?[keyPath: kp] = v })
    }
}

private struct SurfaceLegend: View {
    let left: String, right: String
    let colours: [Color]
    var body: some View {
        VStack(spacing: 2) {
            LinearGradient(colors: colours, startPoint: .leading, endPoint: .trailing)
                .frame(height: 10).clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary.opacity(0.4), lineWidth: 0.5))
            HStack { Text(left); Spacer(); Text(right) }.font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Periodic cell of a crystal or POSCAR structure: parameters, volume, density and supercells.
private struct CellSection: View {
    @ObservedObject var editor: EditorModel
    @State private var na = 2
    @State private var nb = 2
    @State private var nc = 2
    var body: some View {
        if let c = editor.molecule.cell {
            let l = c.lengths, g = c.angles
            Text("Unit Cell").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                GridRow { Text("a").foregroundStyle(.secondary); Text(String(format: "%.4f Å", l.x)); Text("α").foregroundStyle(.secondary); Text(String(format: "%.2f°", g.x)) }
                GridRow { Text("b").foregroundStyle(.secondary); Text(String(format: "%.4f Å", l.y)); Text("β").foregroundStyle(.secondary); Text(String(format: "%.2f°", g.y)) }
                GridRow { Text("c").foregroundStyle(.secondary); Text(String(format: "%.4f Å", l.z)); Text("γ").foregroundStyle(.secondary); Text(String(format: "%.2f°", g.z)) }
            }
            .font(.callout.monospacedDigit())
            LabeledContent("Volume", value: String(format: "%.2f Å³", c.volume))
            if let d = editor.molecule.cellDensity { LabeledContent("Density", value: String(format: "%.3f g/cm³", d)) }
            Toggle("Show cell", isOn: $editor.renderOptions.showUnitCell)
            HStack(spacing: 4) {
                Text("Supercell")
                Spacer(minLength: 2)
                Stepper("\(na)", value: $na, in: 1...10).fixedSize()
                Text("×").foregroundStyle(.secondary)
                Stepper("\(nb)", value: $nb, in: 1...10).fixedSize()
                Text("×").foregroundStyle(.secondary)
                Stepper("\(nc)", value: $nc, in: 1...10).fixedSize()
            }
            .font(.callout)
            HStack {
                Button("Make Supercell") { editor.makeSupercell(na, nb, nc) }
                    .disabled(na * nb * nc == 1 || editor.molecule.atoms.count * na * nb * nc > 200_000)
                Button("Wrap Atoms") { editor.wrapIntoCell() }.help("Move atoms that stick out of the cell back inside it")
            }
            .controlSize(.small)
        }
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
            Button("Symmetrise") {
                let t = tolerance
                editor.apply("Symmetrise") { $0 = Symmetry.symmetrize($0, tolerance: t) }
                editor.statusMessage = "Symmetrised to \(Symmetry.detect(editor.molecule, tolerance: 0.01).schoenflies)"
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
