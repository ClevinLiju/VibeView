import Foundation
import MolSIMD
import MolCore
import MolIO

/// Population analysis, bond orders and the dipole moment of a wavefunction (what Avogadro, GaussView, IQmol or
/// Multiwfn report from a .fchk / .molden / .wfn file):
///  • Mulliken  q_A = Z_A − Σ_{μ∈A} (PS)_μμ
///  • Löwdin    q_A = Z_A − Σ_{μ∈A} (S^½ P S^½)_μμ
///  • Becke     q_A = Z_A − ∫ w_A ρ   (fuzzy-cell numerical integration)
///  • Mayer bond order  B_AB = 2 Σ_{μ∈A, ν∈B} [(PᵅS)_μν (PᵅS)_νμ + (PᵝS)_μν (PᵝS)_νμ]
///  • Wiberg bond index in the Löwdin basis  W_AB = 2 Σ [(S^½PᵅS^½)²_μν + (S^½PᵝS^½)²_μν]
///  • dipole μ = Σ_A Z_A (R_A − O) − Σ_μν P_μν ⟨μ|r − O|ν⟩
/// Densities are built from the occupied MOs (alpha + beta; ROHF from one set) like the surfaces.
public struct WavefunctionAnalysis: Sendable {
    public enum ChargeScheme: String, CaseIterable, Sendable {
        case mulliken, lowdin, becke
        public var title: String {
            switch self { case .mulliken: "Mulliken"; case .lowdin: "Löwdin"; case .becke: "Becke" }
        }
    }

    public enum Stage: String, Sendable {
        case integrals = "AO integrals"
        case density = "Density matrices"
        case lowdin = "Löwdin orthogonalisation"
        case bondOrders = "Bond orders"
        case quadrature = "Numerical integration"
    }

    public struct Frontier: Sendable, Equatable {
        public var label: String        // "α", "β" or "" for restricted
        public var homo: Double?        // Hartree
        public var lumo: Double?
        public var homoIndex: Int?      // 0-based
    }

    public var basisFunctionCount: Int
    public var shellCount: Int
    public var primitiveCount: Int
    public var pureFunctions: Bool
    public var atomicNumbers: [Int]
    /// Nuclear charges used (Z, or Z minus ECP core electrons).
    public var nuclearCharges: [Double]
    /// Core electrons replaced by ECPs, per atom (zero when the basis is all-electron).
    public var ecpCoreElectrons: [Int]
    public var alphaElectrons: Int
    public var betaElectrons: Int
    public var isUnrestricted: Bool
    public var isOpenShell: Bool { alphaElectrons != betaElectrons }
    public var electronCount: Int { alphaElectrons + betaElectrons }
    /// Molecular charge Σ q_A implied by the nuclear charges and electron count.
    public var molecularCharge: Double { nuclearCharges.reduce(0, +) - Double(electronCount) }
    /// Tr(PS): analytic electron count of the density (normalization check).
    public var electronsFromDensity: Double
    /// ∫ρ on a Becke grid (nil if not requested).
    public var integratedElectrons: Double?
    /// Largest |S_μμ − 1| (normalization of the basis functions).
    public var maxNormalizationError: Double
    public var frontier: [Frontier]
    /// <S²> of a UHF determinant (nil for restricted).
    public var spinContamination: Double?

    public var charges: [ChargeScheme: [Double]] = [:]
    /// Spin populations (α − β) per atom, open shells only.
    public var spinPopulations: [ChargeScheme: [Double]] = [:]
    /// Mayer bond orders, nAtoms × nAtoms row-major.
    public var mayerBondOrders: [Double]
    /// Wiberg bond indices in the Löwdin basis (empty if S^½ failed).
    public var wibergBondOrders: [Double]
    /// Mayer total valence V_A = Σ_{B≠A} B_AB.
    public var mayerValences: [Double] {
        let n = atomicNumbers.count
        var v = [Double](repeating: 0, count: n)
        for a in 0..<n {
            var sum = 0.0
            for b in 0..<n where b != a { sum += mayerBondOrders[a * n + b] }
            v[a] = sum
        }
        return v
    }
    /// Dipole moment in atomic units (e·Bohr) and its parts, about `dipoleOrigin` (Bohr).
    public var dipoleAU: Vec3
    public var electronicDipoleAU: Vec3
    public var nuclearDipoleAU: Vec3
    public var dipoleOrigin: Vec3
    public static let debyePerAU = 2.541746473
    public var dipoleDebye: Vec3 { dipoleAU * Self.debyePerAU }

    public var atomCount: Int { atomicNumbers.count }

    public func bondOrder(_ a: Int, _ b: Int, wiberg: Bool = false) -> Double {
        let m = wiberg ? wibergBondOrders : mayerBondOrders
        let n = atomCount
        guard a >= 0, b >= 0, a < n, b < n, m.count == n * n else { return 0 }
        return m[a * n + b]
    }

    /// Atom pairs (a < b) with Mayer bond order ≥ `threshold`.
    public func bondedPairs(threshold: Double = 0.1) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        let n = atomCount
        for a in 0..<n { for b in (a + 1)..<max(n, a + 1) where mayerBondOrders[a * n + b] >= threshold { out.append((a, b)) } }
        return out
    }

    // MARK: Compute

    public struct Options: Sendable {
        /// Molecular charge if known (used to recognise ECP core electrons).
        public var molecularCharge: Int?
        /// Run the Becke-grid integration (electron count check, Becke charges).
        public var numericalIntegration = true
        public var dipoleOrigin: DipoleOrigin = .automatic
        public init(molecularCharge: Int? = nil, numericalIntegration: Bool = true) {
            self.molecularCharge = molecularCharge; self.numericalIntegration = numericalIntegration
        }
    }

    public enum DipoleOrigin: Sendable {
        /// Coordinate origin for neutral molecules (origin-independent), centre of nuclear charge for ions.
        case automatic
        case point(Vec3)
    }

    /// Runs the full analysis. `progress` is called (on the calling thread) as each stage starts; `bar`, if given,
    /// is filled in proportion to the work (the Becke integration, by far the slowest stage, ticks per chunk of grid
    /// points and fills most of it, so the bar only reaches the end when the work does). Returns nil if
    /// `isCancelled` becomes true (checked between stages and inside the integration).
    public static func compute(_ wf: Wavefunction, options: Options = Options(),
                               progress: (@Sendable (Stage) -> Void)? = nil,
                               bar: GridProgress? = nil,
                               isCancelled: (@Sendable () -> Bool)? = nil) -> WavefunctionAnalysis? {
        let cancelled = { isCancelled?() ?? false }
        // Share of the bar where each stage starts; the integration (when run) takes the rest.
        let quad = options.numericalIntegration
        let starts: [Stage: Double] = quad
            ? [.integrals: 0, .density: 0.01, .bondOrders: 0.02, .lowdin: 0.03, .quadrature: 0.14]
            : [.integrals: 0, .density: 0.15, .bondOrders: 0.4, .lowdin: 0.7]
        let order: [Stage] = [.integrals, .density, .bondOrders, .lowdin, .quadrature]
        let progress: @Sendable (Stage) -> Void = { [progress] s in
            progress?(s)
            guard let bar, let from = starts[s] else { return }
            let next = order.drop(while: { $0 != s }).dropFirst().compactMap { starts[$0] }.first ?? 1
            bar.stage(from: from, to: next, units: 1)
        }
        let basis = AnalysisBasis(wf.basis)
        let n = basis.functionCount
        let nAtoms = wf.atomicNumbers.count
        let fAtoms = AOIntegrals.functionAtoms(basis)
        let nA = wf.alphaElectrons, nB = wf.betaElectrons

        progress(.integrals)
        var ints = AOIntegrals.overlapAndDipole(basis)
        var S = ints.s
        ints.s = []
        var normErr = 0.0
        for i in 0..<n { normErr = max(normErr, abs(S[i * n + i] - 1)) }
        if cancelled() { return nil }

        progress(.density)
        // Everything below is written with the occupied orbitals C (rows of m×n matrices, one spin at a time) rather than
        // with n×n density matrices: Pˢ = CᵀC, PˢS = Cᵀ(CS), and there are far fewer occupied orbitals than functions.
        let open = nA != nB
        let two = open || wf.beta != nil   // else the beta set is the alpha one
        func occupied(_ set: MOCoefficients, _ count: Int) -> ([Double], Int) {
            let m = max(0, min(count, set.orbitalCount))
            return (Array(set.coefficients.prefix(m * n)), m)
        }
        let (Ca, mA) = occupied(wf.alpha, nA)
        let (Cb, mB) = two ? occupied(wf.beta ?? wf.alpha, nB) : (Ca, mA)
        /// C S for the orbitals of one spin (S is symmetric).
        func timesOverlap(_ c: [Double], _ m: Int) -> [Double] {
            var out = [Double](repeating: 0, count: m * n)
            PortableLA.gemmParallel(m: m, n: n, k: n, c, S, &out)
            return out
        }
        let CSa = timesOverlap(Ca, mA), CSb = two ? timesOverlap(Cb, mB) : CSa
        let ecp = missingCores(wf, molecularCharge: options.molecularCharge)
        let Zeff = zip(wf.atomicNumbers, ecp).map { Double($0 - $1) }

        // Mulliken.
        /// Σ_{μ∈A} Σ_i x_iμ y_iμ per atom, for m×n matrices.
        func populations(_ x: [Double], _ y: [Double], _ m: Int) -> [Double] {
            var f = [Double](repeating: 0, count: n)
            for i in 0..<m { for mu in 0..<n { f[mu] += x[i * n + mu] * y[i * n + mu] } }
            var pop = [Double](repeating: 0, count: nAtoms)
            for mu in 0..<n where fAtoms[mu] < nAtoms { pop[fAtoms[mu]] += f[mu] }
            return pop
        }
        let mulA = populations(Ca, CSa, mA), mulB = two ? populations(Cb, CSb, mB) : mulA
        let mulPop = zip(mulA, mulB).map { $0 + $1 }
        let trPS = mulPop.reduce(0, +)
        var result = WavefunctionAnalysis(
            basisFunctionCount: n, shellCount: wf.basis.shells.count,
            primitiveCount: wf.basis.shells.reduce(0) { $0 + $1.exponents.count },
            pureFunctions: wf.basis.shells.contains { $0.isPure && $0.angularMomentum >= 2 },
            atomicNumbers: wf.atomicNumbers, nuclearCharges: Zeff, ecpCoreElectrons: ecp,
            alphaElectrons: nA, betaElectrons: nB, isUnrestricted: wf.beta != nil,
            electronsFromDensity: trPS, integratedElectrons: nil, maxNormalizationError: normErr,
            frontier: frontierOrbitals(wf), spinContamination: nil,
            mayerBondOrders: [], wibergBondOrders: [],
            dipoleAU: .zero, electronicDipoleAU: .zero, nuclearDipoleAU: .zero, dipoleOrigin: .zero)
        result.charges[.mulliken] = zip(Zeff, mulPop).map { $0 - $1 }
        if open { result.spinPopulations[.mulliken] = zip(mulA, mulB).map { $0 - $1 } }

        // Dipole.
        var elec = Vec3.zero
        do {
            let P = WavefunctionSurfaces.densityMatrix(wf, spin: .total)
            elec = -Vec3(PortableLA.dot(P, ints.x), PortableLA.dot(P, ints.y), PortableLA.dot(P, ints.z))
            ints.x = []; ints.y = []; ints.z = []
        }
        var nuc = Vec3.zero
        for (z, r) in zip(Zeff, wf.nuclearPositions) { nuc += z * r }
        let totalZ = Zeff.reduce(0, +)
        let origin: Vec3
        switch options.dipoleOrigin {
        case .point(let o): origin = o
        case .automatic: origin = abs(totalZ - trPS) > 0.5 && totalZ > 0 ? nuc / totalZ : .zero
        }
        result.dipoleOrigin = origin
        result.electronicDipoleAU = elec + trPS * origin
        result.nuclearDipoleAU = nuc - totalZ * origin
        result.dipoleAU = result.electronicDipoleAU + result.nuclearDipoleAU
        if cancelled() { return nil }

        // Mayer bond orders: B_AB = 2 Σ [(PαS)μν(PαS)νμ + (PβS)μν(PβS)νμ].
        progress(.bondOrders)
        do {
            let PaS = DenseKernels.product(transposed: Ca, CSa, rows: mA, n: n)
            var B = atomPairSums(PaS, n: n, nAtoms: nAtoms, fAtoms: fAtoms)
            if two {
                let PbS = DenseKernels.product(transposed: Cb, CSb, rows: mB, n: n)
                for (k, v) in atomPairSums(PbS, n: n, nAtoms: nAtoms, fAtoms: fAtoms).enumerated() { B[k] += v }
                result.mayerBondOrders = B.map { 2 * $0 }
            } else {
                result.mayerBondOrders = B.map { 4 * $0 }
            }
        }
        if wf.beta != nil {
            // <S²> = Sz(Sz+1) + Nβ − Σ_ij |⟨i_α|j_β⟩|²
            var tr = 0.0
            if mA > 0 && mB > 0 {
                var o = [Double](repeating: 0, count: mA * mB)
                o.withUnsafeMutableBufferPointer { po in CSa.withUnsafeBufferPointer { pa in Cb.withUnsafeBufferPointer { pb in
                    DenseKernels.product(m: mA, n: mB, k: n, pa.baseAddress!, n, 1, pb.baseAddress!, 1, n, po.baseAddress!, mB, parallel: true)
                } } }
                tr = PortableLA.dot(o, o)
            }
            let sz = Double(nA - nB) / 2
            result.spinContamination = sz * (sz + 1) + Double(nB) - tr
        }
        if cancelled() { return nil }

        // Löwdin.
        progress(.lowdin)
        // S^½ P S^½ = XᵀX with X = C S^½.
        let eigen = SymmetricEigen.decompose(S, n: n)
        S = []
        if cancelled() { return nil }
        if let eigen, let Xa = DenseMatrix.timesSqrt(Ca, rows: mA, eigen, n: n),
           let Xb = two ? DenseMatrix.timesSqrt(Cb, rows: mB, eigen, n: n) : Xa {
            let popA = populations(Xa, Xa, mA), popB = two ? populations(Xb, Xb, mB) : popA
            result.charges[.lowdin] = zip(Zeff, zip(popA, popB)).map { $0 - ($1.0 + $1.1) }
            if open { result.spinPopulations[.lowdin] = zip(popA, popB).map { $0 - $1 } }
            func wiberg(_ x: [Double], _ m: Int) -> [Double] {
                atomPairSums(DenseKernels.symmetricProduct(transposed: x, x, rows: m, n: n), n: n, nAtoms: nAtoms, fAtoms: fAtoms)
            }
            let Wa = wiberg(Xa, mA), Wb = two ? wiberg(Xb, mB) : Wa
            result.wibergBondOrders = zip(Wa, Wb).map { 2 * ($0 + $1) }
        }
        if cancelled() { return nil }

        // Becke fuzzy-cell integration.
        if options.numericalIntegration {
            progress(.quadrature)
            let big = nAtoms > 40 || n > 600
            let nr = big ? 60 : 100
            // The fuzzy-cell partition (atoms² per point) usually outweighs the density itself: most of the bar.
            let q0 = starts[.quadrature]!, split = q0 + (1 - q0) * 0.2
            bar?.stage(from: q0, to: split, units: MolecularQuadrature.shellCount(atoms: nAtoms, radialPoints: nr))
            let q = MolecularQuadrature(nuclei: wf.nuclearPositions, atomicNumbers: wf.atomicNumbers, radialPoints: nr,
                                        thetaPoints: big ? 18 : 26, progress: bar, isCancelled: isCancelled)
            if cancelled() { return nil }
            let ev = OrbitalEvaluator(basis: basis)
            let (o, w) = WavefunctionSurfaces.weightedOrbitals(wf, .total)
            let chunks = OrbitalEvaluator.chunkCount(q.points.count)
            bar?.stage(from: split, to: 1, units: open ? 2 * chunks : chunks)
            let rho = ev.evaluate(.orbitalDensity(orbitals: o, weights: w), atBohr: q.points, progress: bar, isCancelled: isCancelled)
            if cancelled() { return nil }
            result.integratedElectrons = q.integrate(rho)
            result.charges[.becke] = zip(Zeff, q.integratePerAtom(rho)).map { $0 - $1 }
            if open {
                if cancelled() { return nil }
                let (os, ws) = WavefunctionSurfaces.weightedOrbitals(wf, .spin)
                let rs = ev.evaluate(.orbitalDensity(orbitals: os, weights: ws), atBohr: q.points, progress: bar, isCancelled: isCancelled)
                if cancelled() { return nil }
                result.spinPopulations[.becke] = q.integratePerAtom(rs)
            }
        }
        return result
    }

    /// Σ_{μ∈A, ν∈B} M_μν M_νμ per atom pair, with a zero diagonal.
    static func atomPairSums(_ M: [Double], n: Int, nAtoms: Int, fAtoms: [Int]) -> [Double] {
        var B = [Double](repeating: 0, count: nAtoms * nAtoms)
        var functions = [[Int]](repeating: [], count: nAtoms)
        for mu in 0..<n where fAtoms[mu] < nAtoms { functions[fAtoms[mu]].append(mu) }
        B.withUnsafeMutableBufferPointer { b in M.withUnsafeBufferPointer { m in
            DenseKernels.forEach(nAtoms, parallel: n > 200) { a in
                for c in 0..<a {
                    var s = 0.0
                    for mu in functions[a] { for nu in functions[c] { s += m[mu * n + nu] * m[nu * n + mu] } }
                    b[a * nAtoms + c] = s; b[c * nAtoms + a] = s
                }
            }
        } }
        return B
    }

    static func frontierOrbitals(_ wf: Wavefunction) -> [Frontier] {
        func f(_ set: MOCoefficients, _ nOcc: Int, _ label: String) -> Frontier {
            let e = set.energies
            let h = nOcc > 0 && nOcc - 1 < e.count ? e[nOcc - 1] : nil
            let l = nOcc < e.count && nOcc < set.orbitalCount ? e[nOcc] : nil
            return Frontier(label: label, homo: h, lumo: l, homoIndex: nOcc > 0 ? nOcc - 1 : nil)
        }
        if let beta = wf.beta {
            return [f(wf.alpha, wf.alphaElectrons, "α"), f(beta, wf.betaElectrons, "β")]
        }
        if wf.alphaElectrons != wf.betaElectrons {
            // ROHF: singly occupied orbitals are the alpha HOMOs; the beta HOMO is the last doubly occupied one.
            return [f(wf.alpha, wf.alphaElectrons, "α"), f(wf.alpha, wf.betaElectrons, "β")]
        }
        return [f(wf.alpha, wf.alphaElectrons, "")]
    }

    /// HOMO–LUMO gap (Hartree): lowest LUMO minus highest HOMO over the spin sets.
    public var gap: Double? {
        let h = frontier.compactMap(\.homo).max(), l = frontier.compactMap(\.lumo).min()
        guard let h, let l else { return nil }
        return l - h
    }

    /// Core electrons per atom that the wavefunction leaves out: those of effective core potentials (`ecpCores`), or every
    /// core with a valence-only method (xtb), when the electron count says so.
    public static func missingCores(_ wf: Wavefunction, molecularCharge: Int?) -> [Int] {
        let electrons = wf.alphaElectrons + wf.betaElectrons
        let ecp = ecpCores(wf.atomicNumbers, electrons: electrons, molecularCharge: molecularCharge)
        if ecp.contains(where: { $0 > 0 }) { return ecp }
        let cores = wf.atomicNumbers.map(IntrinsicOrbitals.standardCore), sum = cores.reduce(0, +)
        let missing = wf.atomicNumbers.reduce(0, +) - electrons
        guard sum > 0 else { return ecp }
        // Without the charge: the cores exactly, or an ion with many of them (never a small all-electron cation).
        let valenceOnly = molecularCharge.map { missing - $0 == sum } ?? (missing == sum || (sum >= 10 && abs(missing - sum) <= 2))
        return valenceOnly ? cores : ecp
    }

    /// Core electrons replaced by effective core potentials. Wavefunction files rarely say, so this compares the
    /// electron count with Σ Z: a deficit (beyond the molecular charge) on atoms past Kr is attributed to the
    /// standard Stuttgart/def2 small cores (28 for Rb–Xe, 46 for Cs–La, 28 for Ce–Lu, 60 for Hf–Rn and beyond).
    public static func ecpCores(_ z: [Int], electrons: Int, molecularCharge: Int?) -> [Int] {
        let none = Array(repeating: 0, count: z.count)
        let deficit = z.reduce(0, +) - electrons
        guard deficit > 0 else { return none }
        func core(_ zz: Int) -> Int {
            switch zz {
            case 37...54: 28
            case 55...57: 46
            case 58...71: 28
            case 72...: 60
            default: 0
            }
        }
        let cores = z.map(core)
        let total = cores.reduce(0, +)
        guard total > 0 else { return none }
        if let q = molecularCharge { return deficit - total == q ? cores : none }
        // Unknown charge: accept the cores when the leftover is a plausible ionic charge.
        return abs(deficit - total) <= 4 ? cores : none
    }
}
