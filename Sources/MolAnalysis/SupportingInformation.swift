import Foundation
import MolCore

/// How the thermochemistry of a calculation is evaluated.
public struct ThermoConditions: Sendable, Equatable, Codable {
    public var temperature = 298.15
    /// Pressure of the ideal gas, atm (not used with `molar`).
    public var pressure = 1.0
    /// Standard state of 1 mol/L instead of the gas at `pressure`.
    public var molar = false
    public var frequencyScale = 1.0
    /// Grimme's quasi-RRHO vibrational entropies.
    public var quasiRRHO = false
    public init() {}

    /// 1 mol/L is an ideal gas at p = RT/V (24.5 atm at 298 K).
    public var effectivePressure: Double { molar ? 0.0820573661 * temperature : pressure }

    static func number(_ v: Double) -> String { String(format: "%.6g", v) }

    /// The conditions in words.
    public var summary: String {
        ["T = \(Self.number(temperature)) K", molar ? "standard state 1 mol/L (ideal gas)" : "ideal gas at \(Self.number(pressure)) atm",
         frequencyScale == 1 ? "unscaled frequencies" : "frequencies scaled by \(Self.number(frequencyScale))",
         quasiRRHO ? "quasi-RRHO vibrational entropies (Grimme)" : "rigid rotor, harmonic oscillator"].joined(separator: "; ")
    }

    /// The thermochemistry of a result with frequencies; nil without frequencies or an energy. `geometry`: the structure
    /// the frequencies belong to.
    public func evaluate(_ r: CalculationResult, geometry: Molecule) -> ThermoResult? {
        guard !r.normalModes.isEmpty, !geometry.atoms.isEmpty, temperature > 0, effectivePressure > 0,
              let e = r.groundStateEnergy else { return nil }
        let input = ThermoInput(molecule: geometry, frequencies: r.normalModes.map(\.frequency), electronicEnergy: e, multiplicity: geometry.multiplicity)
        return Thermochemistry.compute(input, temperature: temperature, pressure: effectivePressure, frequencyScale: frequencyScale,
                                       quasiRRHO: quasiRRHO ? QuasiRRHO() : nil)
    }
}

/// Boltzmann populations from free energies (Hartree).
public enum BoltzmannPopulations {
    /// Relative free energies in kcal/mol and populations (adding up to 1), in the given order.
    public static func compute(gibbs: [Double], temperature: Double) -> [(relative: Double, population: Double)] {
        guard let lowest = gibbs.min(), temperature > 0 else { return [] }
        let rt = 0.0019872043 * temperature
        let rel = gibbs.map { ($0 - lowest) * PhysConst.hartreeToKcalMol }
        let w = rel.map { exp(-$0 / rt) }, sum = w.reduce(0, +)
        return zip(rel, w).map { ($0, $1 / sum) }
    }
}

extension CalculationResult {
    /// The electronic energy that belongs to the frequencies, else the last one; of the ground state also for an ORCA TD-DFT
    /// output, whose final energy is that of the excited root.
    public var groundStateEnergy: Double? {
        if let e = extras?.thermochemistry?.electronicEnergy { return e }
        if let e = extras?.finalEnergy { return e - (extras?.excitationInFinalEnergy ?? 0) }
        return energies.last
    }
}

/// Coordinates, charge and multiplicity, level of theory, E, ZPE, H, G and imaginary frequencies of computed structures as
/// one text for a paper's supporting information, and the same values as a CSV table.
public enum SupportingInformation {
    public struct Entry: Sendable, Equatable {
        public var name: String
        public var formula = ""
        public var charge = 0, multiplicity = 1
        public var level: String?, solvation: String?, program: String?
        /// Hartree; nil when not available.
        public var energy: Double?, zpe: Double?, enthalpy: Double?, gibbs: Double?
        public var frequencyCount = 0
        /// Imaginary frequencies, negative, cm⁻¹.
        public var imaginary: [Double] = []
        public var geometry = Molecule()
        public var missing: [String] = [], notes: [String] = []

        /// `geometry`: the final geometry (the one the energy and the frequencies belong to). `edited`: the structure was
        /// changed after the file was read and `geometry` is that changed one.
        public init(name: String, result r: CalculationResult, geometry: Molecule, conditions: ThermoConditions, edited: Bool = false,
                    programName: String? = nil) {
            self.name = name
            self.geometry = geometry
            formula = geometry.formula
            let info = r.extras?.info
            charge = info?.charge ?? geometry.charge; multiplicity = info?.multiplicity ?? geometry.multiplicity
            level = info?.levelOfTheory
            solvation = info?.solvationModel != nil ? info?.solvationLabel : nil
            program = programName ?? r.extras?.program
            let thermo = conditions.evaluate(r, geometry: geometry)
            let final = r.extras?.finalEnergy ?? r.energies.last
            // E of the frequency calculation, so that E, ZPE, H and G belong together.
            energy = thermo?.electronicEnergy ?? r.groundStateEnergy
            zpe = thermo?.zeroPointEnergy; enthalpy = thermo?.sumH; gibbs = thermo?.sumG
            frequencyCount = r.normalModes.count
            imaginary = r.normalModes.map(\.frequency).filter { $0 < 0 }.sorted()
            if level == nil { missing.append("level of theory (not found in the file)") }
            if energy == nil { missing.append("electronic energy (not found in the file)") }
            if frequencyCount == 0 { missing.append("ZPE, H, G and imaginary frequencies (no frequency calculation in the file)") }
            else if thermo == nil { missing.append("ZPE, H, G (could not be computed from the frequencies)") }
            if !r.normalTermination { notes.append("the calculation did not end normally") }
            if r.extras?.optimizationConverged == false { notes.append("the geometry optimisation did not converge") }
            if frequencyCount > 0, r.extras?.excitationInFinalEnergy == nil, let energy, let final, abs(final - energy) > 1e-5 {
                notes.append(String(format: "the last energy in the file, %.6f Hartree, is not the one of the frequency calculation", final))
            }
            if energy == final, r.extras?.excitationInFinalEnergy == nil, !r.excitedStates.isEmpty, program?.lowercased().contains("orca") == true {
                notes.append("an excited-state calculation: ORCA’s final energy includes the excitation energy of the state it follows, so check that E is the ground state’s")
            }
            if let x = r.extras?.excitationInFinalEnergy, let final, let energy, abs(final - x - energy) < 1e-8 {
                notes.append(String(format: "E is the ground state's: ORCA's final energy, %.6f Hartree, includes the excitation energy of the state it follows", final))
            }
            if let label = info?.energyLabel, energy == final { notes.append("E is the \(label)") }
            if frequencyCount > 0, geometry.cell != nil {
                notes.append("a periodic cell: H and G treat its contents as one ideal-gas molecule, which means nothing for a solid")
            }
            if edited { notes.append("the structure was edited after the file was read: the coordinates may not belong to the energy") }
            if (r.extras?.profile?.points.count ?? 0) > 1 { notes.append("a scan or reaction path: energy and coordinates are of its last point") }
        }
    }

    public static func text(_ entries: [Entry], conditions c: ThermoConditions) -> String {
        var out = ["SUPPORTING INFORMATION: COMPUTED STRUCTURES", ""]
        if entries.contains(where: { $0.gibbs != nil }) { out.append("Thermochemistry: \(c.summary).") }
        out.append("Energies in Hartree, coordinates in Å, frequencies in cm⁻¹ (imaginary ones unscaled).")
        if Set(entries.compactMap(\.level)).count > 1 { out.append("Note: the structures were computed at different levels of theory. Their energies can’t be compared with each other.") }
        let gaps = entries.filter { !$0.missing.isEmpty }
        if !gaps.isEmpty { out += ["", "Missing values:"] + gaps.map { "  \($0.name): \($0.missing.joined(separator: "; "))" } }
        out.append("")
        let T = ThermoConditions.number(c.temperature)
        func eh(_ v: Double?) -> String { v.map { String(format: "%.6f", $0) } ?? "not available" }
        for (i, e) in entries.enumerated() {
            let head = "\(i + 1). \(e.name)"
            func row(_ k: String, _ v: String) { out.append(k.padding(toLength: 26, withPad: " ", startingAt: 0) + v) }
            out += [head, String(repeating: "-", count: min(80, head.count))]
            row("Formula", e.formula.isEmpty ? "not available" : e.formula)
            row("Charge, multiplicity", "\(e.charge), \(e.multiplicity)")
            row("Level of theory", e.level ?? "not available")
            if let s = e.solvation { row("Solvation", s) }
            if let p = e.program { row("Program", p) }
            row("E (electronic)", eh(e.energy)); row("ZPE", eh(e.zpe)); row("H (\(T) K)", eh(e.enthalpy)); row("G (\(T) K)", eh(e.gibbs))
            row("Imaginary frequencies", e.frequencyCount == 0 ? "not available" : e.imaginary.isEmpty ? "0"
                : "\(e.imaginary.count) (\(e.imaginary.map { String(format: "%.1fi", abs($0)) }.joined(separator: ", ")))")
            for n in e.notes { row("Note", n) }
            let n = e.geometry.atoms.count
            out += ["", "Cartesian coordinates (\(n) atom\(n == 1 ? "" : "s"))"]
            for a in e.geometry.atoms {
                out.append(a.symbol.padding(toLength: 3, withPad: " ", startingAt: 0) + String(format: "%14.6f%14.6f%14.6f", a.position.x, a.position.y, a.position.z))
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    /// The table, with a byte-order mark so Excel reads it as UTF-8.
    public static func csv(_ entries: [Entry], conditions c: ThermoConditions) -> String {
        let head = ["Name", "Formula", "Charge", "Multiplicity", "Level of theory", "Solvation", "Program", "E (Eh)", "ZPE (Eh)", "H (Eh)", "G (Eh)",
                    "Imaginary frequencies", "Imaginary (cm-1)", "T (K)", "Standard state", "Frequency scale", "Entropy", "Missing", "Notes"]
        func num(_ v: Double?) -> String { v.map { String(format: "%.8f", $0) } ?? "" }
        // Built step by step: one expression for the row is too much for Xcode 26.3's type checker.
        var settings = ["", "", "", ""]
        settings[0] = ThermoConditions.number(c.temperature)
        settings[1] = c.molar ? "1 mol/L" : "\(ThermoConditions.number(c.pressure)) atm"
        settings[2] = ThermoConditions.number(c.frequencyScale)
        settings[3] = c.quasiRRHO ? "quasi-RRHO" : "RRHO"
        var rows: [[String]] = [head]
        for e in entries {
            var row: [String] = [e.name, e.formula, String(e.charge), String(e.multiplicity)]
            row.append(e.level ?? "")
            row.append(e.solvation ?? "")
            row.append(e.program ?? "")
            for v in [e.energy, e.zpe, e.enthalpy, e.gibbs] { row.append(num(v)) }
            row.append(e.frequencyCount == 0 ? "" : String(e.imaginary.count))
            row.append(e.imaginary.map { String(format: "%.1f", $0) }.joined(separator: " "))
            row.append(contentsOf: e.gibbs != nil ? settings : ["", "", "", ""])
            row.append(e.missing.joined(separator: "; "))
            row.append(e.notes.joined(separator: "; "))
            rows.append(row)
        }
        func cell(_ s: String) -> String { s.contains { "\",\r\n".contains($0) } ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        let lines: [String] = rows.map { $0.map(cell).joined(separator: ",") }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }
}
