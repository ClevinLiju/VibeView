// Console commands `focus` and `symmetry` (0.5.2). Linux port of the same commands in
// VibeViewApp/Console/FeatureCommands.swift.
import Foundation
import MolCore
import MolRender
import MolCommand

extension CommandRegistry {
    mutating func registerFocusSymmetryCommands() {
        register(CommandDefinition(name: "focus", aliases: [], usage: "focus <atom> | focus off",
                                   summary: "Zoom to the residue containing an atom, show the residues around it and its polar contacts.") { inv in
            try onWindowEditor(inv) { e in
                guard let a = inv.arguments.first else { throw CommandError("usage: focus <atom> | focus off") }
                if a.lowercased() == "off" { e.viewport.clearFocus(); e.fitView(); return CommandOutput("focus cleared") }
                let i = try inv.atomIndex(a)
                guard let label = e.viewport.focus(atom: i) else { throw CommandError("nothing to focus at atom \(a)") }
                return CommandOutput(label)
            }
        })

        register(CommandDefinition(name: "symmetry", aliases: ["pointgroup"], usage: "symmetry [show [n...] | hide]",
                                   summary: "Point group and its symmetry elements; show draws them all, or adds elements n…; hide clears.") { inv in
            try onWindowEditor(inv) { e in
                guard !e.molecule.atoms.isEmpty else { throw CommandError("no structure") }
                let tol = UserDefaults.standard.object(forKey: SymmetrySection.toleranceKey) as? Double ?? 0.1
                let r = Symmetry.detect(e.molecule, tolerance: tol)
                let list = SymmetryOverlay.listed(r.elements)
                switch inv.arguments.first?.lowercased() {
                case "show":
                    e.showInspector = true
                    if inv.arguments.count > 1 {
                        for w in inv.arguments.dropFirst() {
                            guard let n = Int(w), n >= 1, n <= list.count else { throw CommandError("element 1–\(list.count)") }
                            e.symmetrySelection.insert(list[n - 1].index)
                        }
                    } else { e.symmetrySelection = Set(list.map(\.index)) }
                case "hide": e.symmetrySelection = []
                case nil: break
                default: throw CommandError("usage: symmetry [show [n...] | hide]")
                }
                let lines = ["\(r.schoenflies) (order \(r.order))"] + list.enumerated().map { "\($0.offset + 1)  \($0.element.element.title(principal: r.principalAxis))" }
                return CommandOutput(lines.joined(separator: "\n"), value: .text(r.schoenflies))
            }
        })
    }
}

private func onWindowEditor(_ inv: CommandInvocation, _ body: @MainActor (EditorModel) throws -> CommandOutput) throws -> CommandOutput {
    try MainActor.assumeIsolated {
        guard let ctx = inv.context as? AppCommandContext, let e = ctx.windowEditor else { throw CommandError("this command needs a document window") }
        return try body(e)
    }
}
