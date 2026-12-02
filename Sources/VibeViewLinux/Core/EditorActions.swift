import Foundation
import MolCore
import MolIO
import MolBuild
import MolRender
import MolAnalysis
import MolCompute
import MolCommand
import CGtk

// Editing, view and calculation actions shared by menus, the toolbar, the command palette and the console.
// Linux port of VibeViewApp/Interaction/{ViewportInteraction,ViewActions}.swift and Shell/QuickActions.swift.

/// Maps viewport picks to editing actions according to the active tool.
@MainActor
struct ViewportInteraction {
    let editor: EditorModel

    func handle(_ pick: ViewportPick, modifiers: PointerModifiers) {
        switch editor.tool {
        case .rotate: break
        case .select, .move: select(pick, extend: modifiers.contains(.shift) || modifiers.contains(.command))
        case .build: build(pick, grow: modifiers.contains(.option))
        case .bond: link(pick, delete: modifiers.contains(.option))
        case .measure: measure(pick)
        }
    }

    private func select(_ pick: ViewportPick, extend: Bool) {
        switch pick {
        case .atom(let i):
            editor.selectedBond = nil
            if extend {
                if editor.selection.contains(i) { editor.selection.remove(i) } else { editor.selection.insert(i) }
            } else { editor.selection = [i] }
        case .bond(let a, let b):
            if let bond = editor.displayedMolecule.bond(between: a, and: b) {
                editor.selectedBond = bond
                editor.selection = [a, b]
            }
        case .empty:
            if !extend { editor.selection = []; editor.selectedBond = nil }
        }
    }

    private func build(_ pick: ViewportPick, grow: Bool) {
        let m = editor.molecule
        let payload = editor.payload
        let item: BuildItem
        switch payload { case .element(let z): item = .element(z); case .fragment(let id): item = .fragment(id); case .group(let id): item = .group(id) }
        switch pick {
        case .empty(let p):
            run("Add \(payloadName)") { try Builder.click(item, on: .empty(p), in: $0) }
        case .atom(let i):
            guard m.atoms.indices.contains(i) else { return }
            if grow && !BuildOps.isHydrogen(m, i) {
                editor.apply("Grow") { mol in if let r = BuildOps.grow(payload, from: i, in: mol) { mol = r } }
                return
            }
            let action = BuildOps.isHydrogen(m, i) ? "Attach \(payloadName)" : "Replace with \(payloadName)"
            run(action) { try Builder.click(item, on: .atom(i), in: $0) }
        case .bond(let a, let b):
            guard let bond = m.bond(between: a, and: b) else { return }
            let next: BondOrder
            switch bond.order { case .single: next = .double; case .double: next = .triple; default: next = .single }
            editor.apply("Change Bond Order") { mol in BuildOps.setBondOrder(&mol, a, b, next) }
            editor.selectedBond = editor.molecule.bond(between: a, and: b)
        }
    }

    private var payloadName: String { BuildOps.payloadName(editor.payload) }

    private func run(_ action: String, _ body: (Molecule) throws -> Molecule) {
        do {
            let r = try body(editor.molecule)
            editor.apply(action) { $0 = r }
            editor.statusMessage = ""
        } catch {
            editor.statusMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            Beep.play()
        }
    }

    private func measure(_ pick: ViewportPick) {
        guard case .atom(let i) = pick else { return }
        if editor.modify != nil { editor.modifyPick(i); return }
        let need = editor.measureMode.atomCount
        if editor.measurePicks.count >= need { editor.measurePicks = [] }
        if editor.measurePicks.contains(i) { return }
        editor.measurePicks.append(i)
        if editor.measurePicks.count == need { editor.addMonitor(for: editor.measurePicks) }
    }

    private func link(_ pick: ViewportPick, delete: Bool) {
        switch pick {
        case .empty:
            editor.bondPick = nil
        case .bond(let a, let b):
            editor.bondPick = nil
            if delete { run("Delete Bond") { try Editing.disconnect($0, a, b) } }
            else { let o = editor.bondOrder; run("Set Bond Order") { try Editing.connect($0, a, b, order: o) } }
        case .atom(let i):
            guard let first = editor.bondPick else { editor.bondPick = i; editor.statusMessage = "Now click the atom to bond to"; return }
            editor.bondPick = nil
            if first == i { return }
            if delete { run("Delete Bond") { try Editing.disconnect($0, first, i) } }
            else { let o = editor.bondOrder; run("Add Bond") { try Editing.connect($0, first, i, order: o) } }
        }
    }
}

/// Audible feedback for refused edits (GTK's error bell).
@MainActor enum Beep {
    static var widget: Ptr?
    static func play() { if let w = widget { gtk_widget_error_bell(cast(w)) } }
}

extension EditorModel {
    var renderer: MoleculeRenderer { viewport.renderer }

    func addMonitor(for picks: [Int]) {
        let m: Monitor
        switch picks.count {
        case 2: m = .distance(picks[0], picks[1])
        case 3: m = .angle(picks[0], picks[1], picks[2])
        case 4: m = .dihedral(picks[0], picks[1], picks[2], picks[3])
        default: return
        }
        if !monitors.contains(m) { monitors.append(m) }
    }

    func deleteSelection() {
        let sel = selection
        guard !sel.isEmpty else { return }
        apply("Delete") { BuildOps.deleteAtoms(&$0, sel) }
        selection = []; selectedBond = nil
    }
    func selectAll() { selection = Set(molecule.atoms.indices) }
    func invertSelection() { selection = Set(molecule.atoms.indices).subtracting(selection) }
    func addHydrogens() {
        let sel = selection.isEmpty ? nil : selection
        apply("Add Hydrogens") { BuildOps.addHydrogens(&$0, atoms: sel) }
    }
    func removeHydrogens() {
        let sel = selection.isEmpty ? nil : selection
        apply("Remove Hydrogens") { BuildOps.removeHydrogens(&$0, atoms: sel) }
        selection = []
    }
    func centerAtOrigin() {
        apply("Center at Origin") { m in let c = m.centroid; for i in m.atoms.indices { m.atoms[i].position -= c } }
    }
    func rebuildBonds() {
        apply("Rebuild Bonds") { m in m.bonds = []; m.perceiveBonds(); m.perceiveBondOrders() }
    }
    /// Force-field clean-up of the whole structure (MolBuild Cleanup, 200 steps; Windows build.cleanUp, Ctrl+Shift+K).
    /// Undoable; the selection is kept. Large structures relax off the main thread behind a busy message.
    func cleanUpGeometry() {
        guard molecule.atoms.count > 1, frameIndex == nil, busyMessage == nil else { return }
        let start = molecule
        func finish(_ r: Molecule) {
            guard r.atoms.count == start.atoms.count else { return }
            apply("Clean Up Geometry") { m in for i in m.atoms.indices { m.atoms[i].position = r.atoms[i].position } }
            statusMessage = "Geometry cleaned up"
        }
        if start.atoms.count <= 150 { finish(Cleanup.minimize(start, maxSteps: 200).molecule); return }
        busyMessage = "Cleaning up the geometry\u{2026}"
        Task { @MainActor in
            let r = await Task.detached(priority: .userInitiated) { Cleanup.minimize(start, maxSteps: 200).molecule }.value
            self.busyMessage = nil
            guard self.molecule == start else { self.statusMessage = "Clean-up finished, but the structure changed meanwhile \u{2014} result discarded"; return }
            finish(r)
        }
    }
    func invertStructure() { apply("Invert") { BuildOps.invert(&$0) } }
    func mirrorStructure() { apply("Mirror") { BuildOps.mirror(&$0) } }

    // MARK: View

    func setStyle(_ s: RenderStyle) {
        styleIsAuto = false
        renderOptions.style = s
        // Cartoon only suits proteins, so it isn't remembered as the default for new windows.
        if s != .cartoon { UserDefaults.standard.set(s.rawValue, forKey: ViewKeys.style) }
    }
    func setLabels(_ l: LabelMode) { renderOptions.labelMode = l }
    func setMaterial(_ m: MaterialPreset) {
        renderOptions.material = m
        UserDefaults.standard.set(m.rawValue, forKey: ViewKeys.material)
    }
    func toggleHydrogens() { renderOptions.showHydrogens.toggle() }
    func toggleProjection() { renderOptions.projection = renderOptions.projection == .perspective ? .orthographic : .perspective }
    func toggleAmbientOcclusion() {
        renderOptions.ambientOcclusion.toggle()
        UserDefaults.standard.set(renderOptions.ambientOcclusion, forKey: ViewKeys.ambientOcclusion)
    }
    func toggleDepthCue() {
        renderOptions.depthCueing.toggle()
        UserDefaults.standard.set(renderOptions.depthCueing, forKey: ViewKeys.depthCue)
    }
    func toggleChargeColors() {
        if case .charge = renderOptions.colorScheme { renderOptions.colorScheme = .element } else { renderOptions.colorScheme = .charge(range: nil) }
    }
    func fitView() { renderer.fitToView(animated: true) }
    func standardView(_ v: StandardView) { renderer.camera.setStandardView(v, animated: true) }

    // MARK: xtb

    /// Fast semi-empirical optimization (GFN2-xTB); explains how to install xtb when it is missing.
    func optimizeWithXTB() {
        guard !molecule.atoms.isEmpty, busyMessage == nil else { return }
        guard let exe = XTBAvailability.executable else {
            Dialogs.alert(window: actionsWindow, "xtb is not installed", detail: XTBAvailability.installHint,
                          buttons: ["OK", "Copy Install Command"]) { i in
                if i == 1, let w = self.actionsWindow { Clipboard.setText(w, XTBAvailability.condaCommand) }
            }
            return
        }
        GeometryPreflightPrompt.confirm(molecule, program: "xtb", window: actionsWindow) { [weak self] go in
            guard go, let self else { return }
            let start = self.molecule
            self.busyMessage = "Optimizing with GFN2-xTB…"
            let threads = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
            Task { @MainActor in
                defer { self.busyMessage = nil }
                do {
                    let r = try await XTBRunner(executable: exe).run(start, task: .optimize, method: MolCompute.XTBMethod.gfn2, threads: threads)
                    guard self.molecule == start else { self.statusMessage = "xtb finished, but the structure changed meanwhile — result discarded"; return }
                    var m = start
                    if r.molecule.atoms.count == m.atoms.count {
                        for i in m.atoms.indices { m.atoms[i].position = r.molecule.atoms[i].position }
                    }
                    self.replaceMolecule(m, actionName: "Optimize with xtb")
                    self.statusMessage = String(format: "xtb: E = %.6f Eh", r.energy) + (r.homoLumoGap.map { String(format: ", gap %.2f eV", $0) } ?? "")
                } catch {
                    self.statusMessage = "xtb failed: \(error.localizedDescription)"
                }
            }
        }
    }

    /// The GTK window of this editor (for dialogs).
    var actionsWindow: Ptr? { (actions as? MainWindow)?.window }
}

enum XTBAvailability {
    static var executable: URL? { ProgramLocator.locate(.xtb) ?? XTBRunner.locate() }
    static var helpText: String {
        executable == nil ? "Optimize with GFN2-xTB — xtb was not found: install it with “sudo apt install xtb” or “\(condaCommand)”"
                          : "Optimize the structure with GFN2-xTB (Ctrl+Alt+K)"
    }
    static let condaCommand = "conda install -c conda-forge xtb"
    static let installHint = "VibeView optimizes geometries with the free xtb program (GFN2-xTB). Install it with “sudo apt install xtb” (Ubuntu), or “\(condaCommand)”, then restart VibeView or set its location in Preferences ▸ Programs."
}

/// Asks before a job runs on a structure with an isolated atom, an over-stretched bond or several fragments.
@MainActor
enum GeometryPreflightPrompt {
    static func confirm(_ molecule: Molecule, program: String, window: Ptr?, _ done: @escaping (Bool) -> Void) {
        guard let text = GeometryPreflight.confirmationText(GeometryPreflight.check(molecule)) else { done(true); return }
        Dialogs.alert(window: window, "Check the structure before running \(program)",
                      detail: text + "\n\nSuch geometries often make the SCF fail to converge.",
                      buttons: ["Cancel", "Run Anyway"], cancel: 0, defaultButton: 1) { i in done(i == 1) }
    }
}

/// Console `delete` command: `delete` removes the selection, `delete SPEC` the given atoms (undoable).
extension CommandRegistry {
    static func app() -> CommandRegistry {
        var r = CommandRegistry.standard
        if r.lookup("delete") == nil {
            r.register(CommandDefinition(name: "delete", aliases: ["del"], usage: "delete [atoms]",
                                         summary: "Delete atoms (default: the selection). Undo with “undo”.") { inv in
                let targets = inv.arguments.isEmpty ? inv.context.selection : try inv.atoms(inv.arguments)
                guard !targets.isEmpty else { throw CommandError("nothing selected; give atoms, e.g. delete H or delete 3-5") }
                var m = inv.context.molecule
                let n = m.atoms.count
                BuildOps.deleteAtoms(&m, targets)
                inv.context.selection = []
                inv.context.setMolecule(m, actionName: "Delete Atoms")
                return CommandOutput("deleted \(n - m.atoms.count) atom\(n - m.atoms.count == 1 ? "" : "s")")
            })
        }
        r.registerFocusSymmetryCommands()
        return r
    }
}
