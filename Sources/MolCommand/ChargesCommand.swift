import Foundation
import MolCore

// `charges [<scheme>|list|off]` (macOS FeatureCommands.swift `charges`): lists the atomic-charge schemes of the loaded
// output with the active scheme's per-atom values, picks a scheme and colours the atoms by it, or goes back to element
// colours. Contexts that know the calculation result adopt `ChargesCommandHost`.

/// What `charges` asks the view to do.
public enum ChargeDisplayRequest: Sendable, Equatable {
    /// Use this scheme and colour the atoms by charge.
    case show(String)
    /// Back to element colours.
    case off
}

public protocol ChargesCommandHost: AnyObject {
    /// Charges by canonical scheme name, one value per atom of the shown structure.
    var atomicChargeSets: [String: [Double]] { get }
    /// Scheme names in display order (`ChargeScheme.order`, then others).
    var chargeSchemeNames: [String] { get }
    /// The scheme the front end shows (nil = the first one).
    var activeChargeSchemeName: String? { get }
    func showCharges(_ request: ChargeDisplayRequest)
}

extension CommandRegistry {
    /// Per-atom table lines: "   1 O  -0.7120".
    public static func chargeLines(_ m: Molecule, _ q: [Double]) -> [String] {
        m.atoms.enumerated().compactMap { i, a in
            guard i < q.count else { return nil }
            return String(format: "%4d ", i + 1) + Elements.symbol(a.atomicNumber).padding(toLength: 3, withPad: " ", startingAt: 0)
                + String(format: "%+.4f", q[i])
        }
    }

    static let chargesCommand = CommandDefinition(
        name: "charges", aliases: [], usage: "charges [<scheme>|list|off]",
        summary: "Colour atoms by partial charge from the output (Mulliken, Löwdin, Hirshfeld, CM5, NBO, APT, ChelpG, MK, xtb), list the schemes, or go back to element colours."
    ) { inv in
        guard let host = inv.context as? ChargesCommandHost else { throw CommandError("atomic charges are not available here") }
        let schemes = host.chargeSchemeNames
        guard !schemes.isEmpty else { throw CommandError("this structure has no atomic charges (open a calculation output)") }
        let active = host.activeChargeSchemeName.flatMap { schemes.contains($0) ? $0 : nil } ?? schemes[0]
        switch inv.arguments.first?.lowercased() {
        case nil, "list"?:
            let q = host.atomicChargeSets[active] ?? []
            let lines = ["schemes: " + schemes.map { $0 == active ? "[\($0)]" : $0 }.joined(separator: " ")]
                + chargeLines(inv.context.molecule, q)
            return CommandOutput(lines.map { CommandMessage(.info, $0) }, value: .text(active))
        case "off"?:
            host.showCharges(.off)
            return CommandOutput("element colours")
        case let x?:
            let want = ChargeScheme.canonical(x)
            guard let s = schemes.first(where: { $0.lowercased() == want.lowercased() }) else {
                throw CommandError("no \(x) charges here; this output has: \(schemes.joined(separator: ", "))")
            }
            host.showCharges(.show(s))
            let q = host.atomicChargeSets[s] ?? []
            return CommandOutput(String(format: "%@ charges, %+.3f … %+.3f", s, q.min() ?? 0, q.max() ?? 0), value: .text(s))
        }
    }
}
