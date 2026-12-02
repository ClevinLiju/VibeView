import Foundation
import MolCore
import MolIO

/// Reads the `molden.input` that `xtb --molden` writes and turns it into a wavefunction + orbital list, guarding the
/// conventions that differ from ORCA's Molden files:
/// - xtb's basis is a minimal *valence* basis (contracted STO-nG Gaussians); the core electrons are not in the
///   file, so the occupations add up to the valence electron count (the charge must come from the structure).
/// - The primitive convention (contraction coefficients for normalized or unnormalized primitives) is not
///   stated in the file: the default (unnormalized, as orca_2mkl writes) is checked by integrating the electron
///   density on a Becke grid, and the other convention is used when it reproduces the occupation sum better.
/// - Orbital energies: Molden expects Hartree. When the levels look like eV (or the HOMO–LUMO gap matches the gap
///   xtb printed in eV), they are converted to Hartree.
public enum XTBMoldenWavefunction {
    public struct Loaded: Sendable {
        public var wavefunction: Wavefunction
        /// Orbital list in Hartree (restricted, or alpha/beta when the file has both spins).
        public var orbitals: [OrbitalInfo]
        /// Sum of the occupations in the file (valence electrons for xtb).
        public var fileElectrons: Double
        /// ∫ρ on a Becke grid for the chosen convention (nil when the check was skipped for a large system).
        public var integratedElectrons: Double?
        /// True when the coefficients were read as multiplying normalized primitives.
        public var normalizedPrimitives: Bool
        /// True when the orbital energies were converted from eV.
        public var energiesConvertedFromEV: Bool
        public var warnings: [String] = []
    }

    public static let hartreeToEV = 27.211386245988

    /// - Parameters:
    ///   - gapEV: the HOMO–LUMO gap xtb printed (eV), used to tell Hartree from eV.
    ///   - maxAtomsForCheck: above this the electron-count check (and convention detection) is skipped.
    public static func load(text: String, gapEV: Double? = nil, maxAtomsForCheck: Int = 300) throws -> Loaded {
        var file = try MoldenFile.parse(text, primitiveConvention: .unnormalizedPrimitives)
        guard var wf = file.wavefunction else {
            throw MolIOError.parse(format: "Molden", line: nil, message: "no basis set / MO coefficients in the xtb Molden file")
        }
        let occSum = occupationSum(text) ?? Double(wf.alphaElectrons + wf.betaElectrons)
        var normalized = false
        var integrated: Double? = nil
        var warnings: [String] = []
        if wf.atomicNumbers.count <= maxAtomsForCheck {
            let n0 = integrate(wf)
            integrated = n0
            if abs(n0 - occSum) > max(0.005, 5e-4 * occSum),
               let alt = try? MoldenFile.parse(text, primitiveConvention: .normalizedPrimitives), let wf1 = alt.wavefunction {
                let n1 = integrate(wf1)
                if abs(n1 - occSum) < abs(n0 - occSum) {
                    file = alt; wf = wf1; normalized = true; integrated = n1
                }
            }
            if let n = integrated, abs(n - occSum) > 0.02 * max(1, occSum) {
                warnings.append(String(format: "The integrated electron density (%.2f e) differs from the occupations in the file (%.2f e): orbital surfaces may be distorted.", n, occSum))
            }
        }
        // Units of the orbital energies.
        let toEh = energiesLookLikeEV(file.orbitals, gapEV: gapEV)
        var orbitals = file.orbitals
        if toEh {
            for i in orbitals.indices { orbitals[i].energy /= hartreeToEV }
            wf.alpha.energies = wf.alpha.energies.map { $0 / hartreeToEV }
            if var b = wf.beta { b.energies = b.energies.map { $0 / hartreeToEV }; wf.beta = b }
        }
        return Loaded(wavefunction: wf, orbitals: orbitals, fileElectrons: occSum, integratedElectrons: integrated,
                      normalizedPrimitives: normalized, energiesConvertedFromEV: toEh, warnings: warnings)
    }

    public static func load(url: URL, gapEV: Double? = nil) throws -> Loaded {
        try load(text: String(decoding: try Data(contentsOf: url), as: UTF8.self), gapEV: gapEV)
    }

    /// ∫ρ on a moderate Becke grid (enough to tell the conventions apart; ~1e-4 e for small molecules).
    public static func integrate(_ wf: Wavefunction) -> Double {
        let q = MolecularQuadrature(wavefunction: wf, radialPoints: 60, thetaPoints: 18)
        return WavefunctionSurfaces.electronCount(wf, quadrature: q)
    }

    /// Sum of the `Occup=` values (fractional occupations from Fermi smearing included).
    static func occupationSum(_ text: String) -> Double? {
        var s = 0.0, any = false
        for line in text.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.lowercased().hasPrefix("occup") , let eq = t.firstIndex(of: "=") else { continue }
            let v = t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "D", with: "E").replacingOccurrences(of: "d", with: "e")
            if let d = Double(v) { s += d; any = true }
        }
        return any ? s : nil
    }

    /// True when the energies are in eV: the HOMO–LUMO gap matches xtb's printed gap only in eV, or (no gap) the
    /// valence levels span more than a valence-only Hartree spectrum can (xtb files hold no core levels).
    public static func energiesLookLikeEV(_ orbitals: [OrbitalInfo], gapEV: Double? = nil) -> Bool {
        let occ = orbitals.filter(\.occupied).map(\.energy), virt = orbitals.filter { !$0.occupied }.map(\.energy)
        if let g = gapEV, g > 0.05, let h = occ.max(), let l = virt.min() {
            let fileGap = l - h
            if abs(fileGap - g) < abs(fileGap * hartreeToEV - g) { return true }
            return false
        }
        guard let lo = occ.min(), let hi = occ.max() else { return false }
        return lo < -5 || hi - lo > 3.5
    }
}
