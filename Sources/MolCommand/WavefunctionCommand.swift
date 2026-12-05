import Foundation
import MolCore

// `wfn [charges mulliken|lowdin|becke]` and `name` (macOS 8e4b2b9 FeatureCommands.swift): the population analysis,
// bond orders and dipole of the wavefunction (Summary ▸ Wavefunction), colouring the atoms by its charges, and the
// structure -> name lookup on PubChem (Inspector ▸ Name). Contexts that know the document adopt
// `WavefunctionCommandHost`.

public protocol WavefunctionCommandHost: AnyObject {
    /// `chargeScheme`: "mulliken", "lowdin" or "becke" to colour the atoms by, nil to print the analysis.
    /// Starts the analysis when it has not run yet. Returns the console text.
    func wavefunctionAnalysis(chargeScheme: String?) throws -> String
    /// Asks the front end to identify the structure on PubChem. Returns the console text.
    func identifyStructure() throws -> String
}

extension CommandRegistry {
    static let wavefunctionCommand = CommandDefinition(
        name: "wfn", aliases: ["population"], usage: "wfn [charges mulliken|lowdin|becke]",
        summary: "Analyse the wavefunction: charges (Mulliken, Löwdin, Becke), bond orders and dipole; `wfn charges <scheme>` colours the atoms by them."
    ) { inv in
        guard let host = inv.context as? WavefunctionCommandHost else { throw CommandError("wavefunction analysis is not available here") }
        let args = inv.arguments.map { $0.lowercased() }
        var scheme: String? = nil
        if let first = args.first {
            guard first == "charges" || first == "charge" else { throw CommandError("usage: wfn [charges mulliken|lowdin|becke]") }
            switch args.dropFirst().first {
            case nil, "mulliken"?: scheme = "mulliken"
            case "lowdin"?, "löwdin"?, "loewdin"?: scheme = "lowdin"
            case "becke"?: scheme = "becke"
            case let s?: throw CommandError("wfn charges: say mulliken, lowdin or becke (not '\(s)')")
            }
        }
        return CommandOutput(try host.wavefunctionAnalysis(chargeScheme: scheme))
    }

    static let nameCommand = CommandDefinition(
        name: "name", aliases: ["identify"], usage: "name",
        summary: "Look the structure up on PubChem: name, IUPAC name, CAS number, InChIKey (only the structure is sent)."
    ) { inv in
        guard let host = inv.context as? WavefunctionCommandHost else { throw CommandError("identification is not available here") }
        return CommandOutput(try host.identifyStructure())
    }
}
