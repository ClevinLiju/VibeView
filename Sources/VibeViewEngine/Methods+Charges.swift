import Foundation
import MolCore
import MolCommand

// Atomic charge schemes (macOS 412ed36 ChargeActions.swift): doc.result lists `chargeSchemes` (one value per atom of
// the shown structure, display order, with a short description each), and the console `charges` command
// (MolCommand/ChargesCommand.swift) asks the front end to pick a scheme / colour by charge (view change `charges`:
// `{scheme: "Mulliken"}` or `{off: true}`). The renderer applies the charges to the atoms (charges.js).

extension Engine {
    /// `[{name, help, count}]` in `ChargeScheme.order`, only schemes with `atomCount` values.
    static func chargeSchemesJSON(_ r: CalculationResult, atomCount: Int) -> JSON {
        JSON.array(r.chargeSchemes(atomCount: atomCount).map { s in
            obj(["name": s, "help": ChargeScheme.help(s)])
        })
    }
}

extension EngineCommandContext: ChargesCommandHost {
    var atomicChargeSets: [String: [Double]] { doc.result?.atomicCharges(atomCount: model.molecule.atoms.count) ?? [:] }
    var chargeSchemeNames: [String] { doc.result?.chargeSchemes(atomCount: model.molecule.atoms.count) ?? [] }

    func showCharges(_ request: ChargeDisplayRequest) {
        switch request {
        case .show(let s): chargeDisplay = obj(["scheme": s]); activeChargeSchemeName = s
        case .off: chargeDisplay = obj(["off": true])
        }
    }
}
