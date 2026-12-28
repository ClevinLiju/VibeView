import Foundation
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
        let used = atomIAOs.indices.filter { !atomIAOs[$0].isEmpty }, nu = used.count
        // Orbitals as rows of IAO coefficients (nOcc × nI), the IAOs of each atom together: used atom k has ranges[k].
        let order = used.flatMap { atomIAOs[$0] }
        var ranges: [Range<Int>] = [], at = 0
        for a in used { ranges.append(at..<(at + atomIAOs[a].count)); at += atomIAOs[a].count }
        guard order.count == nI else { return .failure(.numerical) }
        var Q = [Double](repeating: 0, count: nOcc * nI)
        for i in 0..<nOcc { for (k, m) in order.enumerated() { Q[i * nI + k] = ia.occupied[m * nOcc + i] } }
        // n_A(i) per orbital, renewed at every sweep and kept up to date by the rotations.
        var pop = [Double](repeating: 0, count: nOcc * nu)
        func populations() {
            Q.withUnsafeBufferPointer { q in
                for i in 0..<nOcc { for (k, r) in ranges.enumerated() {
                    let x = q.baseAddress! + i * nI + r.lowerBound
                    pop[i * nu + k] = DenseKernels.dot(x, x, r.count)
                } }
            }
        }
        func objectiveNow() -> Double { pop.reduce(0) { $0 + pow($1, Double(exponent)) } }
        populations()
        let before = objectiveNow()
        var sweeps = 0, converged = nOcc == 1
        var qii = [Double](repeating: 0, count: nu), qjj = qii, qij = qii
        while !converged && sweeps < maxSweeps {
            if let isCancelled, isCancelled() { return .failure(.numerical) }
            sweeps += 1
            var largest = 0.0
            Q.withUnsafeMutableBufferPointer { qb in
                for i in 0..<nOcc {
                    let x = qb.baseAddress! + i * nI
                    for j in (i + 1)..<max(nOcc, i + 1) {
                        let y = qb.baseAddress! + j * nI
                        for (k, r) in ranges.enumerated() {
                            qii[k] = pop[i * nu + k]; qjj[k] = pop[j * nu + k]
                            qij[k] = DenseKernels.dot(x + r.lowerBound, y + r.lowerBound, r.count)
                        }
                        let (phi, _, _) = jacobiAngle(qii: qii, qjj: qjj, qij: qij, exponent: exponent)
                        guard abs(phi) > 1e-12 else { continue }
                        largest = max(largest, abs(phi))
                        let c = cos(phi), s = sin(phi)
                        DenseKernels.rotate(x, y, c, s, nI)
                        for k in 0..<nu {
                            let t = 2 * c * s * qij[k]
                            pop[i * nu + k] = c * c * qii[k] + s * s * qjj[k] + t
                            pop[j * nu + k] = s * s * qii[k] + c * c * qjj[k] - t
                        }
                    }
                }
            }
            populations()
            converged = largest < tolerance.squareRoot() * 1e-2
        }
        let after = objectiveNow()

        // AO coefficients C_i = Σ_k IAO_k Q_ik; ⟨F⟩ from the canonical energies (the IAO basis is orthonormal).
        let set = spin == .beta ? (wf.beta ?? wf.alpha) : wf.alpha
        var rows = [Double](repeating: 0, count: nOcc * nI)   // back in the order of the IAOs
        for i in 0..<nOcc { for (k, m) in order.enumerated() { rows[i * nI + m] = Q[i * nI + k] } }
        let coefficients = Mat(rows: nOcc, cols: nI, v: rows) * Mat(rows: n1, cols: nI, v: ia.coefficients).transposed()
        let U = Mat(rows: nOcc, cols: nI, v: rows) * Mat(rows: nI, cols: nOcc, v: ia.occupied)
        var out: [OrbitalLocalization.Orbital] = []
        for i in 0..<nOcc {
            var e = 0.0
            for k in 0..<nOcc { let u = U.v[i * nOcc + k]; e += u * u * (k < set.energies.count ? set.energies[k] : 0) }
            var p = used.enumerated().map { (atom: $0.element, population: pop[i * nu + $0.offset]) }
            p.sort { $0.population > $1.population }
            out.append(.init(coefficients: Array(coefficients.v[(i * n1)..<((i + 1) * n1)]), energy: e, atoms: Array(p.prefix(4)), label: ""))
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

/// Row-major dense matrix with the few operations the IAO construction needs (products, Cholesky solves,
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
            PortableLA.gemmParallel(m: a.rows, n: b.cols, k: a.cols, a.v, b.v, &c)
        }
        return Mat(rows: a.rows, cols: b.cols, v: c)
    }
    mutating func add(_ b: Mat, scale: Double) { for k in v.indices { v[k] += scale * b.v[k] } }

    /// Lower-triangular L with L Lᵀ = self (symmetric positive definite), nil if not positive definite. Blocked: a panel
    /// of 64 columns at a time, then one packed product updates the rest.
    func cholesky() -> Mat? {
        let n = rows, nb = 64
        var L = v
        let ok = L.withUnsafeMutableBufferPointer { b -> Bool in
            guard let l = b.baseAddress else { return true }
            var p = 0
            while p < n {
                let e = min(p + nb, n)
                for j in p..<e {
                    let rj = l + j * n + p
                    let d = l[j * n + j] - DenseKernels.dot(rj, rj, j - p)
                    guard d > 1e-14 else { return false }
                    let ljj = d.squareRoot()
                    l[j * n + j] = ljj
                    for i in (j + 1)..<max(e, j + 1) { l[i * n + j] = (l[i * n + j] - DenseKernels.dot(l + i * n + p, rj, j - p)) / ljj }
                }
                let below = n - e, chunk = 32
                DenseKernels.forEach((below + chunk - 1) / chunk, parallel: below > 200) { t in
                    for i in (e + t * chunk)..<min(n, e + (t + 1) * chunk) {
                        let ri = l + i * n + p
                        for j in p..<e { ri[j - p] = (ri[j - p] - DenseKernels.dot(ri, l + j * n + p, j - p)) / l[j * n + j] }
                    }
                }
                DenseKernels.product(m: below, n: below, k: e - p, l + e * n + p, n, 1, l + e * n + p, 1, n, l + e * n + e, n,
                                     alpha: -1, accumulate: true, lower: true, parallel: true)
                p = e
            }
            for i in 0..<n { for j in (i + 1)..<max(n, i + 1) { l[i * n + j] = 0 } }
            return true
        }
        return ok ? Mat(rows: n, cols: n, v: L) : nil
    }

    /// X with (L Lᵀ) X = B, self being the Cholesky factor L.
    func choleskySolve(_ b: Mat) -> Mat {
        let n = rows, m = b.cols, nb = 64
        var x = b.v
        guard n > 0, m > 0 else { return Mat(rows: n, cols: m, v: x) }
        x.withUnsafeMutableBufferPointer { xb in v.withUnsafeBufferPointer { lb in
            let x = xb.baseAddress!, l = lb.baseAddress!
            // L y = b (forward), then Lᵀ x = y (backward), all right-hand sides at once, 64 unknowns at a time.
            var p = 0
            while p < n {
                let e = min(p + nb, n)
                for i in p..<e {
                    for k in p..<i { DenseKernels.axpy(-l[i * n + k], x + k * m, x + i * m, m) }
                    let d = l[i * n + i]; for c in 0..<m { x[i * m + c] /= d }
                }
                DenseKernels.product(m: n - e, n: m, k: e - p, l + e * n + p, n, 1, x + p * m, m, 1, x + e * m, m,
                                     alpha: -1, accumulate: true, parallel: true)
                p = e
            }
            var e = n
            while e > 0 {
                let p = max(0, e - nb)
                for i in Swift.stride(from: e - 1, through: p, by: -1) {
                    for k in (i + 1)..<max(e, i + 1) { DenseKernels.axpy(-l[k * n + i], x + k * m, x + i * m, m) }
                    let d = l[i * n + i]; for c in 0..<m { x[i * m + c] /= d }
                }
                DenseKernels.product(m: p, n: m, k: e - p, l + p * n, 1, n, x + p * m, m, 1, x, m,
                                     alpha: -1, accumulate: true, parallel: true)
                e = p
            }
        } }
        return Mat(rows: n, cols: m, v: x)
    }

    /// Columns made orthonormal under `metric` symmetrically: X (Xᵀ S X)^{-1/2}.
    func orthonormalised(metric s: Mat) -> Mat? {
        let g = transposed() * (s * self)
        guard let r = DenseMatrix.sqrtAndInverseSqrt(g.v, n: g.rows) else { return nil }
        return self * Mat(rows: g.rows, cols: g.rows, v: r.invSqrt)
    }
}
