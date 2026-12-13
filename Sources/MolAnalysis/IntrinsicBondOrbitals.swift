import Foundation
import Accelerate
import MolCore
import MolIO

/// Intrinsic atomic orbitals (IAOs) and intrinsic bond orbitals (IBOs), after G. Knizia, J. Chem. Theory Comput. 9,
/// 4834 (2013), written from the paper's equations.
///
/// The IAOs are a minimal set of atom-centred orbitals that span the occupied space exactly. They are built by
/// projecting a free-atom minimal basis (here STO-3G, which VibeView carries for H–Kr) onto the occupied space and
/// its complement, then orthonormalised. IAO charges are basis-set stable, unlike Mulliken charges.
///
/// The IBOs are the occupied orbitals rotated (2×2 Jacobi sweeps) to maximise Σ_i Σ_A [n_A(i)]^4, where n_A(i) is
/// orbital i's IAO population on atom A. They come out as clean bonds, lone pairs and cores, close to the Lewis
/// picture, and depend little on the basis set.
public enum IntrinsicOrbitals {
    /// The minimal reference basis.
    public static let minimalBasis = "STO-3G"

    /// The IAOs of a wavefunction's occupied space.
    public struct IAOs: Sendable {
        /// AO coefficients of the orthonormal IAOs, n1 × nIAO row-major (column k is IAO k).
        public var coefficients: [Double]
        public var basisCount: Int
        public var count: Int
        /// Atom (0-based) of each IAO.
        public var atoms: [Int]
        /// The occupied orbitals in the IAO basis, nIAO × nOcc row-major (column i is orbital i).
        public var occupied: [Double]
        public var occupiedCount: Int
    }

    /// Why IBOs could not be made.
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case elementNotCovered(Int)
        case noOccupied
        case numerical
        case notSpanned
        public var description: String {
            switch self {
            case .elementNotCovered(let z):
                return "intrinsic orbitals need the \(minimalBasis) minimal basis, which VibeView carries for H–Kr (not \(Elements.symbol(z)))"
            case .noOccupied: return "no occupied orbitals"
            case .numerical: return "the intrinsic atomic orbitals could not be built (near-singular overlap)"
            case .notSpanned: return "the minimal basis can't represent this file's occupied orbitals (unusual core or ECP setup)"
            }
        }
    }

    /// Core electrons a valence-only method or an ECP leaves out for element `z` (noble-gas core; Ga–Kr also the 3d).
    static func standardCore(_ z: Int) -> Int {
        switch z { case ...2: 0; case 3...10: 2; case 11...18: 10; case 19...30: 18; default: 28 }
    }

    /// True when the wavefunction has no core electrons (xtb, ECPs): the electrons missing from Σ Z are closer to the
    /// standard cores than to none (a small charge either way).
    static func isValenceOnly(_ wf: Wavefunction) -> Bool {
        let total = wf.atomicNumbers.reduce(0, +)
        let electrons = wf.alphaElectrons + wf.betaElectrons
        let cores = wf.atomicNumbers.reduce(0) { $0 + standardCore($1) }
        let missing = total - electrons
        return cores > 0 && abs(missing - cores) < abs(missing)
    }

    /// The minimal basis on the wavefunction's atoms (pure d), or the first element it lacks. `valenceOnly` drops each
    /// atom's core shells, tightest first (by mean exponent), until the standard core's electrons are removed.
    static func minimalBasisSet(_ wf: Wavefunction, valenceOnly: Bool = false) -> Result<AnalysisBasis, Failure> {
        guard let lib = StandardBasisLibrary.shells(basis: minimalBasis, atomicNumbers: wf.atomicNumbers) else {
            let have = Set(StandardBasisLibrary.elements(basis: minimalBasis))
            return .failure(.elementNotCovered(wf.atomicNumbers.first { !have.contains($0) } ?? 0))
        }
        var shells: [AnalysisShell] = []
        for (a, list) in lib.enumerated() {
            let c = a < wf.nuclearPositions.count ? wf.nuclearPositions[a] : Vec3(0, 0, 0)
            var keep = Array(list.indices)
            if valenceOnly, a < wf.atomicNumbers.count {
                var core = standardCore(wf.atomicNumbers[a])
                func capacity(_ t: String) -> Int { switch t { case "S": 2; case "P": 6; case "SP": 8; case "D": 10; default: 14 } }
                func tightness(_ k: Int) -> Double {
                    let s = list[k]; let w = s.coefficients.map(abs); let tw = w.reduce(0, +)
                    return tw > 0 ? zip(s.exponents, w).reduce(0) { $0 + $1.0 * $1.1 } / tw : 0
                }
                for k in list.indices.sorted(by: { tightness($0) > tightness($1) }) where core >= capacity(list[k].type) {
                    keep.removeAll { $0 == k }; core -= capacity(list[k].type)
                }
            }
            for k in keep {
                let s = list[k]
                let l: Int = switch s.type { case "S": 0; case "P", "SP": 1; case "D": 2; case "F": 3; default: 4 }
                shells.append(AnalysisShell(center: c, atomIndex: a, l: l, pure: l >= 2, exponents: s.exponents,
                                            coefficients: s.coefficients, spCoefficients: s.type == "SP" ? s.spCoefficients : nil))
            }
        }
        return .success(AnalysisBasis(shells: shells))
    }

    /// IAOs for the occupied orbitals of `spin` (beta falls back to alpha for restricted wavefunctions).
    public static func iaos(_ wf: Wavefunction, spin: WavefunctionSurfaces.Spin = .alpha) -> Result<IAOs, Failure> {
        // The core guess (valence-only or all-electron) decides the minimal basis. If the IAOs it gives don't span the
        // occupied orbitals, the guess was wrong for this file (ECPs on some atoms only, say): try the other one.
        let guess = isValenceOnly(wf)
        let first = iaos(wf, spin: spin, valenceOnly: guess)
        if case .failure(.notSpanned) = first { return iaos(wf, spin: spin, valenceOnly: !guess) }
        return first
    }

    /// IAOs from the minimal basis with or without core shells; `.notSpanned` when they can't represent every occupied
    /// orbital (‖Qᵢ‖² = ⟨φᵢ|P_IAO|φᵢ⟩ below 1).
    static func iaos(_ wf: Wavefunction, spin: WavefunctionSurfaces.Spin, valenceOnly: Bool) -> Result<IAOs, Failure> {
        let set = spin == .beta ? (wf.beta ?? wf.alpha) : wf.alpha
        let n1 = set.basisCount
        let nOcc = spin == .beta ? min(wf.betaElectrons, set.orbitalCount) : min(set.occupiedCount, set.orbitalCount)
        guard n1 > 0, nOcc > 0 else { return .failure(.noOccupied) }
        let minimal: AnalysisBasis
        switch minimalBasisSet(wf, valenceOnly: valenceOnly) { case .success(let b): minimal = b; case .failure(let f): return .failure(f) }
        let big = AnalysisBasis(wf.basis)
        // One overlap over both bases gives S1, S2 and S12 as its blocks.
        let both = AnalysisBasis(shells: big.shells + minimal.shells)
        let nt = both.functionCount, n2 = nt - n1
        guard big.functionCount == n1, n2 > 0 else { return .failure(.numerical) }
        let St = AOIntegrals.overlap(both)
        let S1 = Mat(rows: n1, cols: n1) { St[$0 * nt + $1] }
        let S2 = Mat(rows: n2, cols: n2) { St[(n1 + $0) * nt + n1 + $1] }
        let S12 = Mat(rows: n1, cols: n2) { St[$0 * nt + n1 + $1] }
        let C = Mat(rows: n1, cols: nOcc) { set.coefficients[$1 * n1 + $0] }

        guard let L1 = S1.cholesky(), let L2 = S2.cholesky() else { return .failure(.numerical) }
        let P12 = L1.choleskySolve(S12)                                   // S1⁻¹ S12
        var Ct = L2.choleskySolve(S12.transposed() * C)                  // S2⁻¹ S21 C
        Ct = L1.choleskySolve(S12 * Ct)                                  // S1⁻¹ S12 S2⁻¹ S21 C
        guard let Cto = Ct.orthonormalised(metric: S1) else { return .failure(.numerical) }
        // A = P12 + 2 O Õ P12 − O P12 − Õ P12, with O = C Cᵀ S1, Õ = C̃ C̃ᵀ S1; S1 P12 = S12 keeps it n1 × n2.
        let CtS12 = C.transposed() * S12                                 // nOcc × n2
        let CttS12 = Cto.transposed() * S12
        let CtS1Ct = C.transposed() * (S1 * Cto)                         // nOcc × nOcc
        var A = P12
        A.add(C * (CtS1Ct * CttS12), scale: 2)
        A.add(C * CtS12, scale: -1)
        A.add(Cto * CttS12, scale: -1)
        guard let iao = A.orthonormalised(metric: S1) else { return .failure(.numerical) }
        let occ = iao.transposed() * (S1 * C)                            // nIAO × nOcc
        guard n2 >= nOcc else { return .failure(.notSpanned) }
        for i in 0..<nOcc {
            var norm = 0.0
            for k in 0..<n2 { let q = occ.v[k * nOcc + i]; norm += q * q }
            if norm < 1 - 1e-6 { return .failure(.notSpanned) }
        }
        let atoms = AOIntegrals.functionAtoms(minimal)
        return .success(IAOs(coefficients: iao.v, basisCount: n1, count: n2, atoms: atoms, occupied: occ.v, occupiedCount: nOcc))
    }

    /// IAO populations of orbital columns `q` (nIAO × m) by atom: [orbital][atom].
    static func populations(_ q: [Double], rows: Int, cols: Int, atoms: [Int], atomCount: Int) -> [[Double]] {
        var out = [[Double]](repeating: [Double](repeating: 0, count: atomCount), count: cols)
        for r in 0..<rows where atoms[r] < atomCount { for i in 0..<cols { let v = q[r * cols + i]; out[i][atoms[r]] += v * v } }
        return out
    }

    /// Σ_i Σ_A n_A(i)^p.
    static func objective(_ pops: [[Double]], exponent p: Int) -> Double {
        pops.reduce(0) { t, row in row.reduce(t) { $0 + pow($1, Double(p)) } }
    }

    /// Jacobi angle φ for the pair (i, j) that maximises Σ_A n_A^p (p = 2 or 4) over the 2×2 rotation
    /// i' = cos φ i + sin φ j, j' = −sin φ i + cos φ j. `qii`, `qjj`, `qij` are per-atom sums over IAO pairs.
    static func jacobiAngle(qii: [Double], qjj: [Double], qij: [Double], exponent p: Int) -> (phi: Double, a: Double, b: Double) {
        var a = 0.0, b = 0.0
        for k in qii.indices {
            let ii = qii[k], jj = qjj[k], ij = qij[k]
            if p == 2 {
                a += 4 * ij * ij - (ii - jj) * (ii - jj)
                b += 4 * ij * (ii - jj)
            } else {
                b += 4 * ij * (ii * ii * ii - jj * jj * jj)
                a += -ii * ii * ii * ii - jj * jj * jj * jj + 6 * (ii * ii + jj * jj) * ij * ij + ii * ii * ii * jj + ii * jj * jj * jj
            }
        }
        return (0.25 * atan2(b, -a), a, b)
    }

    /// IBOs of the occupied orbitals of `spin`: the same `OrbitalLocalization.Result` as Pipek–Mezey, with the
    /// populations (`atoms`) being IAO populations.
    public static func intrinsicBondOrbitals(_ wf: Wavefunction, spin: WavefunctionSurfaces.Spin = .alpha, exponent: Int = 4,
                                             maxSweeps: Int = 200, tolerance: Double = 1e-10,
                                             isCancelled: (@Sendable () -> Bool)? = nil) -> Result<OrbitalLocalization.Result, Failure> {
        let ia: IAOs
        switch iaos(wf, spin: spin) { case .success(let x): ia = x; case .failure(let f): return .failure(f) }
        let nI = ia.count, nOcc = ia.occupiedCount, n1 = ia.basisCount
        let nAtoms = max(wf.atomicNumbers.count, (ia.atoms.max() ?? -1) + 1)
        var atomIAOs = [[Int]](repeating: [], count: nAtoms)
        for (k, a) in ia.atoms.enumerated() where a >= 0 && a < nAtoms { atomIAOs[a].append(k) }
        let used = atomIAOs.indices.filter { !atomIAOs[$0].isEmpty }
        // Orbitals as rows of IAO coefficients.
        var Q = (0..<nOcc).map { i in (0..<nI).map { ia.occupied[$0 * nOcc + i] } }
        func pops(_ i: Int) -> [Double] { used.map { a in atomIAOs[a].reduce(0) { $0 + Q[i][$1] * Q[i][$1] } } }
        func objectiveNow() -> Double { (0..<nOcc).reduce(0) { t, i in pops(i).reduce(t) { $0 + pow($1, Double(exponent)) } } }
        let before = objectiveNow()
        var sweeps = 0, converged = nOcc == 1
        var qii = [Double](repeating: 0, count: used.count), qjj = qii, qij = qii
        while !converged && sweeps < maxSweeps {
            if let isCancelled, isCancelled() { return .failure(.numerical) }
            sweeps += 1
            var largest = 0.0
            for i in 0..<nOcc {
                for j in (i + 1)..<nOcc {
                    for (k, a) in used.enumerated() {
                        var ii = 0.0, jj = 0.0, ij = 0.0
                        for m in atomIAOs[a] { let x = Q[i][m], y = Q[j][m]; ii += x * x; jj += y * y; ij += x * y }
                        qii[k] = ii; qjj[k] = jj; qij[k] = ij
                    }
                    let (phi, _, _) = jacobiAngle(qii: qii, qjj: qjj, qij: qij, exponent: exponent)
                    guard abs(phi) > 1e-12 else { continue }
                    largest = max(largest, abs(phi))
                    let c = cos(phi), s = sin(phi)
                    for m in 0..<nI {
                        let x = Q[i][m], y = Q[j][m]
                        Q[i][m] = c * x + s * y; Q[j][m] = -s * x + c * y
                    }
                }
            }
            converged = largest < tolerance.squareRoot() * 1e-2
        }
        let after = objectiveNow()

        // AO coefficients C_i = Σ_k IAO_k Q_ik; ⟨F⟩ from the canonical energies (the IAO basis is orthonormal).
        let set = spin == .beta ? (wf.beta ?? wf.alpha) : wf.alpha
        var out: [OrbitalLocalization.Orbital] = []
        for i in 0..<nOcc {
            var coef = [Double](repeating: 0, count: n1)
            for mu in 0..<n1 {
                var s = 0.0
                for k in 0..<nI { s += ia.coefficients[mu * nI + k] * Q[i][k] }
                coef[mu] = s
            }
            var e = 0.0
            for k in 0..<nOcc {
                var u = 0.0
                for m in 0..<nI { u += ia.occupied[m * nOcc + k] * Q[i][m] }
                e += u * u * (k < set.energies.count ? set.energies[k] : 0)
            }
            var p = zip(used, pops(i)).map { (atom: $0.0, population: $0.1) }
            p.sort { $0.population > $1.population }
            out.append(.init(coefficients: coef, energy: e, atoms: Array(p.prefix(4)), label: ""))
        }
        out.sort { $0.energy < $1.energy }
        OrbitalLocalization.label(&out, atomicNumbers: wf.atomicNumbers)
        var newSet = set
        for (i, o) in out.enumerated() {
            for mu in 0..<n1 { newSet.coefficients[i * n1 + mu] = o.coefficients[mu] }
            if i < newSet.energies.count { newSet.energies[i] = o.energy }
        }
        var w = wf
        if spin == .beta, wf.beta != nil { w.beta = newSet } else { w.alpha = newSet }
        return .success(.init(orbitals: out, sweeps: sweeps, converged: converged, objectiveBefore: before, objectiveAfter: after, wavefunction: w))
    }

    /// IAO partial charges q_A = Z_A − Σ_spin Σ_i n_A(i) (restricted: twice the alpha populations); for valence-only
    /// wavefunctions (xtb, ECPs) Z_A less the core.
    public static func charges(_ wf: Wavefunction) -> Result<[Double], Failure> {
        let valence = isValenceOnly(wf)
        var q = wf.atomicNumbers.map { Double($0 - (valence ? standardCore($0) : 0)) }
        let spins: [(WavefunctionSurfaces.Spin, Double)] = wf.beta == nil && wf.betaElectrons == wf.alphaElectrons
            ? [(.alpha, 2)] : [(.alpha, 1), (.beta, 1)]
        for (s, w) in spins {
            let ia: IAOs
            switch iaos(wf, spin: s) { case .success(let x): ia = x; case .failure(let f): return .failure(f) }
            let p = populations(ia.occupied, rows: ia.count, cols: ia.occupiedCount, atoms: ia.atoms, atomCount: q.count)
            for row in p { for a in row.indices { q[a] -= w * row[a] } }
        }
        return .success(q)
    }
}

/// Row-major dense matrix with the few operations the IAO construction needs (CBLAS products, Cholesky solves,
/// symmetric orthonormalisation).
struct Mat {
    var rows: Int, cols: Int
    var v: [Double]
    init(rows: Int, cols: Int, v: [Double]) { self.rows = rows; self.cols = cols; self.v = v }
    init(rows: Int, cols: Int, _ f: (Int, Int) -> Double) {
        self.rows = rows; self.cols = cols
        var a = [Double](repeating: 0, count: rows * cols)
        for r in 0..<rows { for c in 0..<cols { a[r * cols + c] = f(r, c) } }
        v = a
    }
    func transposed() -> Mat { Mat(rows: cols, cols: rows) { v[$1 * cols + $0] } }
    static func * (a: Mat, b: Mat) -> Mat {
        precondition(a.cols == b.rows)
        var c = [Double](repeating: 0, count: a.rows * b.cols)
        if a.rows > 0 && b.cols > 0 && a.cols > 0 {
            cblas_dgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(a.rows), Int32(b.cols), Int32(a.cols), 1,
                        a.v, Int32(a.cols), b.v, Int32(b.cols), 0, &c, Int32(b.cols))
        }
        return Mat(rows: a.rows, cols: b.cols, v: c)
    }
    mutating func add(_ b: Mat, scale: Double) { for k in v.indices { v[k] += scale * b.v[k] } }

    /// Lower-triangular L with L Lᵀ = self (symmetric positive definite), nil if not positive definite.
    func cholesky() -> Mat? {
        let n = rows
        var L = [Double](repeating: 0, count: n * n)
        for j in 0..<n {
            var d = v[j * n + j]
            for k in 0..<j { d -= L[j * n + k] * L[j * n + k] }
            guard d > 1e-14 else { return nil }
            let ljj = d.squareRoot()
            L[j * n + j] = ljj
            for i in (j + 1)..<n {
                var s = v[i * n + j]
                for k in 0..<j { s -= L[i * n + k] * L[j * n + k] }
                L[i * n + j] = s / ljj
            }
        }
        return Mat(rows: n, cols: n, v: L)
    }

    /// X with (L Lᵀ) X = B, self being the Cholesky factor L.
    func choleskySolve(_ b: Mat) -> Mat {
        let n = rows, m = b.cols
        var x = b.v
        // L y = b (forward), then Lᵀ x = y (backward), all right-hand sides at once.
        for i in 0..<n {
            for k in 0..<i { let l = v[i * n + k]; if l != 0 { for c in 0..<m { x[i * m + c] -= l * x[k * m + c] } } }
            let d = v[i * n + i]; for c in 0..<m { x[i * m + c] /= d }
        }
        for i in stride(from: n - 1, through: 0, by: -1) {
            for k in (i + 1)..<n { let l = v[k * n + i]; if l != 0 { for c in 0..<m { x[i * m + c] -= l * x[k * m + c] } } }
            let d = v[i * n + i]; for c in 0..<m { x[i * m + c] /= d }
        }
        return Mat(rows: n, cols: m, v: x)
    }

    /// Columns made orthonormal under `metric` symmetrically: X (Xᵀ S X)^{-1/2}.
    func orthonormalised(metric s: Mat) -> Mat? {
        let g = transposed() * (s * self)
        guard let r = DenseMatrix.sqrtAndInverseSqrt(g.v, n: g.rows) else { return nil }
        return self * Mat(rows: g.rows, cols: g.rows, v: r.invSqrt)
    }
}
