import Foundation
import MolCore
import MolIO
import MolRender
import MolAnalysis

/// Keeps one `MoleculeRenderer` in sync with an `EditorModel` and routes viewport clicks to the active tool.
/// (Linux port of VibeViewApp/Bridges/ViewportBridge.swift; explicit observers replace Combine.)
@MainActor
final class ViewportSync {
    let renderer: MoleculeRenderer
    private weak var editor: EditorModel?
    private var shownMolecule = Molecule()
    private var pushingSelection = false
    private var didFit = false
    private var fittedRadius = 1.0
    private var orbitalWork: DispatchWorkItem?

    init(editor: EditorModel) {
        self.editor = editor
        renderer = MoleculeRenderer(molecule: Molecule(), options: editor.renderOptions)
        renderer.isoOpacityScale = editor.surfaceOpacity
        renderer.onSelectionChange = { [weak self] sel in
            guard let self, let ed = self.editor, !self.pushingSelection, ed.selection != sel else { return }
            ed.selection = sel
            if sel.count != 2 { ed.selectedBond = nil }
        }
        renderer.onPick = { [weak self] ev in self?.handlePick(ev) }
        renderer.onBoxSelect = { [weak self] sel, _ in self?.editor?.selection = sel }
        renderer.onSelectionMoved = { [weak self] _, after in
            guard let self, let ed = self.editor, ed.frameIndex == nil, after.count == ed.molecule.atoms.count else { return }
            let n = ed.selection.count
            ed.apply(n == 1 ? "Move Atom" : "Move \(n) Atoms") { $0.positions = after }
        }

        editor.observe([.molecule, .frame, .result]) { [weak self] _ in self?.structureChanged() }
        editor.observe([.selection]) { [weak self] _ in
            guard let self, let ed = self.editor else { return }
            self.pushingSelection = true
            self.renderer.selection = ed.selection.filter { $0 < self.shownMolecule.atoms.count }
            self.pushingSelection = false
        }
        editor.observe([.renderOptions, .measure, .monitors, .modify]) { [weak self] _ in
            guard let self, let ed = self.editor else { return }
            self.applyOptions(ed.renderOptions, picks: ed.frameIndex == nil ? ed.measurePicks : [], monitors: ed.monitors)
        }
        editor.observe([.tool]) { [weak self] _ in self?.toolChanged() }
        editor.observe([.vibration, .result]) { [weak self] _ in self?.refreshVibration() }
        editor.observe([.orbital, .wavefunction]) { [weak self] _ in self?.scheduleOrbitalRefresh() }
        editor.observe([.fileURL]) { [weak self] _ in self?.loadProteinRecords(self?.editor?.fileURL) }
        // A side panel opened or closed: frame the structure again once the view's width has settled (0.5.2).
        editor.observe([.panels]) { [weak self] _ in self?.scheduleRefitAfterResize() }

        toolChanged()
        structureChanged()
    }

    private func toolChanged() {
        guard let t = editor?.tool else { return }
        renderer.autoSelect = (t == .select || t == .rotate || t == .move)
        renderer.dragTool = t == .select ? .lasso : t == .move ? .moveSelection : .rotate
    }

    private func scheduleOrbitalRefresh() {
        orbitalWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.editor?.refreshOrbitalSurface() } }
        orbitalWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }

    private func loadProteinRecords(_ url: URL?) {
        guard let url, ["pdb", "ent", "cif", "mmcif"].contains(url.pathExtension.lowercased()) else {
            if renderer.proteinRecords != nil { renderer.proteinRecords = nil }
            return
        }
        Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return }
            let rec = PDBProteinRecords.parseAny(String(decoding: data, as: UTF8.self))
            await MainActor.run { [weak self] in self?.renderer.proteinRecords = rec }
        }
    }

    // MARK: Sync

    private func structureChanged() {
        guard let ed = editor else { return }
        let f = ed.frameIndex
        let shown = (f.flatMap { i in ed.result?.steps.indices.contains(i) == true ? ed.result?.steps[i] : nil }) ?? ed.molecule
        refreshStructure(shown, browsing: f != nil)
    }

    private func refreshStructure(_ m: Molecule, browsing: Bool) {
        guard let ed = editor else { return }
        let sameTopology = m.atoms.count == shownMolecule.atoms.count && m.bonds == shownMolecule.bonds
            && zip(m.atoms, shownMolecule.atoms).allSatisfy { $0.atomicNumber == $1.atomicNumber && $0.charge == $1.charge && $0.customColor == $1.customColor && $0.label == $1.label }
        if sameTopology && !m.atoms.isEmpty {
            if m.atoms.map(\.position) != shownMolecule.atoms.map(\.position) { renderer.updatePositions(m.positions) }
        } else {
            let fit = !didFit || shownMolecule.atoms.isEmpty
            if !browsing { applyAutoStyle(m) }
            renderer.setMolecule(m, fitCamera: false)
            ed.focusLabel = nil
            let sphere = renderer.boundingSphere()
            // Room to sketch around a tiny structure being built (not around a loaded calculation's molecule).
            let target = m.atoms.count <= 5 && ed.result == nil ? max(sphere.radius, 2.4) : sphere.radius
            if !m.atoms.isEmpty && (fit || sphere.radius > fittedRadius * 1.2) {
                renderer.camera.fit(center: sphere.center, radius: target, animated: didFit)
                didFit = true; fittedRadius = target
            }
        }
        shownMolecule = m
        applyOptions(ed.renderOptions, picks: browsing ? [] : ed.measurePicks, monitors: ed.monitors)
        refreshVibration()
    }

    private func applyOptions(_ o: RenderOptions, picks: [Int], monitors: [Monitor]) {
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
        // Numbered badges on the atoms of a Modify Bond / Angle / Dihedral session.
        o.pickNumbers = editor?.modify != nil ? p : []
        o.atomMask = renderer.options.atomMask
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

    // MARK: Picking -> tools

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
            let clickToFocus = UserDefaults.standard.object(forKey: Self.clickToFocusKey) as? Bool ?? true
            if clickToFocus, ed.renderOptions.style == .cartoon, ev.clickCount == 1, ev.modifiers.intersection([.shift, .command, .option]).isEmpty {
                switch ev.target {
                case .atom(let i): focus(atom: i)
                case .none:
                    // A click on the ribbon between atoms: the residue whose CA is nearest on screen.
                    if let ca = renderer.ribbonResidue(at: ev.location) { focus(atom: ca) } else { clearFocus() }
                default: break
                }
            }
            return
        }
        ViewportInteraction(editor: ed).handle(target, modifiers: ev.modifiers)
    }

    /// Style Auto (0.5.2): cartoon for proteins, the default style for everything else, until the user picks a style.
    private func applyAutoStyle(_ m: Molecule) {
        guard let ed = editor, ed.styleIsAuto, !m.atoms.isEmpty else { return }
        let want: RenderStyle
        if m.atoms.count >= 60, ProteinAnalysis.looksLikeProtein(m) { want = .cartoon }
        else {
            let d = (UserDefaults.standard.string(forKey: ViewKeys.style)).flatMap(RenderStyle.init(rawValue:)) ?? .ballAndStick
            want = d == .cartoon ? .ballAndStick : d
        }
        if ed.renderOptions.style != want { ed.renderOptions.style = want }
    }

    static let clickToFocusKey = "vibeview.view.clickToFocus"

    /// Focus the residue containing atom `i` (see `MoleculeRenderer.focus(onAtom:)`). Returns the label.
    @discardableResult
    func focus(atom i: Int) -> String? {
        guard let f = renderer.focus(onAtom: i) else { return nil }
        // Highlight the focused residue (heavy atoms) with the selection ring.
        // (After the renderer's own click selection, which runs once the pick handler returns.)
        let ring = Set(f.center.filter { renderer.molecule.atoms[$0].atomicNumber != 1 })
        editor?.selection = ring
        MainLoop.idle { [weak self] in
            guard let self, self.renderer.focus == f else { return }
            self.editor?.selection = ring
        }
        editor?.focusLabel = f.summary
        return f.summary
    }

    func clearFocus() {
        renderer.clearFocus()
        editor?.focusLabel = nil
    }

    private var refitGeneration = 0
    /// After a panel toggle: refit once the width differs from the width at the toggle and has settled.
    private func scheduleRefitAfterResize() {
        guard let ed = editor, !ed.molecule.atoms.isEmpty else { return }
        refitGeneration += 1
        let gen = refitGeneration, w0 = renderer.viewSize.width
        var last = w0
        func check(_ tries: Int) {
            MainLoop.after(0.25) { [weak self] in
                guard let self, gen == self.refitGeneration else { return }
                let w = self.renderer.viewSize.width
                if w != last { last = w; if tries > 0 { check(tries - 1) }; return }   // still moving: wait
                if w != w0 && self.renderer.focus == nil { self.editor?.fitView() }
            }
        }
        check(8)
    }

    /// The point under the cursor at the depth of the molecule's center (or the camera target).
    func worldPoint(at p: CGPoint) -> Vec3 {
        let center = shownMolecule.atoms.isEmpty ? renderer.camera.target : renderer.boundingSphere().center
        return renderer.unproject(p, atDepthOf: center)
    }
}

enum ViewportPick {
    case atom(Int)
    case bond(Int, Int)
    case empty(Vec3)
}
