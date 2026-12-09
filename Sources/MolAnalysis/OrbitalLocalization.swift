import Foundation
import MolCore
import MolIO

/// Pipek–Mezey localisation of the occupied orbitals (J. Chem. Phys. 90, 4916 (1989)): the occupied space is rotated
/// (2×2 Jacobi sweeps) to maximise Σ_i Σ_A (Q_A^i)², where Q_A^i is the Mulliken population of orbital i on atom A.
/// The result spans the same space, so the density and every total property are unchanged; σ and π bonds stay
/// apart, lone pairs and cores come out on their atoms.
public enum OrbitalLocalization {
    public struct Orbital: Sendable, Equatable {
        /// AO coefficients (basis order of the wavefunction).
        public var coefficients: [Double]
        /// ⟨i|F|i⟩ = Σ_k U_ki² ε_k from the canonical orbital energies (Hartree).
        public var energy: Double
        /// Mulliken populations by atom, largest first (atom index 0-based, population).
        public var atoms: [(atom: Int, population: Double)]
        /// "C1–O2 bond", "O3 lone pair", "C1 core", "C1–C2–C3 (delocalised)".
        public var label: String

        public static func == (a: Orbital, b: Orbital) -> Bool {
            a.coefficients == b.coefficients && a.energy == b.energy && a.label == b.label
                && a.atoms.map(\.atom) == b.atoms.map(\.atom) && a.atoms.map(\.population) == b.atoms.map(\.population)
        }
    }

    public struct Result: Sendable {
        /// Localised occupied orbitals, lowest ⟨F⟩ first.
        public var orbitals: [Orbital]
        public var sweeps: Int
        public var converged: Bool
        /// Σ_i Σ_A (Q_A^i)² before and after.
        public var objectiveBefore: Double
        public var objectiveAfter: Double
        /// The wavefunction with the occupied orbitals of this spin set replaced (virtuals unchanged).
        public var wavefunction: Wavefunction
    }

    /// Localises the occupied orbitals of `spin` (beta falls back to alpha for restricted wavefunctions).
    public static func pipekMezey(_ wf: Wavefunction, spin: WavefunctionSurfaces.Spin = .alpha, maxSweeps: Int = 100, tolerance: Double = 1e-10,
                                  isCancelled: (@Sendable () -> Bool)? = nil) -> Result? {
        let set = spin == .beta ? (wf.beta ?? wf.alpha) : wf.alpha
        let n = set.basisCount, nOcc = spin == .beta ? min(wf.betaElectrons, set.orbitalCount) : min(set.occupiedCount, set.orbitalCount)
        guard n > 0, nOcc > 0 else { return nil }
        let basis = AnalysisBasis(wf.basis)
        let S = AOIntegrals.overlap(basis)
        guard S.count == n * n else { return nil }
        let fAtom = AOIntegrals.functionAtoms(basis)
        let nAtoms = max(wf.atomicNumbers.count, (fAtom.max() ?? -1) + 1)
        // Functions of each atom, and C / SC per occupied orbital.
        var atomFuncs = [[Int]](repeating: [], count: nAtoms)
        for (mu, a) in fAtom.enumerated() where a >= 0 && a < nAtoms { atomFuncs[a].append(mu) }
        var C = (0..<nOcc).map { Array(set.orbital($0)) }
        var SC = C.map { c -> [Double] in
            var out = [Double](repeating: 0, count: n)
            for mu in 0..<n { var s = 0.0; for nu in 0..<n { s += S[mu * n + nu] * c[nu] }; out[mu] = s }
            return out
        }
        func q(_ i: Int, _ j: Int, _ a: Int) -> Double {
            var s = 0.0
            for mu in atomFuncs[a] { s += C[i][mu] * SC[j][mu] + C[j][mu] * SC[i][mu] }
            return 0.5 * s
        }
        func objective() -> Double {
            var t = 0.0
            for i in 0..<nOcc { for a in 0..<nAtoms { let v = q(i, i, a); t += v * v } }
            return t
        }
        let before = objective()
        var sweeps = 0, converged = nOcc == 1
        while !converged && sweeps < maxSweeps {
            if let isCancelled, isCancelled() { return nil }
            sweeps += 1
            var best = 0.0
            for i in 0..<nOcc {
                for j in (i + 1)..<nOcc {
                    var A = 0.0, B = 0.0
                    for a in 0..<nAtoms where !atomFuncs[a].isEmpty {
                        let qii = q(i, i, a), qjj = q(j, j, a), qij = q(i, j, a)
                        let d = qii - qjj
                        A += qij * qij - 0.25 * d * d
                        B += qij * d
                    }
                    let r = (A * A + B * B).squareRoot()
                    let gain = A + r
                    guard r > 1e-14, gain > tolerance * 1e-3 else { continue }
                    best = max(best, gain)
                    let alpha = 0.25 * atan2(B, -A)
                    let c = cos(alpha), s = sin(alpha)
                    for mu in 0..<n {
                        let ci = C[i][mu], cj = C[j][mu]
                        C[i][mu] = c * ci + s * cj; C[j][mu] = -s * ci + c * cj
                        let si = SC[i][mu], sj = SC[j][mu]
                        SC[i][mu] = c * si + s * sj; SC[j][mu] = -s * si + c * sj
                    }
                }
            }
            converged = best < tolerance
        }
        let after = objective()

        // ⟨F⟩ from the canonical energies: U_ki = c_kᵀ S c_i (canonical k, localised i).
        let canon = (0..<nOcc).map { Array(set.orbital($0)) }
        var out: [Orbital] = []
        for i in 0..<nOcc {
            var e = 0.0
            for k in 0..<nOcc {
                var u = 0.0
                for mu in 0..<n { u += canon[k][mu] * SC[i][mu] }
                e += u * u * (k < set.energies.count ? set.energies[k] : 0)
            }
            var pops = (0..<nAtoms).map { (atom: $0, population: q(i, i, $0)) }
            pops.sort { $0.population > $1.population }
            out.append(Orbital(coefficients: C[i], energy: e, atoms: Array(pops.prefix(4)), label: ""))
        }
        out.sort { $0.energy < $1.energy }
        label(&out, atomicNumbers: wf.atomicNumbers)

        // Same wavefunction with the occupied block replaced.
        var newSet = set
        for (i, o) in out.enumerated() {
            for mu in 0..<n { newSet.coefficients[i * n + mu] = o.coefficients[mu] }
            if i < newSet.energies.count { newSet.energies[i] = o.energy }
        }
        var w = wf
        if spin == .beta, wf.beta != nil { w.beta = newSet } else { w.alpha = newSet }
        return Result(orbitals: out, sweeps: sweeps, converged: converged, objectiveBefore: before, objectiveAfter: after, wavefunction: w)
    }

    /// Names from the Mulliken populations: one atom ≥ 0.85 → core (deep) or lone pair; two atoms ≥ 0.75 → bond;
    /// otherwise the main atoms, delocalised. Repeated names get "(1)", "(2)"… (e.g. the σ and π of a double bond).
    static func label(_ orbs: inout [Orbital], atomicNumbers z: [Int]) {
        func name(_ a: Int) -> String { (a < z.count ? Elements.symbol(z[a]) : "X") + "\(a + 1)" }
        for k in orbs.indices {
            let p = orbs[k].atoms
            guard let first = p.first else { continue }
            if first.population >= 0.85 {
                orbs[k].label = name(first.atom) + (orbs[k].energy < -3 ? " core" : " lone pair")
            } else if p.count > 1, first.population + p[1].population >= 0.75 {
                let pair = [first.atom, p[1].atom].sorted()
                orbs[k].label = name(pair[0]) + "–" + name(pair[1]) + " bond"
            } else {
                let main = p.filter { $0.population >= 0.15 }.map(\.atom).sorted()
                orbs[k].label = (main.isEmpty ? [first.atom] : main).map(name).joined(separator: "–") + " (delocalised)"
            }
        }
        var count: [String: Int] = [:], seen: [String: Int] = [:]
        for o in orbs { count[o.label, default: 0] += 1 }
        for k in orbs.indices where (count[orbs[k].label] ?? 0) > 1 {
            let l = orbs[k].label
            seen[l, default: 0] += 1
            orbs[k].label = "\(l) (\(seen[l]!))"
        }
    }
}
