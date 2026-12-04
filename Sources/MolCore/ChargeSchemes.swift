import Foundation

/// Atomic-charge schemes found in calculation outputs, under one spelling each so the UI can list and pick them.
public enum ChargeScheme {
    /// Display order: population analyses first, then density-based, natural, fitted and program-specific.
    public static let order = ["Mulliken", "Löwdin", "Hirshfeld", "Becke", "CM5", "NBO", "APT", "ChelpG", "MK", "ESP", "xtb"]

    /// "mulliken" → "Mulliken", "Loewdin"/"lowdin" → "Löwdin", "natural" → "NBO", "chelpg" → "ChelpG"…
    public static func canonical(_ key: String) -> String {
        switch key.lowercased().filter({ $0.isLetter || $0.isNumber }) {
        case "mulliken": return "Mulliken"
        case "loewdin", "lowdin", "löwdin": return "Löwdin"
        case "hirshfeld": return "Hirshfeld"
        case "cm5": return "CM5"
        case "nbo", "natural", "npa": return "NBO"
        case "apt": return "APT"
        case "chelpg": return "ChelpG"
        case "esp", "chelp": return "ESP"
        case "mk", "merzkollman": return "MK"
        case "xtb", "gfn", "gfn2", "eeq": return "xtb"
        default: return key
        }
    }

    /// A short description for menus and tooltips.
    public static func help(_ scheme: String) -> String {
        switch scheme {
        case "Mulliken": return "Mulliken population analysis (basis-set dependent)"
        case "Löwdin": return "Löwdin population analysis (orthogonalised basis)"
        case "Hirshfeld": return "Hirshfeld charges from the electron density"
        case "CM5": return "Charge Model 5 (Hirshfeld with corrections)"
        case "NBO": return "Natural population analysis (NBO)"
        case "APT": return "Atomic polar tensor charges (from the dipole derivatives)"
        case "ChelpG": return "Fitted to the electrostatic potential (CHelpG)"
        case "MK": return "Fitted to the electrostatic potential (Merz–Kollman)"
        case "ESP": return "Fitted to the electrostatic potential"
        case "xtb": return "xtb charges (GFN2 Mulliken-type, or EEQ for GFN-FF)"
        case "Becke": return "Becke charges: the density integrated over fuzzy atomic cells (computed from the wavefunction)"
        case "Mulliken (wavefunction)": return "Mulliken charges computed by VibeView from the wavefunction"
        case "Löwdin (wavefunction)": return "Löwdin charges computed by VibeView from the wavefunction"
        default: return scheme
        }
    }
}

extension CalculationResult {
    /// Charges by canonical scheme name, only schemes with one value per atom of `atomCount` (when given).
    public func atomicCharges(atomCount: Int? = nil) -> [String: [Double]] {
        var out: [String: [Double]] = [:]
        for (k, q) in chargesByScheme where !q.isEmpty && (atomCount == nil || q.count == atomCount) {
            let c = ChargeScheme.canonical(k)
            if out[c] == nil { out[c] = q }
        }
        return out
    }

    /// Scheme names in display order (known schemes first, then any others alphabetically).
    public func chargeSchemes(atomCount: Int? = nil) -> [String] {
        let have = atomicCharges(atomCount: atomCount).keys
        return ChargeScheme.order.filter(have.contains) + have.filter { !ChargeScheme.order.contains($0) }.sorted()
    }
}
