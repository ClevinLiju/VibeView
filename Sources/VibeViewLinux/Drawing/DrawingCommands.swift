// Wiring of the 2D panel into the window: the panel beside the 3D view, menu actions, command palette entries, the
// console commands `smiles` and `draw` (VibeViewApp/Console/FeatureCommands.swift) and the UI test hook.
import Foundation
import CGtk
import MolCore
import MolBuild
import MolCommand

// MARK: - Window

extension MainWindow {
    private static var drawingPanels: [ObjectIdentifier: DrawingPanel] = [:]

    /// The window's 2D panel (created the first time it is shown).
    var drawingPanel: DrawingPanel? { Self.drawingPanels[ObjectIdentifier(self)] }

    /// Show, create or hide the 2D panel to match `editor.showDrawing`.
    func syncDrawingPanel() {
        let show = editor.showDrawing
        if show && drawingPanel == nil {
            let p = DrawingPanel(editor: editor)
            Self.drawingPanels[ObjectIdentifier(self)] = p
            Gtk.append(drawingHolder, p.root)
        }
        let changed = W(drawingHolder).isVisible != show
        W(drawingHolder).visible(show)
        drawingPanel?.isShown = show
        // The 3D view changed width: frame the structure again once the layout settles (macOS refitOnResize).
        if changed && !editor.molecule.atoms.isEmpty { MainLoop.after(0.15) { [weak self] in self?.editor.fitView() } }
    }

    func installDrawingActions(_ a: ActionSet) {
        let e = editor
        a.toggle("show-drawing", get: { e.showDrawing }) { on in e.showDrawing = on }
        a.add("draw-edit") { [weak self] in self?.openSketchEditor(loadStructure: true) }
        a.add("smiles-entry") { [weak self] in self?.focusSMILESEntry() }
    }

    /// 2D panel ▸ Edit, starting from the 3D structure when there is one (`draw edit`).
    func openSketchEditor(loadStructure: Bool) {
        editor.showDrawing = true
        syncDrawingPanel()
        editor.drawingModel.mode = .edit
        if loadStructure && !editor.molecule.atoms.isEmpty { editor.drawingModel.sketch.load(Depictor.depict(editor.molecule)) }
    }

    /// 2D panel ▸ Flat with the SMILES field focused (type a SMILES, Enter to draw, Build 3D).
    func focusSMILESEntry() {
        editor.showDrawing = true
        syncDrawingPanel()
        editor.drawingModel.mode = .flat
        drawingPanel?.focusEntry()
    }
}

extension DrawingPanel {
    func focusEntry() {
        MainLoop.idle { [weak self] in
            guard let self else { return }
            if let e = self.entryWidget { W(e).grabFocus(); gtk_editable_select_region(cast(e), 0, -1) }
        }
    }

    // MARK: Palette

    static func paletteCommands(window w: MainWindow) -> [PaletteCommand] {
        let e = w.editor
        return [
            PaletteCommand(id: "action.drawing", title: e.showDrawing ? "Hide 2D Drawing" : "Show 2D Drawing & SMILES", icon: "applications-graphics-symbolic",
                           category: "View", keywords: ["2d", "depiction", "chemdraw", "skeletal", "smiles", "cdxml", "svg"],
                           shortcut: AppMenus.label(for: "win.show-drawing")) { e.showDrawing.toggle() },
            PaletteCommand(id: "action.sketch2d", title: "Edit in 2D Editor", icon: "document-edit-symbolic", category: "Structure",
                           keywords: ["2d", "sketch", "draw", "chemdraw", "editor", "render 3d"]) { w.openSketchEditor(loadStructure: true) },
            PaletteCommand(id: "action.smiles3d", title: "Structure from SMILES…", icon: "view-3d-symbolic", category: "Structure",
                           keywords: ["smiles", "build", "3d", "tilt", "uff"]) { w.focusSMILESEntry() },
            PaletteCommand(id: "action.tilt3d", title: "2D Drawing: Tilt 3D", icon: "object-rotate-right-symbolic", category: "View",
                           keywords: ["2d", "tilt", "sticks", "rock"]) { e.showDrawing = true; w.syncDrawingPanel(); e.drawingModel.mode = .tilt },
        ]
    }

    // MARK: UI test hook

    /// `VIBEVIEW_UITEST=draw2d:<step>`: show | hide | flat | edit | tilt | smiles=<SMILES> | build | render | demo
    /// (sketch a structure with the tools) | tool=<ring6|benzene|chain|N|...> | click=x;y | drag=x;y;x;y (model units)
    /// | rock | export=<file> | cmd=<console command> | dump.
    static func uiTest(_ w: MainWindow, _ arg: String) {
        let e = w.editor
        let m = e.drawingModel
        let (name, value) = arg.firstIndex(of: "=").map { (String(arg[..<$0]), String(arg[arg.index(after: $0)...])) } ?? (arg, "")
        func nums() -> [Double] { value.split(separator: ";").compactMap { Double($0) } }
        switch name {
        case "show": e.showDrawing = true; w.syncDrawingPanel()
        case "hide": e.showDrawing = false
        case "flat", "edit", "tilt":
            e.showDrawing = true; w.syncDrawingPanel()
            m.mode = DrawingPanelModel.Mode(rawValue: name)!
        case "smiles": e.showDrawing = true; w.syncDrawingPanel(); m.setTyped(value)
        case "build": w.drawingPanel?.build(m.isTyped ? .replace : .newWindow, smiles: m.text)
        case "render": w.drawingPanel?.renderSketch(.replace)
        case "tool":
            let tools: [String: Sketch2D.Tool] = ["draw": .draw, "chain": .chain, "double": .bond(.double), "triple": .bond(.triple),
                                                  "benzene": .ring(6, aromatic: true), "ring6": .ring(6, aromatic: false), "ring5": .ring(5, aromatic: false),
                                                  "plus": .charge(1), "minus": .charge(-1), "erase": .erase]
            if let t = tools[value] { m.sketch.tool = t }
            else if let z = Elements.atomicNumber(symbol: value) { m.sketch.tool = .element(z) }
        case "click": let v = nums(); if v.count == 2 { m.sketch.click(at: Vec2(v[0], v[1])) }
        case "drag": let v = nums(); if v.count == 4 { m.sketch.drag(from: Vec2(v[0], v[1]), to: Vec2(v[2], v[3])) }
        case "demo":
            // Paracetamol-like sketch: benzene ring, an N-acetyl chain and an OH, drawn with the tools.
            var s = Sketch2D()
            s.tool = .ring(6, aromatic: true); s.click(at: .zero)
            let top = s.points.indices.max { s.points[$0].y < s.points[$1].y }!
            let bottom = s.points.indices.min { s.points[$0].y < s.points[$1].y }!
            func grow(_ a: Int) -> Int { s.tool = .draw; s.click(at: s.points[a]); return s.molecule.atoms.count - 1 }
            func set(_ a: Int, _ z: Int) { s.tool = .element(z); s.click(at: s.points[a]) }
            let n = grow(top); set(n, 7)
            let c = grow(n)
            _ = grow(c)
            let o = grow(c); set(o, 8)
            s.tool = .bond(.double); s.click(at: (s.points[c] + s.points[o]) / 2)
            let oh = grow(bottom); set(oh, 8)
            s.tool = .draw
            m.sketch = s
        case "hover":
            let v = nums(); if v.count == 2 { m.sketch.hover = m.sketch.hitTest(Vec2(v[0], v[1])) }
        case "rock": w.drawingPanel?.tiltView?.toggleWobble()
        case "export": w.drawingPanel?.export(to: URL(fileURLWithPath: value))
        case "cmd":
            let ex = CommandExecutor(context: AppCommandContext(editor: e), registry: .app())
            for r in ex.execute(value) { for msg in r.messages { print("UITEST draw2d cmd: \(msg.text)") } }
        case "dump":
            print("UITEST draw2d: mode=\(m.mode.rawValue) text=\(m.text) status=\(m.status) drawing=\(m.drawing != nil) "
                  + "pressed=\(w.drawingPanel?.pressedModes ?? []) sketch=\(m.sketch.smiles ?? "-") molecule=\(e.molecule.formula) atoms=\(e.molecule.atoms.count)")
        default: FileHandle.standardError.write(Data("UITEST draw2d: unknown step \(arg)\n".utf8))
        }
    }
}

// MARK: - Console commands

extension CommandRegistry {
    /// `smiles` and `draw` (as on macOS, FeatureCommands.swift).
    mutating func registerDrawingCommands() {
        register(CommandDefinition(name: "smiles", aliases: [], usage: "smiles ['SMILES' [replace|new|layer]]",
                                   summary: "Print the structure's SMILES, or build a 3D structure from one (quote SMILES with \\ or spaces).") { inv in
            try onDrawingEditor(inv) { e in
                guard let smi = inv.arguments.first else {
                    guard !e.molecule.atoms.isEmpty else { throw CommandError("no structure") }
                    let s = SMILES.write(e.molecule)
                    return CommandOutput(s, value: .text(s))
                }
                let target = inv.arguments.dropFirst().first?.lowercased() ?? "replace"
                guard ["replace", "new", "layer"].contains(target) else { throw CommandError("where to put it: replace, new or layer (got '\(target)')") }
                let m: Molecule
                do { m = try SMILES3D.build(smi) } catch { throw CommandError("not a valid SMILES: \(error)") }
                DrawingPanel.place(m, target == "new" ? .newWindow : target == "layer" ? .layer : .replace, editor: e)
                return CommandOutput("built \(m.formula) (\(m.atoms.count) atoms, UFF geometry; run xtb for a real one)")
            }
        })

        register(CommandDefinition(name: "draw", aliases: ["depict"], usage: "draw [flat|edit|tilt | 'SMILES' | file.svg|png|pdf|cdxml|mol ['SMILES'] [numbers] [mono]]",
                                   summary: "Show the 2D drawing panel, or save a 2D skeletal drawing of the structure (or of a SMILES).") { inv in
            try onDrawingEditor(inv) { e in
                var args = inv.arguments
                let numbers = args.contains("numbers"); args.removeAll { $0 == "numbers" }
                let mono = args.contains("mono"); args.removeAll { $0 == "mono" }
                let window = MainWindow.windows.first { $0.editor === e }
                guard let file = args.first else { e.showDrawing = true; return CommandOutput("2D panel shown") }
                // draw edit | draw flat | draw tilt | draw 'SMILES': drive the panel.
                if file.lowercased() == "edit" {
                    if let window { window.openSketchEditor(loadStructure: true) }
                    else { e.showDrawing = true; e.drawingModel.mode = .edit }
                    return CommandOutput("2D editor open\(e.molecule.atoms.isEmpty ? "" : " with the structure")")
                }
                if ["flat", "tilt"].contains(file.lowercased()) {
                    e.showDrawing = true
                    window?.syncDrawingPanel()
                    e.drawingModel.mode = file.lowercased() == "tilt" ? .tilt : .flat
                    return CommandOutput("2D panel: \(file.lowercased())")
                }
                if !file.contains("."), (try? SMILES.parse(file)) != nil {
                    e.showDrawing = true
                    window?.syncDrawingPanel()
                    e.drawingModel.setTyped(file)
                    return CommandOutput("drawing \(file) (Build 3D to use it)")
                }
                let url = inv.url(file)
                let d: Depiction
                if args.count > 1 {
                    do { d = try Depictor.depict(smiles: args[1]) } catch { throw CommandError("not a valid SMILES: \(error)") }
                } else {
                    guard !e.molecule.atoms.isEmpty else { throw CommandError("no structure to draw") }
                    d = Depictor.depict(e.molecule)
                }
                var style = Drawing2DStyle()
                style.colorByElement = !mono
                do { try Drawing2DExport.write(StructureDrawing(d, options: .init(atomNumbers: numbers)), depiction: d, style: style, to: url) }
                catch let err as CommandError { throw err }
                catch { throw CommandError("could not save the drawing: \(error.localizedDescription)") }
                return CommandOutput("saved \(url.path)", value: .text(url.path))
            }
        })
    }
}

/// Run on the main actor with the console's editor.
private func onDrawingEditor(_ inv: CommandInvocation, _ body: @MainActor (EditorModel) throws -> CommandOutput) throws -> CommandOutput {
    try MainActor.assumeIsolated {
        guard let ctx = inv.context as? AppCommandContext, let e = ctx.editorRef else { throw CommandError("this command needs a document window") }
        return try body(e)
    }
}
