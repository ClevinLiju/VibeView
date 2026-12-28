import SwiftUI
import AppKit
import Combine
import SceneKit
import MolCore
import MolRender
import MolAnalysis
import MolIO

/// Keeps one `MoleculeRenderer` in sync with an `EditorModel` (molecule, frames, selection, measurements,
/// vibrations, render options) and routes viewport clicks to the active tool.
@MainActor
final class ViewportSync {
    let renderer: MoleculeRenderer
    private weak var editor: EditorModel?
    private var bag: Set<AnyCancellable> = []
    private var shownMolecule = Molecule()
    private var pushingSelection = false
    private var didFit = false
    private var fittedRadius = 1.0

    private var events: ViewportEventMonitor?
    /// Fired when the structure on screen changes; the molecular surface follows after a short pause.
    private let surfaceTrigger = PassthroughSubject<Void, Never>()

    init(editor: EditorModel) {
        self.editor = editor
        renderer = MoleculeRenderer(molecule: Molecule(), options: editor.renderOptions)
        PerfProbe.windowCreated(renderer)
        renderer.onSelectionChange = { [weak self] sel in
            guard let self, let ed = self.editor, !self.pushingSelection, ed.gauge == nil, ed.selection != sel else { return }
            ed.selection = sel
            if sel.count != 2 { ed.selectedBond = nil }
        }
        renderer.onPick = { [weak self] ev in self?.handlePick(ev) }
        events = ViewportEventMonitor(editor: editor)
        editor.installClipboardHandlers(on: renderer.view)
        renderer.onBoxSelect = { [weak self] sel, _ in self?.editor?.selection = sel }

        // Structure: either the browsed frame or the editable molecule.
        // @Published fires in willSet, so use the delivered values rather than reading the editor back.
        Publishers.CombineLatest4(editor.$molecule, editor.$frameIndex, editor.$result,
                                  Publishers.CombineLatest(editor.$chargeScheme, editor.$labelOverrides))
            .sink { [weak self] m, f, r, deco in
                let md = self?.editor?.mdMolecule(m, frame: self?.editor?.mdFrame)
                let frame = md ?? (f.flatMap { i in r?.steps.indices.contains(i) == true ? r?.steps[i] : nil }) ?? m
                let shown = ChargeDisplay.labelled(ChargeDisplay.apply(scheme: deco.0, result: r, to: frame), deco.1)
                self?.refreshStructure(shown, browsing: f != nil)
            }
            .store(in: &bag)
        // MD frames: the delivered values are the new ones (@Published fires before the property changes).
        Publishers.CombineLatest4(editor.$md.map { $0?.frameCount ?? -1 }.removeDuplicates(), editor.mdFrameState.$frame.removeDuplicates(),
                                  editor.$mdWhole.removeDuplicates(), editor.$mdAlign.removeDuplicates())
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _, f, _, _ in
                guard let self, let ed = self.editor else { return }
                let base = ed.mdMolecule(ed.molecule, frame: f) ?? ed.displayedMolecule
                self.refreshStructure(ChargeDisplay.labelled(ChargeDisplay.apply(scheme: ed.chargeScheme, result: ed.result, to: base), ed.labelOverrides),
                                      browsing: f != nil)
            }
            .store(in: &bag)
        // The atoms an open Gauge row will move are ringed like a selection, unless something is really selected.
        Publishers.CombineLatest(editor.$selection, editor.$gaugeHighlight).map { $0.isEmpty ? $1 : $0 }
            .removeDuplicates().sink { [weak self] sel in
            guard let self else { return }
            self.pushingSelection = true
            self.renderer.selection = sel.filter { $0 < self.shownMolecule.atoms.count }
            self.pushingSelection = false
        }.store(in: &bag)
        Publishers.CombineLatest4(editor.$renderOptions.removeDuplicates(), editor.$measurePicks.removeDuplicates(),
                                  editor.$monitors.removeDuplicates(), editor.$tool.removeDuplicates())
            .dropFirst()
            .sink { [weak self] o, p, mons, t in self?.applyOptions(o, picks: p, monitors: mons, tool: t) }
            .store(in: &bag)
        editor.$tool.sink { [weak self] t in
            guard let r = self?.renderer else { return }
            r.autoSelect = (t == .select || t == .rotate || t == .move)
            // Pick: drag draws a lasso (shift adds, ⌘/⌥ subtracts). Shift: drag moves the selection, ⌥-drag rotates it.
            r.dragTool = t == .select ? .lasso : t == .move ? .moveSelection : .rotate
        }.store(in: &bag)
        renderer.onSelectionMoved = { [weak self] _, after in
            guard let self, let ed = self.editor, ed.frameIndex == nil, ed.mdFrame == nil, after.count == ed.molecule.atoms.count else { return }
            let n = ed.selection.count
            ed.apply(n == 1 ? "Move Atom" : "Move \(n) Atoms") { $0.positions = after }
        }
        Publishers.CombineLatest3(editor.$activeModeIndex, editor.$vibrationAmplitude, editor.$showDisplacementArrows)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshVibration() }
            .store(in: &bag)
        Publishers.CombineLatest3(editor.$activeOrbitalIndex, editor.$orbitalIsovalue.removeDuplicates(), editor.$orbitalLook.removeDuplicates())
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let ed = self?.editor else { return }
                if ed.activeOrbitalIndex != nil && ed.densityView != nil { ed.densityView = nil }
                ed.refreshOrbitalSurface()
                ed.refreshKeptOrbitals()
            }
            .store(in: &bag)
        // Orbitals followed along a path are redrawn at the frame shown.
        Publishers.CombineLatest(editor.$frameIndex.removeDuplicates(), editor.$profilePointIndex.removeDuplicates()).dropFirst()
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let ed = self?.editor, ed.keptOrbitals.contains(where: { $0.track != nil }) else { return }
                ed.refreshKeptOrbitals()
            }
            .store(in: &bag)
        // Kept orbitals: drawn next to the selected one.
        editor.$keptOrbitals.removeDuplicates().dropFirst()
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] k in
                guard let ed = self?.editor else { return }
                if !k.isEmpty && ed.densityView != nil { ed.densityView = nil }
                ed.refreshKeptOrbitals()
            }
            .store(in: &bag)
        // Densities (electron, spin, excited states): also redrawn when the wavefunction file arrives.
        Publishers.CombineLatest4(editor.$densityView.removeDuplicates(), editor.$densityIsovalue.removeDuplicates(),
                                  editor.$orbitalLook.removeDuplicates(), editor.$wavefunction.map { $0 != nil }.removeDuplicates())
            .dropFirst()
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.editor?.refreshDensitySurface() }
            .store(in: &bag)
        // Molecular surface: rebuilt when its settings change, and after the structure has been still for a moment.
        editor.$molSurface.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.editor?.refreshMolecularSurface() }.store(in: &bag)
        surfaceTrigger.debounce(for: .milliseconds(350), scheduler: RunLoop.main)
            .sink { [weak self] in if self?.editor?.molSurface != nil { self?.editor?.refreshMolecularSurface() } }.store(in: &bag)
        // Overlaid layers and the structure's own opacity.
        editor.$layers.map { $0.map(\.overlay) }.removeDuplicates()
            .sink { [weak self] o in self?.renderer.overlayLayers = o }.store(in: &bag)
        Publishers.CombineLatest(editor.$referenceOpacity, editor.$layers.map(\.isEmpty))
            .sink { [weak self] a, empty in self?.renderer.primaryOpacity = empty ? 1 : a }.store(in: &bag)
        // PDB documents: residue names, chains and HELIX/SHEET records for the cartoon style.
        editor.$fileURL.removeDuplicates().sink { [weak self] url in self?.loadProteinRecords(url) }.store(in: &bag)
    }

    /// The records of the opened file, and the assembly the renderer's were made for.
    private(set) var fileRecords: PDBProteinRecords?
    private var recordsAssembly: String?

    /// The records of `m`: the file's, or those of the assembly it is.
    func records(for m: Molecule) -> PDBProteinRecords? {
        guard let f = fileRecords else { return renderer.proteinRecords }   // a trajectory's topology
        return m.assembly.flatMap { f.assembled($0) } ?? f
    }

    private func loadProteinRecords(_ url: URL?) {
        // A trajectory document takes its residues from the structure file found next to it.
        let url = url.map { MDTrajectoryFormat.isTrajectory($0) ? (MDTrajectoryLoader.findTopology(for: $0) ?? $0) : $0 }
        guard let url, ["pdb", "ent", "cif", "mmcif"].contains(url.pathExtension.lowercased()) else {
            fileRecords = nil; recordsAssembly = nil
            if renderer.proteinRecords != nil { renderer.proteinRecords = nil }
            return
        }
        Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return }
            let rec = PDBProteinRecords.parseAny(String(decoding: data, as: UTF8.self))
            await MainActor.run { [weak self] in
                guard let self else { return }
                fileRecords = rec
                recordsAssembly = shownMolecule.assembly
                renderer.proteinRecords = records(for: shownMolecule)
                editor?.recordsRevision += 1
            }
        }
    }

    // MARK: Sync

    /// Draws the structure at `positions` (a running optimisation) without changing the document; nil goes back.
    func showLive(_ positions: [Vec3]?) {
        guard let ed = editor, !shownMolecule.atoms.isEmpty else { return }
        if positions != nil, ed.frameIndex != nil || ed.mdFrame != nil || ed.activeModeIndex != nil || ed.gauge != nil { return }
        let p = positions ?? shownMolecule.positions
        guard p.count == shownMolecule.atoms.count, p != renderer.molecule.positions else { return }
        renderer.updatePositions(p)
    }

    private func refreshStructure(_ m: Molecule, browsing: Bool) {
        guard let ed = editor else { return }
        let sameTopology = m.atoms.count == shownMolecule.atoms.count && m.bonds == shownMolecule.bonds
            && zip(m.atoms, shownMolecule.atoms).allSatisfy { $0.atomicNumber == $1.atomicNumber && $0.charge == $1.charge && $0.customColor == $1.customColor && $0.label == $1.label }
        if sameTopology && !m.atoms.isEmpty {
            if m.atoms.map(\.position) != shownMolecule.atoms.map(\.position) { renderer.updatePositions(m.positions) }
        } else {
            let fit = !didFit || shownMolecule.atoms.isEmpty
            if !browsing { ed.applyAutoStyle() }
            if fileRecords != nil, m.assembly != recordsAssembly {
                recordsAssembly = m.assembly
                renderer.setMolecule(m, records: records(for: m))
            } else { renderer.setMolecule(m, fitCamera: false) }
            // The structure's periodic cell (crystals, POSCAR) is drawn and counted in the fit below.
            if renderer.options.unitCell != m.cell { renderer.options.unitCell = m.cell }
            ed.focusLabel = nil
            PerfProbe.structureShown(renderer, atoms: m.atoms.count)
            let sphere = renderer.boundingSphere()
            // Leave room to sketch around small structures; refit once the structure outgrows the view.
            // Room to sketch around a tiny structure being built (not around a loaded calculation's molecule).
            let target = m.atoms.count <= 5 && ed.result == nil ? max(sphere.radius, 2.4) : sphere.radius
            if !m.atoms.isEmpty && ((fit) || sphere.radius > fittedRadius * 1.2) {
                renderer.camera.fit(center: sphere.center, radius: target, animated: didFit)
                didFit = true; fittedRadius = target
            }
        }
        let moved = shownMolecule != m
        shownMolecule = m
        applyOptions(ed.renderOptions, picks: browsing ? [] : ed.measurePicks, monitors: ed.monitors, tool: ed.tool)
        if moved && ed.molSurface != nil { surfaceTrigger.send() }
    }

    private func applyOptions(_ o: RenderOptions, picks: [Int], monitors: [Monitor], tool: EditorTool) {
        var o = o
        let n = shownMolecule.atoms.count
        let p = picks.filter { $0 < n }
        var list = monitors.filter { $0.atoms.allSatisfy { $0 < n } }
        let current: Monitor? = switch p.count {
        case 2: .distance(p[0], p[1])
        case 3: .angle(p[0], p[1], p[2])
        case 4: .dihedral(p[0], p[1], p[2], p[3])
        default: nil
        }
        if let current, !list.contains(current) { list.append(current) }
        o.measurements = list
        o.unitCell = shownMolecule.cell
        // Numbered badges on the atoms the Gauge tool is picking or editing.
        o.pickNumbers = tool == .measure ? p : []
        if renderer.options != o { renderer.options = o }
    }

    private func refreshVibration() {
        guard let ed = editor else { return }
        renderer.vibration.amplitude = ed.vibrationAmplitude
        if let i = ed.activeModeIndex, let modes = ed.result?.normalModes, modes.indices.contains(i),
           modes[i].displacements.count == shownMolecule.atoms.count {
            if renderer.vibration.mode != modes[i] || !renderer.vibration.isPlaying { renderer.vibration.play(modes[i]) }
            renderer.showDisplacementArrows(ed.showDisplacementArrows ? modes[i] : nil, scale: 1.2 + 2 * ed.vibrationAmplitude,
                                            color: RGBA(0.2, 0.75, 0.35))
        } else {
            if renderer.vibration.isPlaying { renderer.vibration.stop() }
            renderer.showDisplacementArrows(nil)
        }
    }

    // MARK: Picking → tools

    private func handlePick(_ ev: PickEvent) {
        guard let ed = editor else { return }
        let m = shownMolecule
        var target = ViewportPick.empty(worldPoint(at: ev.location))
        switch ev.target {
        case .atom(let i): target = .atom(i)
        case .bond(let b) where m.bonds.indices.contains(b): target = .bond(m.bonds[b].a, m.bonds[b].b)
        default: break
        }
        if ed.tool == .select || ed.tool == .rotate || ed.tool == .move {
            if case .bond(let a, let b) = target { ed.selectedBond = ed.displayedMolecule.bond(between: a, and: b) }
            else if case .empty = target { ed.selectedBond = nil }
            // Proteins (cartoon): a click focuses the residue under the pointer; a click on empty space clears it.
            let clickToFocus = UserDefaults.standard.object(forKey: ViewKeys.clickToFocus) as? Bool ?? true
            if clickToFocus, ed.renderOptions.style == .cartoon, ev.clickCount == 1, ev.modifiers.intersection([.shift, .command, .option]).isEmpty {
                switch target {
                case .atom(let i): focus(atom: i)
                case .empty:
                    // A click on the ribbon between atoms: the residue whose CA is nearest on screen.
                    if let ca = ribbonResidue(at: ev.location) { focus(atom: ca) } else { clearFocus() }
                default: break
                }
            }
            return   // the renderer's auto-select handles atom selection
        }
        ViewportInteraction(editor: ed).handle(target, modifiers: ev.modifiers)
    }

    /// Focus the residue containing atom `i` (see `MoleculeRenderer.focus(onAtom:)`).
    func focus(atom i: Int) {
        guard let f = renderer.focus(onAtom: i) else { return }
        // Highlight the focused residue (heavy atoms) with the selection ring.
        editor?.selection = Set(f.center.filter { renderer.molecule.atoms[$0].atomicNumber != 1 })
        editor?.focusLabel = (f.tag.isWater ? "Water · " : "") + f.tag.label
            + (f.contacts.isEmpty ? "" : " · \(f.contacts.count) contact\(f.contacts.count == 1 ? "" : "s")")
    }

    /// CA atom of the cartoon residue drawn under a view point (within ~22 pt of its CA, front-most first).
    func ribbonResidue(at p: CGPoint) -> Int? {
        guard let prot = renderer.protein, prot.atomCount == renderer.molecule.atoms.count else { return nil }
        let atoms = renderer.molecule.atoms
        var best: (Int, CGFloat, CGFloat)?   // atom, screen distance, depth
        for r in prot.residues where r.ca >= 0 {
            let q = atoms[r.ca].position
            let v = renderer.view.projectPoint(SCNVector3(q.x, q.y, q.z))
            guard v.z > 0, v.z < 1 else { continue }
            let d = hypot(v.x - p.x, v.y - p.y)
            guard d < 22 else { continue }
            // prefer the nearest to the camera among close hits, then the closest on screen
            if best == nil || v.z < best!.2 - 0.002 || (abs(v.z - best!.2) <= 0.002 && d < best!.1) { best = (r.ca, d, v.z) }
        }
        return best?.0
    }

    func clearFocus() {
        renderer.clearFocus()
        editor?.focusLabel = nil
    }

    /// The point under the cursor at the depth of the molecule's center (or the camera target).
    func worldPoint(at p: CGPoint) -> Vec3 {
        let center = shownMolecule.atoms.isEmpty ? renderer.camera.target : renderer.boundingSphere().center
        let proj = renderer.view.projectPoint(SCNVector3(center.x, center.y, center.z))
        let w = renderer.view.unprojectPoint(SCNVector3(p.x, p.y, proj.z))
        return Vec3(Double(w.x), Double(w.y), Double(w.z))
    }
}

/// What a click in the viewport hit, in editing terms.
enum ViewportPick {
    case atom(Int)
    case bond(Int, Int)
    case empty(Vec3)
}

/// STABLE WRAPPER: the main window only ever uses `MoleculeViewport(editor:)`.
struct MoleculeViewport: View {
    @ObservedObject var editor: EditorModel
    /// Width of the view, so the floating pills can go compact instead of overlapping.
    @State private var width: CGFloat = 1200
    @State private var refitToken = 0
    @AppStorage("vibeview.rightSidebar.tab") private var rightSidebarTab = "inspector"
    private var toolCardVisible: Bool { editor.showInspector && rightSidebarTab != "files" }
    private var compact: Bool { width < 1000 }

    var body: some View {
        ZStack {
            MoleculeSceneView(renderer: editor.viewport.renderer)
            HoverTooltipOverlay(renderer: editor.viewport.renderer)
        }
            .background(GeometryReader { g in
                Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in
                    width = w
                    // A side panel opened or closed: frame the structure once the width has settled (the split
                    // view resizes in steps; fitting the first step would frame an in-between width).
                    if editor.refitOnResize {
                        refitToken += 1
                        let token = refitToken
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            guard token == refitToken else { return }
                            editor.refitOnResize = false
                            editor.fitView()
                        }
                    }
                }
            })
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Group {
                            // Gauge and Link live in the inspector's tool card; they float here when the card can't be
                            // seen (inspector hidden, or showing its Files tab).
                            if !toolCardVisible && (editor.tool == .measure || !editor.monitors.isEmpty) { MeasurePanel(editor: editor) }
                            else if !toolCardVisible && editor.tool == .bond { LinkPanel(editor: editor) }
                        }
                        // Tools on the right, above the inspector where their cards show.
                        EditPill(editor: editor, compact: compact).padding(10)
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    if !editor.molecule.atoms.isEmpty { ViewportPill(editor: editor, compact: compact) }
                    if let r = editor.result { CalculationInfoCard(result: r, companions: editor.companionSummary,
                                        companionDetail: editor.companions.map { "\($0.fileName): \($0.used ? "used" : "not used") — \($0.note)" }.joined(separator: "\n")) }
                    if let f = editor.frameIndex, let n = editor.result?.steps.count, n > 1 {
                        Label("Frame \(f + 1) of \(n)", systemImage: "film.stack")
                            .font(.callout.monospacedDigit())
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                    }
                    if let run = editor.liveRun { LiveRunCard(run: run) }
                }
                .padding(10)
            }
            .overlay(alignment: .bottomTrailing) {
                if editor.showLayers { LayersPanel(editor: editor) }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    // What surface is drawn, with a way to clear it even when the Results panel is closed.
                    ForEach(editor.keptOrbitals.filter { k in editor.activeOrbitalIndex.map { editor.keptOrbital(for: $0) != k } ?? true },
                            id: \.surfaceID) { k in
                        ViewportChip(symbol: "circle.lefthalf.filled", tint: k.color.color, text: editor.keptOrbitalTitle(k),
                                     help: "Remove this kept orbital") { editor.removeKeptOrbital(k) }
                    }
                    if let o = editor.shownOrbitalTitle {
                        ViewportChip(symbol: "circle.lefthalf.filled", text: o, help: "Hide the orbital (or run “orbital off”)") {
                            editor.activeOrbitalIndex = nil
                        }
                    } else if let d = editor.densityView {
                        ViewportChip(symbol: "cloud", text: d.title, help: "Hide the density surface") {
                            editor.densityView = nil
                        }
                    }
                    if let f = editor.focusLabel {
                        ViewportChip(symbol: "scope", text: f, help: "Leave focus (or click empty space)") {
                            editor.viewport.clearFocus(); editor.fitView()
                        }
                    }
                }
                .padding(12)
            }
            .overlay {
                if editor.molecule.atoms.isEmpty && editor.result == nil && editor.layers.isEmpty { EmptyCanvasHint(editor: editor) }
            }
    }
}

private struct EmptyCanvasHint: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "atom").font(.system(size: 44, weight: .thin)).foregroundStyle(.tertiary)
            Text("Start a structure").font(.title3.weight(.medium))
            Text("Pick the Sketch tool (⌘3) and click to place atoms, press ⌘K to search fragments,\nor drop a structure file here.")
                .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Sketch Carbon") { editor.payload = .element(6); editor.tool = .build }
                Button("Benzene Ring") { editor.payload = .fragment("benzene"); editor.tool = .build }
            }
            .controlSize(.regular)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// A small card over the 3D view naming something shown (focus, orbital, density) with a close button.
struct ViewportChip: View {
    let symbol: String
    var tint: Color? = nil
    let text: String
    let help: String
    let close: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.caption).foregroundStyle(tint ?? .primary)
            Text(text).font(.callout.monospacedDigit())
            Button(action: close) { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                .buttonStyle(.plain).help(help)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .panelCard(radius: 14)
    }
}

extension EditorModel {
    /// "HOMO−1 (MO 129)" for the orbital being drawn, nil when none is.
    var shownOrbitalTitle: String? {
        guard let mo = activeOrbitalIndex else { return nil }
        let s = orbitalSource(mo)
        return orbitalTitle(mo, beta: s.beta, localized: s.localized)
    }
}
