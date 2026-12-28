import Foundation
import MolSIMD
import MolCore
import MolIO

/// Molecular electrostatic potential V(C) = Σ_A Z_A/|R_A − C| − Σ_μν P_μν ⟨χ_μ| 1/|r − C| |χ_ν⟩ (Hartree/e),
/// with the electronic part from exact nuclear-attraction integrals (McMurchie–Davidson Hermite expansion,
/// Boys function from a Taylor-interpolated table). Primitive-pair Hermite densities are contracted with the
/// density matrix once, so each evaluation point costs Σ_pairs O(L³).
///
/// Large molecules: the pairs are gathered in clusters (by place and by how far they spread). Where a point lies outside
/// every charge cloud of a cluster and far from it compared with its size, the cluster acts through its multipole
/// expansion (Cartesian, to order 10; the error is below 1e-6 a.u. in total). Points are taken four at a time.
public struct ElectrostaticPotential: Sendable {
    typealias V4 = SIMD4<Double>
    struct PairTerm: Sendable {
        var p: Double
        var x: Double, y: Double, z: Double
        var L: Int32
        /// First of its Hermite density values in `density` (order of `HermiteSteps`).
        var first: Int32
    }
    struct Cluster: Sendable {
        var x: Double, y: Double, z: Double
        /// Distance of its outermost pair centre, and the distance beyond which its widest charge cloud is a point.
        var radius: Double, reach: Double
        var terms: Range<Int>
        /// First of its multipole moments in `moments`; −1 when the pairs are always summed one by one.
        var moments: Int
    }
    let pairs: [PairTerm]
    let density: [Double]
    let clusters: [Cluster]
    let moments: [Double]
    let nuclei: [(Double, Vec3)]
    /// Largest angular momentum of a pair.
    private let highest: Int

    /// Order of the multipole expansions, and how many cluster radii away a point must be.
    static let order = 10, separation = 4.5
    /// Pairs from which clusters pay.
    static let clusterFrom = 3000

    /// Builds the evaluator from a total density matrix (full n×n, AO basis of `basis`).
    public init(basis: AnalysisBasis, densityMatrix P: [Double], nuclearCharges: [Double], nuclearPositions: [Vec3] /*Bohr*/) {
        self.init(basis: basis, densityMatrix: P, nuclearCharges: nuclearCharges, nuclearPositions: nuclearPositions, clusterFrom: Self.clusterFrom)
    }

    init(basis: AnalysisBasis, densityMatrix P: [Double], nuclearCharges: [Double], nuclearPositions: [Vec3], clusterFrom: Int) {
        nuclei = Array(zip(nuclearCharges, nuclearPositions))
        let (subs, n) = AOIntegrals.subShells(basis)
        // Per first shell, in parallel; joined in order.
        var parts = [(terms: [PairTerm], density: [Double])](repeating: ([], []), count: subs.count)
        parts.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out.baseAddress   // each thread writes only the slots of its own shells
            DispatchQueue.concurrentPerform(iterations: subs.count) { a in
                out![a] = Self.terms(subs, a, P, n)
            }
        }
        var terms: [PairTerm] = [], values: [Double] = []
        terms.reserveCapacity(parts.reduce(0) { $0 + $1.terms.count }); values.reserveCapacity(parts.reduce(0) { $0 + $1.density.count })
        for k in parts.indices {
            let shift = Int32(values.count)
            for var t in parts[k].terms { t.first += shift; terms.append(t) }
            values += parts[k].density
            parts[k] = ([], [])
        }
        density = values
        highest = terms.reduce(0) { max($0, Int($1.L)) }
        (pairs, clusters, moments) = Self.cluster(terms, values, from: clusterFrom)
    }

    /// Hermite densities of the primitive pairs of sub-shell `a` with those from `a` on.
    private static func terms(_ subs: [AOIntegrals.SubShell], _ a: Int, _ P: [Double], _ n: Int) -> (terms: [PairTerm], density: [Double]) {
        var terms: [PairTerm] = [], values: [Double] = []
        let A = subs[a]
        let diffuseA = A.exps.min() ?? 0
        for b in a..<subs.count {
            let B = subs[b]
            let AB = A.center - B.center
            let ab2 = simd_length_squared(AB)
            let diffuseB = B.exps.min() ?? 0
            if diffuseA * diffuseB / (diffuseA + diffuseB) * ab2 > 60 { continue }
            // Q = W_Aᵀ P_AB W_B  (nmA × nmB)
            let nmA = A.mono.count, nmB = B.mono.count
            var Q = [Double](repeating: 0, count: nmA * nmB)
            var anyQ = false
            for mu in 0..<A.nf { for nu in 0..<B.nf {
                let pv = P[(A.off + mu) * n + B.off + nu]
                if pv == 0 { continue }
                for k in 0..<nmA {
                    let wa = A.w[mu * nmA + k]; if wa == 0 { continue }
                    for k2 in 0..<nmB {
                        let wb = B.w[nu * nmB + k2]; if wb == 0 { continue }
                        Q[k * nmB + k2] += pv * wa * wb; anyQ = true
                    }
                }
            } }
            guard anyQ else { continue }
            let factor = a == b ? 1.0 : 2.0
            let L = A.l + B.l
            let steps = HermiteSteps.of(L)
            for (i, ea) in A.exps.enumerated() {
                for (j, eb) in B.exps.enumerated() {
                    let p = ea + eb
                    let mu = ea * eb / p
                    let pref = exp(-mu * ab2)
                    let coef = factor * A.d[i] * B.d[j] * 2 * Double.pi / p
                    if abs(coef * pref) < 1e-14 { continue }
                    let Pc = (ea * A.center + eb * B.center) / p
                    let Ex = hermiteETable(A.l, B.l, p, Pc.x - A.center.x, Pc.x - B.center.x, mu, AB.x)
                    let Ey = hermiteETable(A.l, B.l, p, Pc.y - A.center.y, Pc.y - B.center.y, mu, AB.y)
                    let Ez = hermiteETable(A.l, B.l, p, Pc.z - A.center.z, Pc.z - B.center.z, mu, AB.z)
                    let L1 = L + 1, first = values.count
                    values += repeatElement(0, count: steps.count)
                    for (k, ma) in A.mono.enumerated() {
                        for (k2, mb) in B.mono.enumerated() {
                            let q = Q[k * nmB + k2]; if q == 0 { continue }
                            let s = q * coef
                            for t in 0...(ma.0 + mb.0) {
                                let ex = Ex[(ma.0 * (B.l + 1) + mb.0) * L1 + t]; if ex == 0 { continue }
                                for u in 0...(ma.1 + mb.1) {
                                    let ey = Ey[(ma.1 * (B.l + 1) + mb.1) * L1 + u]; if ey == 0 { continue }
                                    for v in 0...(ma.2 + mb.2) {
                                        let ez = Ez[(ma.2 * (B.l + 1) + mb.2) * L1 + v]
                                        values[first + HermiteSteps.index(t, u, v)] += s * ex * ey * ez
                                    }
                                }
                            }
                        }
                    }
                    // |R_tuv| ≤ (2p)^{s/2} s! for s = t + u + v: pairs that can't reach 1e-13 are left out.
                    var most = 0.0, scale = 1.0, at = first
                    for s in 0...L {
                        if s > 0 { scale *= (2 * p).squareRoot() * Double(s) }
                        for _ in 0..<((s + 1) * (s + 2) / 2) { most += abs(values[at]) * scale; at += 1 }
                    }
                    if most < 1e-13 { values.removeLast(steps.count); continue }
                    terms.append(PairTerm(p: p, x: Pc.x, y: Pc.y, z: Pc.z, L: Int32(L), first: Int32(first)))
                }
            }
        }
        return (terms, values)
    }

    /// Squared-distance factor beyond which a pair's cloud acts as a point (erfc(√28) ≈ 7e-14).
    private static let pointLike = 28.0

    /// Sorts the pairs into cells of 1.6 Bohr and by how far they spread, and forms the multipole moments
    /// M_α = Σ_tuv D_tuv ½√(π/p) · δ^{α−tuv}/(α−tuv)! (δ from the cluster's centre c to the pair), so that the cluster's potential is Σ_α M_α ∂^α (1/|c − C|).
    private static func cluster(_ terms: [PairTerm], _ values: [Double], from least: Int) -> ([PairTerm], [Cluster], [Double]) {
        guard terms.count >= least, terms.count > 0 else {
            return (terms, terms.isEmpty ? [] : [Cluster(x: 0, y: 0, z: 0, radius: 0, reach: .infinity, terms: 0..<terms.count, moments: -1)], [])
        }
        let edge = 1.6
        func spread(_ p: Double) -> Int { p >= 3.1 ? 0 : p >= 1.24 ? 1 : p >= 0.56 ? 2 : p >= 0.28 ? 3 : 4 }
        struct Key: Hashable { var i: Int32, j: Int32, k: Int32, s: Int32 }
        var number: [Key: Int] = [:], members: [[Int32]] = []
        for (t, e) in terms.enumerated() {
            let key = Key(i: Int32((e.x / edge).rounded(.down)), j: Int32((e.y / edge).rounded(.down)), k: Int32((e.z / edge).rounded(.down)), s: Int32(spread(e.p)))
            if let c = number[key] { members[c].append(Int32(t)) } else { number[key] = members.count; members.append([Int32(t)]) }
        }
        var sorted: [PairTerm] = [], clusters: [Cluster] = []
        sorted.reserveCapacity(terms.count)
        var expanded = 0
        let steps = HermiteSteps.of(order)
        for list in members {
            let first = sorted.count
            var lo = Vec3(repeating: .infinity), hi = -lo, least = Double.infinity, cost = 0
            for t in list {
                let e = terms[Int(t)], c = Vec3(e.x, e.y, e.z)
                lo = simd_min(lo, c); hi = simd_max(hi, c); least = min(least, e.p)
                cost += HermiteSteps.of(Int(e.L)).steps.count + 15
                sorted.append(e)
            }
            let c = 0.5 * (lo + hi)
            var radius = 0.0
            for t in first..<sorted.count { radius = max(radius, simd_length(Vec3(sorted[t].x, sorted[t].y, sorted[t].z) - c)) }
            // An expansion costs about as much as its steps: a few small pairs are quicker one by one.
            let worth = cost > steps.steps.count
            clusters.append(Cluster(x: c.x, y: c.y, z: c.z, radius: radius, reach: (pointLike / least).squareRoot(),
                                    terms: first..<sorted.count, moments: worth ? expanded * steps.count : -1))
            if worth { expanded += 1 }
        }
        var moments = [Double](repeating: 0, count: expanded * steps.count)
        moments.withUnsafeMutableBufferPointer { mb in
            nonisolated(unsafe) let m = mb.baseAddress   // each cluster has moments of its own
            DispatchQueue.concurrentPerform(iterations: clusters.count) { [clusters, sorted] ci in
                let c = clusters[ci]
                guard c.moments >= 0, let m else { return }
                let out = m + c.moments
                // δ^k / k! per axis.
                var fx = [Double](repeating: 1, count: order + 1), fy = fx, fz = fx
                for e in sorted[c.terms] {
                    for k in 1...order {
                        fx[k] = fx[k - 1] * (e.x - c.x) / Double(k); fy[k] = fy[k - 1] * (e.y - c.y) / Double(k); fz[k] = fz[k - 1] * (e.z - c.z) / Double(k)
                    }
                    let L = Int(e.L), f = 0.5 * (Double.pi / e.p).squareRoot()
                    for t in 0...L { for u in 0...(L - t) { for v in 0...(L - t - u) {
                        let d = values[Int(e.first) + HermiteSteps.index(t, u, v)] * f
                        if d == 0 || t + u + v > order { continue }
                        for i in t...(order - u - v) { for j in u...(order - i - v) {
                            let g = d * fx[i - t] * fy[j - u]
                            for k in v...(order - i - j) { out[HermiteSteps.index(i, j, k)] += g * fz[k - v] }
                        } }
                    } } }
                }
            }
        }
        return (sorted, clusters, moments)
    }

    /// From a wavefunction: total density from occupied MOs (alpha + beta). Core electrons that an effective core potential
    /// or a valence-only method leaves out are taken off the nuclear charges.
    public init(wavefunction wf: Wavefunction) {
        let basis = AnalysisBasis(wf.basis)
        let P = WavefunctionSurfaces.densityMatrix(wf, spin: .total)
        let cores = WavefunctionAnalysis.missingCores(wf, molecularCharge: nil)
        self.init(basis: basis, densityMatrix: P, nuclearCharges: zip(wf.atomicNumbers, cores).map { Double($0 - $1) },
                  nuclearPositions: wf.nuclearPositions)
    }

    /// Hermite expansion coefficients E^{ij}_t for one Cartesian direction, flattened [i][j][t] with t ≤ la+lb.
    func hermiteE(_ la: Int, _ lb: Int, _ p: Double, _ xpa: Double, _ xpb: Double, _ mu: Double, _ xab: Double) -> [Double] {
        hermiteETable(la, lb, p, xpa, xpb, mu, xab)
    }

    /// Potential at points given in Bohr. Once `isCancelled` is true the remaining values are left at zero.
    public func evaluate(atBohr points: [Vec3], isCancelled: (@Sendable () -> Bool)? = nil) -> [Double] {
        let total = points.count
        var out = [Double](repeating: 0, count: total)
        guard total > 0 else { return out }
        // Compact batches, so that near and far clusters are told apart once per batch.
        let chunk = 64, group = 32 * chunk
        var order = [Int32](unsafeUninitializedCapacity: total) { b, n in for i in 0..<total { b[i] = Int32(i) }; n = total }
        points.withUnsafeBufferPointer { pb in order.withUnsafeMutableBufferPointer { ib in out.withUnsafeMutableBufferPointer { ob in
            // Shared with the threads: each writes only its own group or chunk of points, and concurrentPerform waits for all of them.
            nonisolated(unsafe) let pts = pb.baseAddress!, index = ib.baseAddress!, optr = ob.baseAddress!
            DispatchQueue.concurrentPerform(iterations: (total + group - 1) / group) { g in
                PointOrder.compact(pts, UnsafeMutableBufferPointer(start: index + g * group, count: min(group, total - g * group)), chunk: chunk)
            }
            DispatchQueue.concurrentPerform(iterations: (total + chunk - 1) / chunk) { c in
                if isCancelled?() == true { return }
                let id = index + c * chunk
                batch(pts, id, min(chunk, total - c * chunk), optr)
            }
        } } }
        return out
    }

    /// Potential at points given in Å (e.g. mesh vertices).
    public func evaluate(atAngstrom points: [SIMD3<Float>], isCancelled: (@Sendable () -> Bool)? = nil) -> [Double] {
        evaluate(atBohr: points.map { SIMD3<Double>($0) * PhysConst.angstromToBohr }, isCancelled: isCancelled)
    }

    /// Lowest and highest of `values` at the vertices of a density surface. Vertices within 0.3 Å of a nucleus don't count:
    /// with an effective core potential the valence density has a hole there, and the surface a speck around the nucleus,
    /// where the potential says nothing about the molecule. (No outer surface comes that close, except around a bare proton:
    /// then all vertices count.)
    public func extremes(_ values: [Double], atAngstrom points: [SIMD3<Float>]) -> (min: Double, max: Double)? {
        let limit2 = pow(0.3 * PhysConst.angstromToBohr, 2)
        var lo = Double.infinity, hi = -Double.infinity
        for (v, p) in zip(values, points) {
            let r = SIMD3<Double>(p) * PhysConst.angstromToBohr
            if nuclei.contains(where: { simd_length_squared($0.1 - r) < limit2 }) { continue }
            lo = Swift.min(lo, v); hi = Swift.max(hi, v)
        }
        if lo <= hi { return (lo, hi) }
        guard let a = values.min(), let b = values.max() else { return nil }
        return (a, b)
    }

    /// The potential at up to 64 points close together.
    private func batch(_ pts: UnsafePointer<Vec3>, _ id: UnsafePointer<Int32>, _ n: Int, _ out: UnsafeMutablePointer<Double>) {
        let quads = (n + 3) / 4
        var lo = pts[Int(id[0])], hi = lo
        var xs = [V4](repeating: .zero, count: quads), ys = xs, zs = xs, sum = xs
        for q in 0..<quads { for l in 0..<4 {
            let p = pts[Int(id[min(n - 1, 4 * q + l)])]
            xs[q][l] = p.x; ys[q][l] = p.y; zs[q][l] = p.z
            lo = simd_min(lo, p); hi = simd_max(hi, p)
        } }
        let mid = 0.5 * (lo + hi), size = 0.5 * simd_length(hi - lo)
        let far = HermiteSteps.of(Self.order)
        let work = UnsafeMutablePointer<V4>.allocate(capacity: max(far.size, HermiteSteps.of(highest).size))
        let F = UnsafeMutablePointer<V4>.allocate(capacity: max(highest, Self.order) + 1)
        defer { work.deallocate(); F.deallocate() }
        density.withUnsafeBufferPointer { db in moments.withUnsafeBufferPointer { mb in pairs.withUnsafeBufferPointer { pb in
            for c in clusters {
                let away = simd_length(Vec3(c.x, c.y, c.z) - mid) - size
                if c.moments >= 0, away - c.radius >= c.reach, away >= Self.separation * c.radius {
                    // ∂^α (1/r) by the same recursion, from (−1)^m (2m − 1)!! / r^{2m + 1}.
                    let m = mb.baseAddress! + c.moments
                    for q in 0..<quads {
                        let x = c.x - xs[q], y = c.y - ys[q], z = c.z - zs[q]
                        let inv2 = 1 / (x * x + y * y + z * z)
                        var f = inv2.squareRoot()
                        for k in 0...Self.order { F[k] = f; f = f * inv2 * (-Double(2 * k + 1)) }
                        sum[q] += far.sum(m, x, y, z, F, work)
                    }
                    continue
                }
                for t in c.terms {
                    let e = pb[t], L = Int(e.L)
                    let steps = HermiteSteps.of(L), d = db.baseAddress! + Int(e.first)
                    for q in 0..<quads {
                        let x = e.x - xs[q], y = e.y - ys[q], z = e.z - zs[q]
                        Boys.values4(L, e.p * (x * x + y * y + z * z), F)
                        var f = 1.0
                        for k in 0..<L { f *= -2 * e.p; F[k + 1] *= f }
                        sum[q] += steps.sum(d, x, y, z, F, work)
                    }
                }
            }
        } } }
        for k in 0..<n {
            let C = pts[Int(id[k])]
            var v = 0.0
            for (z, R) in nuclei { let d = simd_length(R - C); if d > 1e-8 { v += z / d } }
            out[Int(id[k])] = v - sum[k / 4][k % 4]
        }
    }
}

/// The Hermite integrals R_tuv with t + u + v ≤ L, from R⁽ᵐ⁾₀₀₀ (McMurchie & Davidson, J. Comput. Phys. 26, 218 (1978)):
///   R⁽ᵐ⁾_{t+1,u,v} = X R⁽ᵐ⁺¹⁾_{tuv} + t R⁽ᵐ⁺¹⁾_{t−1,u,v}
/// written out once per L as a list of steps.
final class HermiteSteps: Sendable {
    struct Step { var to: Int32, from: Int32, before: Int32, axis: Int32; var factor: Double }
    let L: Int
    /// Values R_tuv (order of `index`), and all intermediate values.
    let count: Int, size: Int
    let steps: [Step]

    static let all: [HermiteSteps] = (0...16).map(HermiteSteps.init)
    @inline(__always) static func of(_ L: Int) -> HermiteSteps { all[L] }

    /// Place of (t, u, v): by t + u + v, then u + v, then v.
    @inline(__always) static func index(_ t: Int, _ u: Int, _ v: Int) -> Int {
        let s = t + u + v, w = u + v
        return s * (s + 1) * (s + 2) / 6 + w * (w + 1) / 2 + v
    }

    private init(_ L: Int) {
        self.L = L
        let n = (L + 1) * (L + 2) * (L + 3) / 6
        count = n
        size = n * (L + 1)
        var list: [Step] = []
        if L > 0 {
            for s in 1...L { for m in 0...(L - s) { for t in 0...s { for u in 0...(s - t) {
                let v = s - t - u
                let up = (m + 1) * n
                var step = Step(to: Int32(m * n + Self.index(t, u, v)), from: 0, before: -1, axis: 0, factor: 0)
                if t > 0 {
                    step.from = Int32(up + Self.index(t - 1, u, v))
                    if t > 1 { step.before = Int32(up + Self.index(t - 2, u, v)); step.factor = Double(t - 1) }
                } else if u > 0 {
                    step.axis = 1; step.from = Int32(up + Self.index(t, u - 1, v))
                    if u > 1 { step.before = Int32(up + Self.index(t, u - 2, v)); step.factor = Double(u - 1) }
                } else {
                    step.axis = 2; step.from = Int32(up + Self.index(t, u, v - 1))
                    if v > 1 { step.before = Int32(up + Self.index(t, u, v - 2)); step.factor = Double(v - 1) }
                }
                list.append(step)
            } } } }
        }
        steps = list
    }

    /// Σ_tuv d_tuv R_tuv for four points; `f[m]` = R⁽ᵐ⁾₀₀₀, `r` holds `size` values.
    @inline(__always)
    func sum(_ d: UnsafePointer<Double>, _ x: SIMD4<Double>, _ y: SIMD4<Double>, _ z: SIMD4<Double>,
             _ f: UnsafePointer<SIMD4<Double>>, _ r: UnsafeMutablePointer<SIMD4<Double>>) -> SIMD4<Double> {
        if L == 0 { return f[0] * d[0] }
        // Order of `index` for s = 1: (1,0,0), (0,1,0), (0,0,1).
        if L == 1 { return f[0] * d[0] + f[1] * (x * d[1] + y * d[2] + z * d[3]) }
        for m in 0...L { r[m * count] = f[m] }
        steps.withUnsafeBufferPointer { b in
            for s in b {
                var v = (s.axis == 0 ? x : s.axis == 1 ? y : z) * r[Int(s.from)]
                if s.before >= 0 { v += s.factor * r[Int(s.before)] }
                r[Int(s.to)] = v
            }
        }
        var sum = SIMD4<Double>.zero
        for k in 0..<count { sum += r[k] * d[k] }
        return sum
    }
}

func hermiteETable(_ la: Int, _ lb: Int, _ p: Double, _ xpa: Double, _ xpb: Double, _ mu: Double, _ xab: Double) -> [Double] {
    let L1 = la + lb + 1
    let nb = lb + 1
    var E = [Double](repeating: 0, count: (la + 1) * nb * L1)
    @inline(__always) func idx(_ i: Int, _ j: Int, _ t: Int) -> Int { (i * nb + j) * L1 + t }
    // Hermite coefficients exclude the Gaussian overlap prefactor exp(-mu xab²) per direction; it is applied
    // here in E^{00}_0 so that the product over x, y, z gives the full exp(-mu |AB|²).
    E[idx(0, 0, 0)] = exp(-mu * xab * xab)
    let h = 1 / (2 * p)
    for i in 0...la {
        for j in 0...lb {
            if i == 0 && j == 0 { continue }
            for t in 0...(i + j) {
                var v = 0.0
                if j == 0 {
                    // from (i-1, 0)
                    let pi = i - 1
                    if t > 0 { v += h * E[idx(pi, 0, t - 1)] }
                    if t <= pi { v += xpa * E[idx(pi, 0, t)] }
                    if t + 1 <= pi { v += Double(t + 1) * E[idx(pi, 0, t + 1)] }
                } else {
                    let pj = j - 1
                    if t > 0 { v += h * E[idx(i, pj, t - 1)] }
                    if t <= i + pj { v += xpb * E[idx(i, pj, t)] }
                    if t + 1 <= i + pj { v += Double(t + 1) * E[idx(i, pj, t + 1)] }
                }
                E[idx(i, j, t)] = v
            }
        }
    }
    return E
}

/// Boys function F_n(T) = ∫₀¹ t^{2n} e^{−T t²} dt via a tabulated 6-term Taylor expansion (T < 36),
/// the asymptotic form beyond, and downward recursion.
enum Boys {
    static let nMax = 24, step = 0.05, tMax = 36.0
    static let table: [[Double]] = {
        let nT = Int(tMax / step) + 2
        var tab = [[Double]](repeating: [], count: nT)
        for k in 0..<nT { tab[k] = series(nMax + 7, Double(k) * step) }
        return tab
    }()

    /// Accurate values F_0…F_n at T by series for F_n then downward recursion.
    static func series(_ n: Int, _ T: Double) -> [Double] {
        var out = [Double](repeating: 0, count: n + 1)
        // F_n(T) = e^{-T} Σ_k (2T)^k / ((2n+1)(2n+3)…(2n+2k+1))
        var term = 1.0 / Double(2 * n + 1), sum = term, k = 0
        while term > 1e-17 * sum && k < 500 {
            k += 1
            term *= 2 * T / Double(2 * n + 2 * k + 1)
            sum += term
        }
        let eT = exp(-T)
        out[n] = eT * sum
        if n > 0 { for m in stride(from: n - 1, through: 0, by: -1) { out[m] = (2 * T * out[m + 1] + eT) / Double(2 * m + 1) } }
        return out
    }

    /// The table as one block, `width` values per row.
    private static let width = nMax + 8
    private static let flat: [Double] = table.flatMap { $0.prefix(width) }

    /// F_0…F_n at four T ≥ 0.
    @inline(__always)
    static func values4(_ n: Int, _ T: SIMD4<Double>, _ F: UnsafeMutablePointer<SIMD4<Double>>) {
        typealias V4 = SIMD4<Double>
        let large = T .>= tMax
        if all(large) { asymptotic(n, T, F); return }
        let t = T.replacing(with: 0, where: large)
        // Nearest table row (adding 1.5·2⁵² rounds), then F_n(T) = Σ_j F_{n+j}(T0) (T0 − T)^j / j!
        let shift = V4(repeating: 6755399441055744.0)
        let k = (t * (1 / step) + shift) - shift
        let d = k * step - t
        let i0 = Int(k[0]) * width + n, i1 = Int(k[1]) * width + n, i2 = Int(k[2]) * width + n, i3 = Int(k[3]) * width + n
        flat.withUnsafeBufferPointer { f in
            @inline(__always) func row(_ j: Int) -> V4 { V4(f[i0 + j], f[i1 + j], f[i2 + j], f[i3 + j]) }
            var v = row(6) * d * (1 / 6.0) + row(5)
            v = v * d * (1 / 5.0) + row(4)
            v = v * d * (1 / 4.0) + row(3)
            v = v * d * (1 / 3.0) + row(2)
            v = v * d * (1 / 2.0) + row(1)
            F[n] = v * d + row(0)
        }
        if n > 0 {
            let e = DenseKernels.exp4(-t), t2 = 2 * t
            for m in stride(from: n - 1, through: 0, by: -1) { F[m] = (t2 * F[m + 1] + e) * (1 / Double(2 * m + 1)) }
        }
        if any(large) {
            // Lanes beyond the table.
            withUnsafeTemporaryAllocation(of: V4.self, capacity: n + 1) { g in
                asymptotic(n, T.replacing(with: tMax, where: T .< tMax), g.baseAddress!)
                for m in 0...n { F[m] = F[m].replacing(with: g[m], where: large) }
            }
        }
    }

    /// Asymptotic: F_m = (2m−1)!! / 2^{m+1} · sqrt(π / T^{2m+1})
    @inline(__always)
    private static func asymptotic(_ n: Int, _ T: SIMD4<Double>, _ F: UnsafeMutablePointer<SIMD4<Double>>) {
        let inv = 1 / T
        F[0] = 0.5 * (Double.pi * inv).squareRoot()
        if n > 0 { for m in 1...n { F[m] = F[m - 1] * inv * (0.5 * Double(2 * m - 1)) } }
    }
}

/// Red (negative) – white – blue (positive) color map for ESP-mapped surfaces.
public enum ESPColorMap {
    public static func color(_ v: Double, range: ClosedRange<Double>) -> SIMD4<Float> {
        let m = max(abs(range.lowerBound), abs(range.upperBound), 1e-12)
        let t = Float(max(-1, min(1, v / m)))
        if t < 0 { return SIMD4(1, 1 + t, 1 + t, 1) }   // red for negative
        return SIMD4(1 - t, 1 - t, 1, 1)                 // blue for positive
    }

    /// Fills `vertexColors` from `vertexScalars`. A nil range uses a symmetric range around the data.
    public static func colorize(_ mesh: inout IsoSurfaceMesh, range: ClosedRange<Double>? = nil) {
        guard let s = mesh.vertexScalars, !s.isEmpty else { return }
        let r: ClosedRange<Double>
        if let range { r = range } else {
            let sorted = s.map(Double.init).sorted()
            // Robust range: 2nd–98th percentile.
            let lo = sorted[Int(Double(sorted.count - 1) * 0.02)], hi = sorted[Int(Double(sorted.count - 1) * 0.98)]
            let m = max(abs(lo), abs(hi))
            r = -m...m
        }
        mesh.vertexColors = s.map { color(Double($0), range: r) }
    }
}
