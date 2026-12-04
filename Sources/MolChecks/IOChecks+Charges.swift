import Foundation
import MolCore
@testable import MolIO

// Atomic charges by scheme: ESP fits from Gaussian and ORCA, canonical scheme names and display order.

extension Checks {
    static let ioCharges: [Check] = [
        Check("io.charges.gaussianESP") {
            var text = try String(contentsOf: testDataURL("io/gaussian/water_optfreq_td.log"), encoding: .utf8)
            let esp = " ESP charges:\n               1\n     1  O   -0.712000\n     2  H    0.356000\n     3  H    0.356000\n Sum of ESP charges =   0.00000\n"
            text = text.replacingOccurrences(of: " Sum of Mulliken charges =   0.00000\n", with: " Sum of Mulliken charges =   0.00000\n" + esp)
            let log = try GaussianLog.parse(text)
            try expect(log.espCharges == [-0.712, 0.356, 0.356], "\(log.espCharges)")
            let r = log.result
            let sets = r.atomicCharges(atomCount: 3)
            try expect(sets["ESP"] == [-0.712, 0.356, 0.356] && sets["Mulliken"]?.count == 3, "\(sets.keys.sorted())")
            try expect(r.chargeSchemes(atomCount: 3).first == "Mulliken", "\(r.chargeSchemes(atomCount: 3))")
            try expect(GaussianLog.espSchemeName(route: "#p B3LYP/6-31G(d) Pop=CHelpG") == "ChelpG")
            try expect(GaussianLog.espSchemeName(route: "#p HF/6-31G* pop=(mk,readradii)") == "MK")
            try expect(GaussianLog.espSchemeName(route: "#p HF/6-31G* pop=chelp") == "ESP")
        },
        Check("io.charges.orcaCHELPG") {
            var text = try String(contentsOf: testDataURL("io/orca/water_optfreq.out"), encoding: .utf8)
            text += "\n--------------------------------\nCHELPG Charges            \n--------------------------------\n  0   O   :      -0.805584\n  1   H   :       0.402792\n  2   H   :       0.402792\n--------------------------------\nTotal charge:    -0.000000\n"
            let o = try OrcaOutput.parse(text)
            try expect(o.chelpgCharges.count == 3, "\(o.chelpgCharges)")
            let schemes = o.result.chargeSchemes(atomCount: 3)
            try expect(schemes.contains("ChelpG") && schemes.contains("Löwdin") && schemes.first == "Mulliken", "\(schemes)")
        },
        Check("core.charges.schemeNamesAndOrder") {
            try expect(ChargeScheme.canonical("mulliken") == "Mulliken" && ChargeScheme.canonical("Loewdin") == "Löwdin")
            try expect(ChargeScheme.canonical("natural") == "NBO" && ChargeScheme.canonical("CHELPG") == "ChelpG" && ChargeScheme.canonical("gfn2") == "xtb")
            try expect(ChargeScheme.canonical("Bader") == "Bader", "unknown names kept")
            var r = CalculationResult()
            var x = CalculationExtras()
            x.charges = ["xtb": [0.1, -0.1], "Loewdin": [0.2, -0.2], "mulliken": [0.3, -0.3], "Bader": [1, -1], "NBO": [0.5]]
            r.extras = x
            // Wrong-length sets are left out for a structure of that size; lowercase keys are canonicalised.
            try expect(r.chargeSchemes(atomCount: 2) == ["Mulliken", "Löwdin", "xtb", "Bader"], "\(r.chargeSchemes(atomCount: 2))")
            try expect(r.chargeSchemes().contains("NBO"))
            try expect(r.atomicCharges(atomCount: 2)["Mulliken"] == [0.3, -0.3])
            // mullikenCharges alone (fchk, older parsers) still counts.
            var f = CalculationResult(); f.mullikenCharges = [0.4, -0.4]
            try expect(f.chargeSchemes(atomCount: 2) == ["Mulliken"])
        },
    ]
}
