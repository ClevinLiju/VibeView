import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolBuild
import MolRender

/// Side panel: the structure as a 2D skeletal drawing with its SMILES. Type or paste a SMILES to draw it, then build
/// it in 3D (replace the structure, open a new window, or add it as a layer). "Tilt" shows the flat drawing as
/// sticks you can turn in 3D.
struct DrawingPanel: View {
    @ObservedObject var editor: EditorModel
    @ObservedObject private var model: DrawingPanelModel

    init(editor: EditorModel) {
        self.editor = editor
        model = editor.drawingModel
    }
    @FocusState private var fieldFocused: Bool
    @AppStorage(InterfaceStyle.key) private var interface = InterfaceStyle.classic.rawValue
    private var graphite: Bool { interface == InterfaceStyle.graphite.rawValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if model.mode == .edit {
                SketchEditor(sketch: model.sketch, editor: editor, style: paperStyle, paper: graphite, subscriptDigits: $model.subscriptDigits, onBuild: build)
            } else {
                smilesField
                ZStack {
                    // Graphite: the flat drawing sits on a white paper card (tilt view stays dark).
                    RoundedRectangle(cornerRadius: 10).fill(graphite && model.mode == .flat ? Color.white : Color(nsColor: .textBackgroundColor))
                    RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08))
                    content
                }
                .frame(minHeight: 220)
                optionsRow
                actionsRow
            }
        }
        .padding(12)
        .frame(minWidth: 300, idealWidth: 380, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(graphite ? Color(red: 0.06, green: 0.063, blue: 0.07) : Color(nsColor: .windowBackgroundColor))
        .onAppear { model.follow(editor.molecule) }
        .onChange(of: editor.molecule) { _, m in model.follow(m) }
        .onChange(of: model.depiction) { _, _ in model.refreshTilt(theme: editor.renderOptions.theme) }
        .onChange(of: model.mode) { _, _ in model.refreshTilt(theme: editor.renderOptions.theme) }
    }

    private var paperStyle: DrawingStyle {
        var s = model.style
        if graphite { s.foreground = .black }
        return s
    }

    private var header: some View {
        HStack {
            Label("2D Structure", systemImage: "hexagon").font(.headline)
            Spacer()
            Picker("View", selection: $model.mode) {
                Text("Flat").tag(DrawingPanelModel.Mode.flat)
                Text("Edit").tag(DrawingPanelModel.Mode.edit)
                Text("Tilt 3D").tag(DrawingPanelModel.Mode.tilt)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Flat: the skeletal drawing. Edit: draw a structure in 2D, then render it in 3D. Tilt 3D: the drawing as sticks; drag to turn it.")
            Button { editor.showDrawing = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain).help("Close the 2D panel (⌥⌘D)")
        }
    }

    private var smilesField: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField("Type or paste a SMILES, e.g. CC(=O)Oc1ccccc1C(=O)O", text: $model.text)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .focused($fieldFocused)
                    .onSubmit { model.preview() }
                    .onChange(of: model.text) { _, _ in model.textEdited() }
                Button { copy(model.text) } label: { Image(systemName: "doc.on.doc") }
                    .help("Copy SMILES").disabled(model.text.isEmpty)
            }
            Text(model.status).font(.caption).foregroundStyle(model.error == nil ? Color.secondary : Color.red)
                .lineLimit(2)
        }
    }

    @ViewBuilder private var content: some View {
        if let d = model.drawing {
            switch model.mode {
            case .flat, .edit:
                StructureCanvas(drawing: d, style: paperStyle)
                    .padding(4)
                    .contextMenu { exportMenu }
            case .tilt:
                ZStack(alignment: .bottomTrailing) {
                    MoleculeSceneView(renderer: model.tiltRenderer)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    HStack(spacing: 6) {
                        Button("Flat On") { model.resetTilt(); model.tiltRenderer.camera.fit(center: model.tiltCenter, radius: model.tiltRadius * 1.1, animated: true) }
                        Button("Tilt") { model.tiltToStart() }
                        Button(model.wobble ? "Stop" : "Rock") { model.toggleWobble() }
                    }
                    .controlSize(.small).padding(8)
                }
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "hexagon").font(.system(size: 34, weight: .thin)).foregroundStyle(.tertiary)
                Text(model.emptyMessage).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding()
        }
    }

    private var optionsRow: some View {
        HStack(spacing: 12) {
            Toggle("Atom numbers", isOn: $model.atomNumbers)
            Toggle("Colour", isOn: $model.style.colorByElement).help("Colour heteroatom labels by element")
            if model.hasLabels { Toggle("Subscripts", isOn: $model.subscriptDigits).help("Draw the digits at the end of atom labels as subscripts: R₁") }
            Toggle("Explicit H", isOn: $model.showHydrogens).help("Draw every hydrogen as its own atom instead of folding them into labels")
        }
        .toggleStyle(.checkbox).controlSize(.small)
    }

    private var actionsRow: some View {
        HStack(spacing: 8) {
            Menu {
                Button("Replace Structure") { build(.replace) }
                Button("Open in New Window") { build(.newWindow) }
                Button("Add as Layer") { build(.layer) }
            } label: { Label("Build 3D", systemImage: "cube") } primaryAction: { build(model.isTyped ? .replace : .newWindow) }
            .fixedSize()
            .disabled(model.depiction == nil || model.text.isEmpty)
            .help("Make a 3D structure from the SMILES (UFF cleanup; use Optimise with xtb afterwards for a real geometry)")
            Spacer()
            Menu { exportMenu } label: { Label("Copy / Export", systemImage: "square.and.arrow.up") }
                .fixedSize().disabled(model.drawing == nil)
        }
        .controlSize(.regular)
    }

    @ViewBuilder private var exportMenu: some View {
        Button("Copy Image (PDF + PNG)") { if let d = model.drawing { DrawingExport.copyImage(d, style: model.style) } }
        Button("Copy SVG") { if let d = model.drawing { DrawingExport.copySVG(d, colorByElement: model.style.colorByElement) } }
        Button("Copy SMILES") { copy(model.text) }
        Button("Copy ChemDraw (CDXML)") {
            if let d = model.depiction { DrawingExport.copyText(d.cdxml(subscriptDigits: model.subscriptDigits), kinds: [NSPasteboard.PasteboardType("com.cambridgesoft.chemdraw.cdxml")]) }
        }
        Button("Copy Molfile (2D)") { if let d = model.depiction { DrawingExport.copyText(d.molfile2D()) } }
        Divider()
        Button("Export ChemDraw (.cdxml)…") { export("cdxml") }
        Button("Export Molfile 2D (.mol)…") { export("mol") }
        Button("Export SVG…") { export("svg") }
        Button("Export PNG…") { export("png") }
        Button("Export PDF…") { export("pdf") }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        editor.statusMessage = "Copied SMILES"
    }

    private func export(_ ext: String) {
        guard let d = model.drawing, let dep = model.depiction else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
        panel.nameFieldStringValue = (editor.fileURL?.deletingPathExtension().lastPathComponent ?? "structure") + "-2d." + ext
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try DrawingExport.write(d, depiction: dep, style: model.style, to: url); editor.statusMessage = "Saved \(url.lastPathComponent)" }
        catch { NSAlert(error: error).runModal() }
    }

    enum BuildTarget { case replace, newWindow, layer }

    private func build(_ target: BuildTarget) { build(target, smiles: model.text, labels: model.isTyped ? [:] : model.structureLabels) }

    /// `labels`: free-text labels of the SMILES's atoms, put back on the built ones.
    private func build(_ target: BuildTarget, smiles: String, labels: [Int: String]) {
        let smi = smiles.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !smi.isEmpty else { return }
        editor.busyMessage = "Building 3D structure…"
        Task.detached(priority: .userInitiated) {
            let result = Result {
                var m = try SMILES3D.build(smi)
                for (k, l) in labels where k < m.atoms.count { m.atoms[k].pseudoLabel = l }
                return m
            }
            await MainActor.run {
                editor.busyMessage = nil
                switch result {
                case .failure(let e): model.error = "\(e)"; model.status = "Can't build: \(e)"
                case .success(let m):
                    switch target {
                    case .replace: editor.replaceMolecule(m, actionName: "Structure from SMILES"); editor.fitView()
                    case .layer: editor.addLayer(m, name: smi)
                    case .newWindow: DrawingExport.openInNewWindow(m)
                    }
                    model.adoptTyped()
                }
            }
        }
    }
}

/// State of a drawing panel: the SMILES text, what it draws, and the tilt view.
@MainActor
final class DrawingPanelModel: ObservableObject {
    enum Mode: Hashable { case flat, edit, tilt }
    /// The 2D editor's sketch (Edit mode).
    let sketch = SketchModel()
    @Published var text = ""
    @Published var status = ""
    @Published var error: String?
    @Published var depiction: Depiction?
    @Published var mode: Mode = .flat
    @Published var atomNumbers = false { didSet { rebuildDrawing() } }
    @Published var showHydrogens = false { didSet { redepict() } }
    @Published var style = DrawingStyle()
    @Published var wobble = false
    @Published private(set) var drawing: StructureDrawing?
    /// True while the text is a SMILES typed by the user (not the structure's own).
    private(set) var isTyped = false
    private var structureSMILES = ""
    /// Free-text labels of the structure by position in its SMILES.
    private(set) var structureLabels: [Int: String] = [:]
    /// Trailing digits of free-text labels as subscripts (R1 → R₁).
    @Published var subscriptDigits = UserDefaults.standard.object(forKey: "vibeview.draw.subscriptDigits") as? Bool ?? true {
        didSet { UserDefaults.standard.set(subscriptDigits, forKey: "vibeview.draw.subscriptDigits"); rebuildDrawing() }
    }
    private var source: Molecule?
    private var sourceCharges: [Int]?
    /// Stereo of a typed SMILES (nil: read from the structure's 3D coordinates).
    private var sourceStereo: StereoSpec?
    private var settingText = false
    private var lastPreviewed = ""
    private var wobbleTimer: Timer?
    private var wobblePhase = 0.0

    static let maxHeavyAtoms = 300

    lazy var tiltRenderer: MoleculeRenderer = {
        var o = RenderOptions()
        o.style = .tube
        let r = MoleculeRenderer(molecule: Molecule(), options: o)
        r.autoSelect = false
        r.dragTool = .rotate
        return r
    }()
    private(set) var tiltCenter = Vec3.zero
    private(set) var tiltRadius = 3.0

    var emptyMessage: String {
        source == nil && !isTyped ? "Sketch or open a structure, or type a SMILES above." : (status.isEmpty ? "Nothing to draw" : status)
    }

    /// The editor's structure changed: draw it unless the user is previewing their own SMILES.
    func follow(_ m: Molecule) {
        let heavy = m.atoms.filter { $0.atomicNumber != 1 }.count
        if m.atoms.isEmpty {
            structureSMILES = ""
            if !isTyped { source = nil; setText(""); depiction = nil; status = "" ; rebuildDrawing() }
            return
        }
        guard heavy <= Self.maxHeavyAtoms else {
            if !isTyped { source = nil; setText(""); depiction = nil; status = "Too large to draw in 2D (\(heavy) heavy atoms; the limit is \(Self.maxHeavyAtoms))."; rebuildDrawing() }
            return
        }
        let written = SMILES.writeOrdered(m)
        structureSMILES = written.smiles
        structureLabels = [:]
        for (k, i) in written.order.enumerated() { if let l = m.atoms[i].pseudoLabel { structureLabels[k] = l } }
        guard !isTyped else { return }
        source = m; sourceCharges = nil; sourceStereo = nil
        setText(structureSMILES)
        status = "SMILES of the structure (\(m.formula))"
        error = nil
        redepict()
    }

    func textEdited() {
        guard !settingText else { return }
        // SwiftUI reports programmatic changes late; the structure's own SMILES isn't an edit.
        if text == structureSMILES && !isTyped { return }
        if text == lastPreviewed { return }
        isTyped = true
        status = "Press Return to draw this SMILES"
        error = nil
    }

    /// Draw the typed SMILES.
    func preview() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { isTyped = false; return }
        lastPreviewed = text
        do {
            let r = try SMILES.parse(t, addHydrogens: true)
            source = r.molecule; sourceCharges = r.formalCharges; sourceStereo = r.stereo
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

    private func setText(_ s: String) { settingText = true; text = s; settingText = false }

    private func redepict() {
        guard let m = source else { depiction = nil; rebuildDrawing(); return }
        depiction = Depictor.depict(m, formalCharges: sourceCharges, keepHydrogens: showHydrogens, stereo: sourceStereo)
        rebuildDrawing()
    }

    private func rebuildDrawing() {
        drawing = depiction.map { StructureDrawing($0, options: .init(atomNumbers: atomNumbers, subscriptDigits: subscriptDigits)) }
    }

    var hasLabels: Bool { drawing?.labels.contains(where: \.pseudo) ?? false }

    func refreshTilt(theme: RenderTheme) {
        guard mode == .tilt, let d = depiction else { return }
        var o = tiltRenderer.options
        o.theme = theme
        if tiltRenderer.options != o { tiltRenderer.options = o }
        let flat = d.flatMolecule(hydrogens: !showHydrogens)
        tiltRenderer.setMolecule(flat)
        let s = tiltRenderer.boundingSphere()
        tiltCenter = s.center; tiltRadius = s.radius
        // Fit once the view has its real size, then turn it so it reads as 3D.
        DispatchQueue.main.async { [weak self] in self?.tiltToStart() }
    }

    func tiltToStart() {
        resetTilt()
        tiltRenderer.camera.fit(center: tiltCenter, radius: tiltRadius * 1.1, animated: false)
        let k = tiltRenderer.camera.orbitSensitivity
        tiltRenderer.camera.orbit(dx: 0.6 / k, dy: 0.45 / k)
    }

    func resetTilt() {
        tiltRenderer.camera.setStandardView(.front)
    }

    func toggleWobble() {
        wobble.toggle()
        wobbleTimer?.invalidate(); wobbleTimer = nil
        guard wobble else { return }
        wobbleTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let prev = sin(self.wobblePhase) * 0.6
                self.wobblePhase += 0.03
                let now = sin(self.wobblePhase) * 0.6
                self.tiltRenderer.camera.orbit(dx: (now - prev) / self.tiltRenderer.camera.orbitSensitivity, dy: 0)
            }
        }
    }

    deinit { wobbleTimer?.invalidate() }
}


/// Edit mode: tool palette, drawing surface, the sketch's live SMILES and "Render 3D".
private struct SketchEditor: View {
    @ObservedObject var sketch: SketchModel
    @ObservedObject var editor: EditorModel
    var style: DrawingStyle
    var paper: Bool
    @Binding var subscriptDigits: Bool
    var onBuild: (DrawingPanel.BuildTarget, String, [Int: String]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SketchToolbar(sketch: sketch)
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(paper ? Color.white : Color(nsColor: .textBackgroundColor))
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08))
                SketchCanvas(sketch: sketch, style: style, subscriptDigits: subscriptDigits).clipShape(RoundedRectangle(cornerRadius: 10))
                if sketch.isEmpty {
                    VStack(spacing: 8) {
                        Text("Click to place a carbon, click an atom to grow a chain, drag between atoms to bond them. Pick a ring or an element above.")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if !editor.molecule.atoms.isEmpty {
                            Button("Start from the 3D Structure") { sketch.load(Depictor.depict(editor.molecule)) }
                        }
                    }
                    .padding(24).allowsHitTesting(!editor.molecule.atoms.isEmpty)
                }
            }
            .frame(minHeight: 260)
            HStack(spacing: 6) {
                Text(sketch.smiles ?? "—").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                if let s = sketch.smiles {
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless).help("Copy SMILES")
                }
            }
            HStack(spacing: 8) {
                Menu {
                    Button("Replace Structure") { render(.replace) }
                    Button("Open in New Window") { render(.newWindow) }
                    Button("Add as Layer") { render(.layer) }
                } label: { Label("Render 3D", systemImage: "cube") } primaryAction: { render(.replace) }
                .fixedSize()
                .disabled(sketch.isEmpty)
                .help("Build a 3D structure from the drawing (hydrogens added, UFF cleanup) and show it in the 3D view")
                if sketch.molecule.atoms.contains(where: { $0.pseudoLabel != nil }) {
                    Toggle("Subscripts", isOn: $subscriptDigits).toggleStyle(.checkbox).controlSize(.small).help("Draw the digits at the end of atom labels as subscripts: R₁")
                }
                Spacer()
                if !editor.molecule.atoms.isEmpty {
                    Button("Load Structure") { sketch.load(Depictor.depict(editor.molecule)) }
                        .help("Replace the sketch with the 2D drawing of the 3D structure")
                }
                Menu {
                    Button("Copy ChemDraw (CDXML)") { DrawingExport.copyText(sketch.depiction.cdxml(subscriptDigits: subscriptDigits), kinds: [NSPasteboard.PasteboardType("com.cambridgesoft.chemdraw.cdxml")]) }
                    Button("Copy Molfile (2D)") { DrawingExport.copyText(sketch.depiction.molfile2D()) }
                    Button("Copy Image (PDF + PNG)") { DrawingExport.copyImage(StructureDrawing(sketch.depiction, options: .init(subscriptDigits: subscriptDigits)), style: style) }
                } label: { Image(systemName: "square.and.arrow.up") }
                .fixedSize().disabled(sketch.isEmpty)
            }
        }
    }

    private func render(_ t: DrawingPanel.BuildTarget) {
        guard let b = sketch.build else { return }
        onBuild(t, b.smiles, b.labels)
    }
}
