import Foundation
import AppKit
import MolCore
import MolIO
import MolBuild
import MolCommand
import MolRender

// Console commands for SMILES, 2D drawings and layers. They are app commands (they need the window's editor), so
// they live here rather than in MolCommand's standard set. Agents reach the same commands through MCP.

extension CommandRegistry {
    mutating func registerFeatureCommands() {
        register(CommandDefinition(name: "smiles", aliases: [], usage: "smiles ['SMILES' [replace|new|layer]]",
                                   summary: "Print the structure's SMILES, or build a 3D structure from one (quote SMILES with \\ or spaces).") { inv in
            try onEditor(inv) { e in
                guard let smi = inv.arguments.first else {
                    guard !e.molecule.atoms.isEmpty else { throw CommandError("no structure") }
                    let s = SMILES.write(e.molecule)
                    return CommandOutput(s, value: .text(s))
                }
                let target = inv.arguments.dropFirst().first?.lowercased() ?? "replace"
                let m: Molecule
                do { m = try SMILES3D.build(smi) } catch { throw CommandError("not a valid SMILES: \(error)") }
                switch target {
                case "replace": e.replaceMolecule(m, actionName: "Structure from SMILES"); e.fitView()
                case "new": DrawingExport.openInNewWindow(m)
                case "layer": e.addLayer(m, name: smi)
                default: throw CommandError("where to put it: replace, new or layer (got '\(target)')")
                }
                return CommandOutput("built \(m.formula) (\(m.atoms.count) atoms, UFF geometry; run xtb for a real one)")
            }
        })

        register(CommandDefinition(name: "draw", aliases: ["depict"], usage: "draw [flat|edit|tilt | 'SMILES' | file.svg|png|pdf|cdxml|mol ['SMILES'] [numbers] [mono]]",
                                   summary: "Show the 2D drawing panel, or save a 2D skeletal drawing of the structure (or of a SMILES).") { inv in
            try onEditor(inv) { e in
                var args = inv.arguments
                let numbers = args.contains("numbers"); args.removeAll { $0 == "numbers" }
                let mono = args.contains("mono"); args.removeAll { $0 == "mono" }
                guard let file = args.first else { e.showDrawing = true; return CommandOutput("2D panel shown") }
                // draw flat | draw tilt | draw 'SMILES': drive the panel.
                if file.lowercased() == "edit" {
                    e.showDrawing = true
                    e.drawingModel.mode = .edit
                    if !e.molecule.atoms.isEmpty { e.drawingModel.sketch.load(Depictor.depict(e.molecule)) }
                    return CommandOutput("2D editor open\(e.molecule.atoms.isEmpty ? "" : " with the structure")")
                }
                if ["flat", "tilt"].contains(file.lowercased()) {
                    e.showDrawing = true
                    e.drawingModel.mode = file.lowercased() == "tilt" ? .tilt : .flat
                    e.drawingModel.refreshTilt(theme: e.renderOptions.theme)
                    return CommandOutput("2D panel: \(file.lowercased())")
                }
                if !file.contains("."), (try? SMILES.parse(file)) != nil {
                    e.showDrawing = true
                    e.drawingModel.text = file
                    e.drawingModel.preview()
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
                var style = DrawingStyle()
                style.colorByElement = !mono
                do { try DrawingExport.write(StructureDrawing(d, options: .init(atomNumbers: numbers)), depiction: d, style: style, to: url) }
                catch { throw CommandError("could not save the drawing: \(error.localizedDescription)") }
                return CommandOutput("saved \(url.path)", value: .text(url.path))
            }
        })

        register(CommandDefinition(name: "layer", aliases: ["layers"],
                                   usage: "layer [list | add <files...> | snapshot | align [heavy|all] | opacity <n|all|0> <0-1> | show|hide <n> | tint <n> <colour|element> | remove <n|all>]",
                                   summary: "Overlay structures as layers, align them on the structure and report RMSD. Layer 0 is the structure itself.") { inv in
            try onEditor(inv) { e in try layerCommand(e, inv) }
        })

        register(CommandDefinition(name: "focus", aliases: [], usage: "focus <atom> | focus off",
                                   summary: "Zoom to the residue containing an atom, show the residues around it and its polar contacts.") { inv in
            try onEditor(inv) { e in
                guard let a = inv.arguments.first else { throw CommandError("usage: focus <atom> | focus off") }
                if a.lowercased() == "off" { e.viewport.clearFocus(); e.fitView(); return CommandOutput("focus cleared") }
                let i = try inv.atomIndex(a)
                e.viewport.focus(atom: i)
                guard let label = e.focusLabel else { throw CommandError("nothing to focus at atom \(a)") }
                return CommandOutput(label)
            }
        })

        register(CommandDefinition(name: "symmetry", aliases: ["pointgroup"], usage: "symmetry [show [n...] | hide]",
                                   summary: "Point group and its symmetry elements; show draws them all, or adds elements n…; hide clears.") { inv in
            try onEditor(inv) { e in
                guard !e.molecule.atoms.isEmpty else { throw CommandError("no structure") }
                let r = Symmetry.detect(e.molecule, tolerance: UserDefaults.standard.object(forKey: "vibeview.symmetry.tolerance") as? Double ?? 0.1)
                let list = r.elements.enumerated().filter { if case .identity = $0.element { return false }; return true }
                switch inv.arguments.first?.lowercased() {
                case "show":
                    e.showInspector = true
                    if inv.arguments.count > 1 {
                        for w in inv.arguments.dropFirst() {
                            guard let n = Int(w), n >= 1, n <= list.count else { throw CommandError("element 1–\(list.count)") }
                            e.symmetrySelection.insert(list[n - 1].offset)
                        }
                    } else { e.symmetrySelection = Set(list.map(\.offset)) }
                case "hide": e.symmetrySelection = []
                case nil: break
                default: throw CommandError("usage: symmetry [show [n...] | hide]")
                }
                let lines = ["\(r.schoenflies) (order \(r.order))"] + list.enumerated().map { "\($0.offset + 1)  \($0.element.element.title(principal: r.principalAxis))" }
                return CommandOutput(lines.joined(separator: "\n"), value: .text(r.schoenflies))
            }
        })

        register(CommandDefinition(name: "convert", aliases: [], usage: "convert <file> <format|out.ext>",
                                   summary: "Write a structure file in another format (xyz, pdb, mol, sdf, cml, gjf, inp, qcin) next to it, or to the file named.") { inv in
            let args = inv.arguments
            guard args.count == 2 else { throw CommandError("usage: convert <file> <format|out.ext>  e.g. convert opt.log xyz") }
            let src = inv.url(args[0])
            guard FileManager.default.fileExists(atPath: src.path) else { throw CommandError("no such file: \(src.path)") }
            let target = args[1]
            let format: MoleculeFileFormat, dest: URL?
            if let f = FileConversion.format(named: target) {
                format = f; dest = nil
            } else {
                let u = inv.url(target)
                guard let f = FileConversion.format(named: u.pathExtension) else {
                    throw CommandError("can't write “\(target)”: use xyz, pdb, mol, sdf, cml, gjf, inp or qcin")
                }
                format = f; dest = u
            }
            do {
                let out = try FileConversion.convert(src, to: format, destination: dest)
                Task { @MainActor in FolderStore.shared.refresh() }
                return CommandOutput("wrote \(out.url.lastPathComponent): \(out.frameCount) frame\(out.frameCount == 1 ? "" : "s"), \(out.atomCount) atoms",
                                     value: .text(out.url.path))
            } catch { throw CommandError("could not convert \(src.lastPathComponent): \((error as? LocalizedError)?.errorDescription ?? "\(error)")") }
        })

        register(CommandDefinition(name: "rmsd", aliases: [], usage: "rmsd [heavy|all] [file]",
                                   summary: "Align every layer (or one file) on the structure and print the RMSD.") { inv in
            try onEditor(inv) { e in
                var args = inv.arguments
                if let m = args.first.flatMap({ AlignmentAtoms(rawValue: $0.lowercased()) }) { e.layerAlignAtoms = m; args.removeFirst() }
                if let f = args.first {
                    let loaded: LoadedFile
                    do { loaded = try IOBridge.read(url: inv.url(f)) } catch { throw CommandError("could not read \(f): \(error.localizedDescription)") }
                    do {
                        let r = try MoleculeAlignment.align(loaded.molecule, onto: e.displayedMolecule, atoms: e.layerAlignAtoms)
                        let s = String(format: "RMSD %.4f Å over %d %@ (atoms matched by %@)", r.rmsd, r.matchedAtoms,
                                       e.layerAlignAtoms == .heavy ? "heavy atoms" : "atoms", r.method == .order ? "file order" : "bonds")
                        return CommandOutput(s, value: .number(r.rmsd, unit: "Å"))
                    } catch { throw CommandError("\(error)") }
                }
                guard !e.layers.isEmpty else { throw CommandError("no layers; give a file (rmsd other.xyz) or add layers first") }
                e.alignAllLayers()
                return CommandOutput(layerTable(e))
            }
        })
    }
}

/// Run on the main actor with the console's editor.
private func onEditor(_ inv: CommandInvocation, _ body: @MainActor (EditorModel) throws -> CommandOutput) throws -> CommandOutput {
    try MainActor.assumeIsolated {
        guard let ctx = inv.context as? AppCommandContext, let e = ctx.editorRef else { throw CommandError("this command needs a document window") }
        return try body(e)
    }
}

@MainActor private func layerTable(_ e: EditorModel) -> String {
    var lines = [String(format: "0  structure%@  opacity %.2f", e.molecule.title.isEmpty ? "" : " (\(e.molecule.title))", e.referenceOpacity)]
    for (k, l) in e.layers.enumerated() {
        var s = String(format: "%d  %@  opacity %.2f%@", k + 1, l.name, l.opacity, l.visible ? "" : "  hidden")
        if let f = l.fit { s += "  RMSD " + EditorModel.fitSummary(f) } else if let p = l.problem { s += "  (\(p))" }
        lines.append(s)
    }
    return lines.joined(separator: "\n")
}

@MainActor private func layerCommand(_ e: EditorModel, _ inv: CommandInvocation) throws -> CommandOutput {
    let args = inv.arguments
    let sub = args.first?.lowercased() ?? "list"
    func index(_ s: String) throws -> Int {
        guard let n = Int(s), n >= 1, n <= e.layers.count else { throw CommandError("no layer \(s) (1–\(e.layers.count))") }
        return n - 1
    }
    func targets(_ s: String) throws -> [Int] { s == "all" ? Array(e.layers.indices) : [try index(s)] }
    switch sub {
    case "list", "ls":
        e.showLayers = true
        return CommandOutput(layerTable(e))
    case "add":
        guard args.count > 1 else { throw CommandError("usage: layer add <files...>") }
        var urls: [URL] = []
        for a in args.dropFirst() {
            let m = CommandPaths.expand(a, cwd: inv.context.currentDirectory)
            if m.isEmpty { throw CommandError("no files match '\(a)'") }
            urls += m
        }
        let before = e.layers.count
        do { try e.addLayers(from: urls) } catch { throw CommandError(error.localizedDescription) }
        return CommandOutput("added \(e.layers.count - before) layer(s)")
    case "snapshot":
        e.addSnapshotLayer()
        return CommandOutput("added \(e.layers.last?.name ?? "snapshot")")
    case "align":
        if args.count > 1 {
            guard let m = AlignmentAtoms(rawValue: args[1].lowercased()) else { throw CommandError("align on heavy or all") }
            e.layerAlignAtoms = m
        }
        guard !e.layers.isEmpty else { throw CommandError("no layers to align") }
        e.alignAllLayers()
        return CommandOutput(layerTable(e))
    case "opacity":
        guard args.count == 3, let v = Double(args[2]), (0...1).contains(v) else { throw CommandError("usage: layer opacity <n|all|0> <0-1>") }
        if args[1] == "0" { e.referenceOpacity = max(0.05, v) } else { for i in try targets(args[1]) { e.layers[i].opacity = max(0.05, v) } }
        return .empty
    case "show", "hide":
        guard args.count == 2 else { throw CommandError("usage: layer \(sub) <n|all>") }
        for i in try targets(args[1]) { e.layers[i].visible = sub == "show" }
        return .empty
    case "tint":
        guard args.count == 3 else { throw CommandError("usage: layer tint <n|all> <colour|element>") }
        let tint: RGBA?
        if args[2].lowercased() == "element" { tint = nil }
        else if let c = CommandColor.parse(args[2]) { tint = RGBA(c.r, c.g, c.b) }
        else { throw CommandError("unknown colour '\(args[2])'") }
        for i in try targets(args[1]) { e.layers[i].tint = tint }
        return .empty
    case "remove", "rm":
        guard args.count == 2 else { throw CommandError("usage: layer remove <n|all>") }
        if args[1] == "all" { e.clearLayers() } else { e.removeLayer(e.layers[try index(args[1])].id) }
        return CommandOutput("\(e.layers.count) layer(s) left")
    default:
        throw CommandError("unknown layer command '\(sub)'. Try: list, add, snapshot, align, opacity, show, hide, tint, remove")
    }
}
