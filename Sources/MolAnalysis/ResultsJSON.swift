import Foundation
import MolCore

/// A calculation's values for programs (`vibeview_get_results`): what is printed in the supporting information plus
/// vibrations, frontier orbitals, excited states, dipole and charges. Energies in Hartree unless the name says otherwise;
/// what the file lacks is null or left out.
public enum ResultsJSON {
    public static func make(name: String, file: String?, result r: CalculationResult, geometry: Molecule, conditions c: ThermoConditions,
                            edited: Bool = false, programName: String? = nil) -> [String: Any] {
        let e = SupportingInformation.Entry(name: name, result: r, geometry: geometry, conditions: c, edited: edited, programName: programName)
        func or(_ v: Any?) -> Any { v ?? NSNull() }
        var out: [String: Any] = [
            "name": name, "file": or(file), "program": or(e.program), "level_of_theory": or(e.level), "solvation": or(e.solvation),
            "formula": e.formula, "charge": e.charge, "multiplicity": e.multiplicity, "energy": or(e.energy),
            "normal_termination": r.normalTermination, "optimization_converged": or(r.extras?.optimizationConverged),
            "missing": e.missing, "notes": e.notes,
        ]
        if r.energies.count > 1 { out["step_energies"] = r.energies }
        if let d = r.dipole { out["dipole_debye"] = ["vector": [d.x, d.y, d.z], "magnitude": (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()] as [String: Any] }
        if let t = c.evaluate(r, geometry: geometry) {
            out["thermochemistry"] = ["temperature": c.temperature, "pressure_atm": c.effectivePressure, "frequency_scale": c.frequencyScale,
                                      "quasi_rrho": c.quasiRRHO, "zero_point_energy": t.zeroPointEnergy, "enthalpy": t.sumH,
                                      "gibbs_free_energy": t.sumG, "entropy_cal_per_mol_K": t.entropy] as [String: Any]
        }
        if !r.normalModes.isEmpty {
            out["vibrations"] = r.normalModes.enumerated().map { i, m -> [String: Any] in
                ["mode": i + 1, "wavenumber": m.frequency, "ir_intensity": m.irIntensity, "raman_activity": or(m.ramanActivity), "symmetry": or(m.symmetry)]
            }
        }
        let frontier = [OrbitalInfo.Spin.restricted, .alpha, .beta].compactMap { spin -> [String: Any]? in
            let list = r.orbitals.filter { $0.spin == spin }
            guard !list.isEmpty else { return nil }
            let homo = list.filter(\.occupied).map(\.energy).max(), lumo = list.filter { !$0.occupied }.map(\.energy).min()
            let ev = PhysConst.hartreeToEV
            var gap: Double?
            if let homo, let lumo { gap = (lumo - homo) * ev }
            return ["spin": spin.rawValue, "homo_eV": or(homo.map { $0 * ev }), "lumo_eV": or(lumo.map { $0 * ev }), "gap_eV": or(gap)]
        }
        if !frontier.isEmpty { out["frontier_orbitals"] = frontier }
        if !r.excitedStates.isEmpty {
            out["excited_states"] = r.excitedStates.enumerated().map { i, s -> [String: Any] in
                ["state": i + 1, "energy_eV": s.energyEV, "wavelength_nm": s.wavelengthNM, "oscillator_strength": s.oscillatorStrength,
                 "multiplicity": or(s.multiplicity.map { ["", "singlet", "doublet", "triplet", "quartet", "quintet"].indices.contains($0) && $0 > 0
                    ? ["", "singlet", "doublet", "triplet", "quartet", "quintet"][$0] : "\($0)" })]
            }
        }
        var charges = r.extras?.charges ?? [:]
        if charges.isEmpty, !r.mullikenCharges.isEmpty { charges["Mulliken"] = r.mullikenCharges }
        if !charges.isEmpty { out["atomic_charges"] = charges }
        return out
    }
}
