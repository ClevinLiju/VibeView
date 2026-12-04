import Foundation
import MolCore
import MolRender

/// Atomic charges by scheme (Mulliken, Löwdin, Hirshfeld, CM5, NBO, APT, ESP fits, xtb) from the loaded output.
enum ChargeDisplay {
    /// `m` with the charges of `scheme` (or the default scheme) when the output has one value per atom of `m`.
    static func apply(scheme: String?, result: CalculationResult?, to m: Molecule) -> Molecule {
        guard let r = result else { return m }
        let sets = r.atomicCharges(atomCount: m.atoms.count)
        guard let name = scheme.flatMap({ sets[$0] != nil ? $0 : nil }) ?? r.chargeSchemes(atomCount: m.atoms.count).first,
              let q = sets[name] else { return m }
        var out = m
        for i in out.atoms.indices { out.atoms[i].charge = q[i] }
        return out
    }

    /// `m` with display-only labels (NMR shifts…) in place of the atoms' own, for the `.custom` label mode.
    static func labelled(_ m: Molecule, _ labels: [Int: String]?) -> Molecule {
        guard let labels, !labels.isEmpty else { return m }
        var out = m
        for i in out.atoms.indices { out.atoms[i].label = labels[i] ?? "" }
        return out
    }
}

extension EditorModel {
    /// Schemes available for the shown structure, in display order.
    var chargeSchemes: [String] { result?.chargeSchemes(atomCount: displayedMolecule.atoms.count) ?? [] }

    /// The scheme in use (the chosen one if the output has it, else the first).
    var activeChargeScheme: String? {
        let s = chargeSchemes
        if let c = chargeScheme, s.contains(c) { return c }
        return s.first
    }

    /// Charges of the active scheme, one per atom of the shown structure.
    var activeCharges: [Double] {
        guard let s = activeChargeScheme else { return [] }
        return result?.atomicCharges(atomCount: displayedMolecule.atoms.count)[s] ?? []
    }

    var colorsByCharge: Bool { if case .charge = renderOptions.colorScheme { return true }; return false }

    /// Picks a scheme and, unless asked not to, colours the atoms by it.
    func showCharges(_ scheme: String?, colour: Bool = true) {
        chargeScheme = scheme
        if colour && !colorsByCharge { renderOptions.colorScheme = .charge(range: chargeRange) }
        if let s = activeChargeScheme { statusMessage = "Charges: \(s)" }
    }

    /// Colour-ramp limit (|q| shown fully red or blue); nil = the largest |q| of the structure.
    var chargeRange: Double? {
        get { if case .charge(let r) = renderOptions.colorScheme { return r }; return nil }
        set { renderOptions.colorScheme = .charge(range: newValue) }
    }

    /// The ramp limit actually used.
    var effectiveChargeRange: Double {
        chargeRange ?? max(activeCharges.map(abs).max() ?? 0, 1e-6)
    }
}
