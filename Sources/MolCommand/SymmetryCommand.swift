import Foundation
import MolCore

// `symmetry [show [n...] | hide] [tol=<Å>]` (macOS FeatureCommands.swift `symmetry`): prints the point group and its
// numbered symmetry elements; `show` draws them all (or adds elements n…) in the 3D view, `hide` clears them.

/// What the `symmetry` command asks the view to draw.
public enum SymmetryDisplayRequest: Sendable, Equatable {
    /// Print only (no change to the view).
    case none
    case showAll
    /// 1-based element numbers (as printed) to add to the shown set.
    case show([Int])
    case hide
}

public extension CommandContext {
    func showSymmetry(_ request: SymmetryDisplayRequest, tolerance: Double) {}
}

extension CommandRegistry {
    static let symmetryCommand = CommandDefinition(
        name: "symmetry", aliases: ["pointgroup"], usage: "symmetry [show [n...] | hide] [tol=<Å>]",
        summary: "Point group and its symmetry elements; show draws them all, or adds elements n…; hide clears."
    ) { inv in
        let m = inv.context.molecule
        guard !m.atoms.isEmpty else { throw CommandError("no structure") }
        var tol = 0.1
        var words: [String] = []
        for a in inv.arguments {
            let l = a.lowercased()
            if l.hasPrefix("tol=") || l.hasPrefix("tolerance=") {
                guard let v = Double(l.split(separator: "=", maxSplits: 1)[1]), v > 0, v.isFinite else { throw CommandError("tolerance must be a positive number (Å)") }
                tol = v
            } else { words.append(l) }
        }
        guard m.atoms.count <= 2000 else { throw CommandError("too many atoms for symmetry detection (\(m.atoms.count))") }
        let d = Symmetry.displayElements(m, tolerance: tol)
        let request: SymmetryDisplayRequest
        switch words.first {
        case nil: request = .none
        case "show":
            if words.count > 1 {
                var ns: [Int] = []
                for w in words.dropFirst() {
                    guard let n = Int(w), n >= 1, n <= d.elements.count else {
                        throw CommandError(d.elements.isEmpty ? "\(d.pointGroup) has no symmetry elements to show" : "element 1–\(d.elements.count)")
                    }
                    ns.append(n)
                }
                request = .show(ns)
            } else { request = .showAll }
        case "hide": request = .hide
        default: throw CommandError("usage: symmetry [show [n...] | hide] [tol=<Å>]")
        }
        if request != .none { inv.context.showSymmetry(request, tolerance: tol) }
        let lines = ["\(d.pointGroup) (order \(d.order))"] + d.elements.enumerated().map { "\($0.offset + 1)  \($0.element.title)" }
        return CommandOutput(lines.map { CommandMessage(.info, $0) }, value: .text(d.pointGroup))
    }
}
