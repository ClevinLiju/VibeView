// Console commands `layer` and `rmsd` (Linux port of the layer part of VibeViewApp/Console/FeatureCommands.swift).
import Foundation
import MolCore
import MolCommand
import MolRender

extension CommandRegistry {
    mutating func registerLayerCommands() {
        register(CommandDefinition(name: "layer", aliases: ["layers"],
                                   usage: "layer [list | add <files...> | snapshot | align [heavy|all] | opacity <n|all|0> <0-1> | show|hide <n> | tint <n> <colour|element> | remove <n|all>]",
                                   summary: "Overlay structures as layers, align them on the structure and report RMSD. Layer 0 is the structure itself.") { inv in
            try onLayerEditor(inv) { e in try layerCommand(e, inv) }
        })

        register(CommandDefinition(name: "rmsd", aliases: [], usage: "rmsd [heavy|all] [file]",
                                   summary: "Align every layer (or one file) on the structure and print the RMSD.") { inv in
            try onLayerEditor(inv) { e in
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
                return CommandOutput(layerSummaryTable(e))
            }
        })
    }
}

/// Run on the main actor with the console's editor.
private func onLayerEditor(_ inv: CommandInvocation, _ body: @MainActor (EditorModel) throws -> CommandOutput) throws -> CommandOutput {
    try MainActor.assumeIsolated {
        guard let ctx = inv.context as? AppCommandContext, let e = ctx.editorRef else { throw CommandError("this command needs a document window") }
        return try body(e)
    }
}

@MainActor func layerSummaryTable(_ e: EditorModel) -> String {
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
        return CommandOutput(layerSummaryTable(e))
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
        return CommandOutput(layerSummaryTable(e))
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

/// UI test hook `layercmd:<command>` ("+" for spaces, e.g. layercmd:layer+add+/tmp/b.xyz, layercmd:rmsd+all):
/// runs a console command on the window's editor and prints its output to stderr.
@MainActor enum LayerTestHook {
    static func run(_ editor: EditorModel, _ arg: String) {
        let line = arg.replacingOccurrences(of: "+", with: " ")
        let ex = CommandExecutor(context: AppCommandContext(editor: editor), registry: .app())
        for r in ex.execute(line) {
            for m in r.messages { FileHandle.standardError.write(Data("UITEST layercmd \(line): \(m.text)\n".utf8)) }
        }
        FileHandle.standardError.write(Data("UITEST layers now:\n\(layerSummaryTable(editor))\n".utf8))
    }
}
