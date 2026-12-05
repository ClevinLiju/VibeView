import Foundation
import MolCore

// `nmr [H|C|N|F|P|Si] [labels|off]` (macOS 8e4b2b9 FeatureCommands.swift): the chemical shifts from the computed
// shieldings (reference chosen for the level of theory, equivalent atoms averaged); `nmr labels` writes δ on the atoms,
// `nmr off` removes them. Contexts that know the calculation result adopt `NMRCommandHost`.

public protocol NMRCommandHost: AnyObject {
    /// `element`: atomic number to list (nil = every nucleus); `labels`: true shows δ labels, false hides them,
    /// nil leaves them. Opens the NMR tab. Returns the console text.
    func showNMR(element: Int?, labels: Bool?) throws -> String
}

extension CommandRegistry {
    static let nmrCommand = CommandDefinition(
        name: "nmr", aliases: [], usage: "nmr [H|C|N|F|P|Si] [labels|off]",
        summary: "Chemical shifts from the computed shieldings (reference chosen for the level of theory); `nmr labels` writes δ on the atoms."
    ) { inv in
        guard let host = inv.context as? NMRCommandHost else { throw CommandError("NMR is not available here") }
        let args = inv.arguments.map { $0.lowercased() }
        var element: Int?
        var labels: Bool?
        for a in args {
            switch a {
            case "labels", "label", "on": labels = true
            case "off", "hide", "nolabels": labels = false
            default:
                // "H", "C", "1H", "13C", "¹³C"
                let sym = a.filter { $0.isLetter }
                guard let z = (1...118).first(where: { Elements.symbol($0).lowercased() == sym }) else {
                    throw CommandError("nmr: unknown nucleus or option '\(a)' (say H, C, N, F, P, Si, labels or off)")
                }
                element = z
            }
        }
        return CommandOutput(try host.showNMR(element: element, labels: labels))
    }
}
