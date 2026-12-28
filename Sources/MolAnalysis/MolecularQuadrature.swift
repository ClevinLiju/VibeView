import Foundation
import MolSIMD
import MolCore
import MolIO

// Becke (J. Chem. Phys. 88, 2547, 1988) multicenter numerical integration.
//
// Uniform cube grids cannot resolve core densities (def2 core exponents reach ~10^4 Bohr^-2), so integrals
// such as the electron count are done on atom-centred grids: Becke's radial map r = R (1+x)/(1-x) with
// Gauss–Chebyshev (2nd kind) nodes, a Gauss–Legendre(cos θ) × uniform-φ product angular grid, and Becke's
// fuzzy-cell partition (three-fold iterated polynomial, with the heteronuclear size adjustment).

public struct MolecularQuadrature: Sendable {
    /// Points in Bohr.
    public private(set) var points: [Vec3] = []
    /// Integration weights (Bohr³), Becke partition already applied.
    public private(set) var weights: [Double] = []
    /// Atom whose fuzzy cell each point belongs to (index into `nuclei`).
    public private(set) var owner: [Int] = []
    public let nuclei: [Vec3]

    /// - Parameters: nuclei in Bohr; atomic numbers set the radial scale (half the Bragg–Slater-like radius).
    ///   The partition costs O(points × atoms²), so the radial shells are built in parallel; `progress` gets one unit
    ///   per shell (`shellCount` in all) and `isCancelled` stops early (the grid is then incomplete: check it).
    public init(nuclei: [Vec3], atomicNumbers: [Int], radialPoints: Int = 100, thetaPoints: Int = 26,
                progress: GridProgress? = nil, isCancelled: (@Sendable () -> Bool)? = nil) {
        self.nuclei = nuclei
        let nAtoms = nuclei.count
        guard nAtoms > 0 else { return }
        // Bragg–Slater-like radii (covalent radii); Becke's radial scale is half of it, except for H.
        let radii: [Double] = atomicNumbers.map { max(0.3, Elements.element($0).covalentRadius) * PhysConst.angstromToBohr }
        let scale: [Double] = zip(atomicNumbers, radii).map { $0 == 1 ? $1 : 0.5 * $1 }
        // Radial nodes (Gauss–Chebyshev 2nd kind mapped to [0, ∞)).
        let nr = radialPoints
        var rNodes: [(r: Double, w: Double)] = []
        for i in 1...nr {
            let th = Double(i) * .pi / Double(nr + 1)
            let x = cos(th)
            let wx = Double.pi / Double(nr + 1) * sin(th)
            rNodes.append((r: (1 + x) / (1 - x), w: wx * 2 / ((1 - x) * (1 - x))))   // scaled by R later
        }
        // Angular product grid.
        let (ct, wt) = Self.gaussLegendre(thetaPoints)
        let nphi = 2 * thetaPoints
        var ang: [(Vec3, Double)] = []
        for (c, w) in zip(ct, wt) {
            let s = (1 - c * c).squareRoot()
            for k in 0..<nphi {
                let ph = 2 * Double.pi * Double(k) / Double(nphi)
                ang.append((Vec3(s * cos(ph), s * sin(ph), c), w * 2 * .pi / Double(nphi)))
            }
        }
        // Inter-nuclear data for the partition, and each atom's neighbours from the nearest: a cell's product falls to
        // nothing fastest over those.
        var invR = [Double](repeating: 0, count: nAtoms * nAtoms)
        var adj = [Double](repeating: 0, count: nAtoms * nAtoms)
        var near: [Int32] = []
        near.reserveCapacity(nAtoms * max(0, nAtoms - 1))
        for a in 0..<nAtoms {
            for b in 0..<nAtoms where a != b {
                let R = simd_length(nuclei[a] - nuclei[b])
                invR[a * nAtoms + b] = R > 1e-10 ? 1 / R : 0   // atoms on the same spot share it
                let chi = radii[a] / radii[b]
                let u = (chi - 1) / (chi + 1)
                adj[a * nAtoms + b] = min(0.5, max(-0.5, u / (u * u - 1)))
            }
            let others = (0..<nAtoms).filter { $0 != a }.sorted { (-invR[a * nAtoms + $0], $0) < (-invR[a * nAtoms + $1], $1) }
            near += others.map(Int32.init)
        }
        let nx = nuclei.map(\.x), ny = nuclei.map(\.y), nz = nuclei.map(\.z)
        // One block per (atom, radial node), built concurrently and joined in order (same points as a serial loop).
        let blocks = nAtoms * nr
        var outP = [[Vec3]](repeating: [], count: blocks)
        var outW = [[Double]](repeating: [], count: blocks)
        let nuc = nuclei
        outP.withUnsafeMutableBufferPointer { bp in outW.withUnsafeMutableBufferPointer { bw in
            nonisolated(unsafe) let pp = bp.baseAddress!, pw = bw.baseAddress!   // each block writes only its own slot
            DispatchQueue.concurrentPerform(iterations: blocks) { [rNodes, ang, invR, adj, near] blk in
                defer { progress?.step() }
                if isCancelled?() == true { return }
                let a = blk / nr, rn = rNodes[blk % nr]
                let R = scale[a]
                let r = rn.r * R, wr = rn.w * R * r * r
                var dist = [Double](repeating: 0, count: nAtoms)
                var ps: [Vec3] = [], ws: [Double] = []
                ps.reserveCapacity(ang.count); ws.reserveCapacity(ang.count)
                invR.withUnsafeBufferPointer { inv in adj.withUnsafeBufferPointer { ad in near.withUnsafeBufferPointer { nb in
                nx.withUnsafeBufferPointer { xs in ny.withUnsafeBufferPointer { ys in nz.withUnsafeBufferPointer { zs in
                dist.withUnsafeMutableBufferPointer { d in
                    // s(μ) of cell i against atom j: Becke's polynomial three times, with the size adjustment.
                    @inline(__always) func s(_ i: Int, _ j: Int) -> Double {
                        let mu = (d[i] - d[j]) * inv[i * nAtoms + j]
                        var f = mu + ad[i * nAtoms + j] * (1 - mu * mu)
                        f = f * (1.5 - 0.5 * f * f)
                        f = f * (1.5 - 0.5 * f * f)
                        f = f * (1.5 - 0.5 * f * f)
                        return 0.5 * (1 - f)
                    }
                    for (dir, wa) in ang {
                        let p = nuc[a] + r * dir
                        var w = wr * wa
                        if nAtoms > 1 {
                            for b in 0..<nAtoms {
                                let x = p.x - xs[b], y = p.y - ys[b], z = p.z - zs[b]
                                d[b] = (x * x + y * y + z * z).squareRoot()
                            }
                            // The owner's cell first; the point is dropped once its share is below 1e-20.
                            var pa = 1.0
                            for k in 0..<(nAtoms - 1) {
                                pa *= s(a, Int(nb[a * (nAtoms - 1) + k]))
                                if pa < 1e-20 { break }
                            }
                            if pa < 1e-20 { continue }
                            // Every other cell P_i is at most each of its factors: a cell known to be below 1e-14 · P_a
                            // changes the weight only at round-off and is left (most atoms are far from most points).
                            var total = pa
                            let cut = pa * 1e-14
                            for i in 0..<nAtoms where i != a {
                                var prod = s(i, a)
                                if prod < cut { continue }
                                for k in 0..<(nAtoms - 1) {
                                    let j = Int(nb[i * (nAtoms - 1) + k])
                                    if j == a { continue }
                                    prod *= s(i, j)
                                    if prod < cut { break }
                                }
                                if prod >= cut { total += prod }
                            }
                            let share = pa / total
                            if share < 1e-12 { continue }
                            w *= share
                        }
                        if w == 0 { continue }
                        ps.append(p); ws.append(w)
                    }
                } } } } } } }
                pp[blk] = ps
                pw[blk] = ws
            }
        } }
        let total = outP.reduce(0) { $0 + $1.count }
        points.reserveCapacity(total); weights.reserveCapacity(total); owner.reserveCapacity(total)
        for blk in 0..<blocks {
            points += outP[blk]; weights += outW[blk]
            owner += repeatElement(blk / nr, count: outP[blk].count)
            outP[blk] = []; outW[blk] = []
        }
    }

    /// Progress units `init(…progress:)` reports: one per radial shell of every atom.
    public static func shellCount(atoms: Int, radialPoints: Int) -> Int { atoms * radialPoints }

    public init(wavefunction wf: Wavefunction, radialPoints: Int = 100, thetaPoints: Int = 26) {
        self.init(nuclei: wf.nuclearPositions, atomicNumbers: wf.atomicNumbers, radialPoints: radialPoints, thetaPoints: thetaPoints)
    }

    public var pointCount: Int { points.count }

    /// Σ w_i f_i.
    public func integrate(_ values: [Double]) -> Double {
        precondition(values.count == weights.count)
        return PortableLA.dot(values, weights)
    }

    /// Per-atom (fuzzy-cell) integrals.
    public func integratePerAtom(_ values: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: nuclei.count)
        for i in values.indices { out[owner[i]] += values[i] * weights[i] }
        return out
    }

    /// Gauss–Legendre nodes/weights on [-1, 1] (Newton on P_n).
    static func gaussLegendre(_ n: Int) -> ([Double], [Double]) {
        var x = [Double](repeating: 0, count: n), w = x
        for i in 0..<n {
            var z = cos(.pi * (Double(i) + 0.75) / (Double(n) + 0.5)), pp = 0.0
            for _ in 0..<100 {
                var p1 = 1.0, p2 = 0.0
                for j in 1...n { let p3 = p2; p2 = p1; p1 = ((2 * Double(j) - 1) * z * p2 - (Double(j) - 1) * p3) / Double(j) }
                pp = Double(n) * (z * p1 - p2) / (z * z - 1)
                let dz = p1 / pp
                z -= dz
                if abs(dz) < 1e-15 { break }
            }
            x[i] = z; w[i] = 2 / ((1 - z * z) * pp * pp)
        }
        return (x, w)
    }
}

extension OrbitalEvaluator {
    static let pointChunk = 256
    /// Progress units `evaluate(_:atBohr:progress:)` reports for `points` points.
    public static func chunkCount(_ points: Int) -> Int { (points + pointChunk - 1) / pointChunk }

    /// Evaluates `field` at arbitrary points (Bohr), in parallel chunks. `progress` gets one unit per chunk of 256
    /// points (call `begin`/`stage` with `chunkCount(points.count)` first); once `isCancelled` is true the remaining
    /// chunks are skipped and their values left at zero.
    public func evaluate(_ field: Field, atBohr points: [Vec3], progress: GridProgress? = nil,
                         isCancelled: (@Sendable () -> Bool)? = nil) -> [Double] {
        let total = points.count
        guard total > 0 else { return [] }
        let kernel = FieldKernel(field, functions: functionCount)
        var out = [Double](repeating: 0, count: total)
        guard kernel.count > 0 else { return out }
        let chunk = Self.pointChunk
        let nChunks = (total + chunk - 1) / chunk
        // Scattered points in compact chunks: groups of 32 chunks are ordered among themselves.
        var order = [Int32](unsafeUninitializedCapacity: total) { b, n in for i in 0..<total { b[i] = Int32(i) }; n = total }
        let group = 32 * chunk
        let pool = WorkerPool { (batch: BasisBatch(self, capacity: chunk), work: FieldKernel.Work(kernel, capacity: chunk)) }
        points.withUnsafeBufferPointer { pb in order.withUnsafeMutableBufferPointer { ib in out.withUnsafeMutableBufferPointer { ob in
            // Shared with the threads: each writes only its own group or chunk of points, and concurrentPerform waits for all of them.
            nonisolated(unsafe) let pts = pb.baseAddress!, index = ib.baseAddress!, optr = ob.baseAddress!
            DispatchQueue.concurrentPerform(iterations: (total + group - 1) / group) { g in
                if isCancelled?() == true { return }
                PointOrder.compact(pts, UnsafeMutableBufferPointer(start: index + g * group, count: min(group, total - g * group)), chunk: chunk)
            }
            DispatchQueue.concurrentPerform(iterations: nChunks) { c in
                defer { progress?.step() }
                if isCancelled?() == true { return }
                let id = index + c * chunk, n = min(chunk, total - c * chunk)
                pool.use { w in
                    let b = w.batch
                    for k in 0..<n { let p = pts[Int(id[k])]; b.x[k] = p.x; b.y[k] = p.y; b.z[k] = p.z }
                    b.evaluate(count: n)
                    withUnsafeTemporaryAllocation(of: Double.self, capacity: n) { f in
                        kernel.evaluate(b, count: n, w.work, into: f.baseAddress!)
                        for k in 0..<n { optr[Int(id[k])] = f[k] }
                    }
                }
            }
        } } }
        return out
    }
}

extension WavefunctionSurfaces {
    /// ∫ρ dV for a density kind, on a Becke molecular grid (exact to ~1e-5 e for typical bases).
    public static func electronCount(_ wf: Wavefunction, kind: DensityKind = .total,
                                     quadrature: MolecularQuadrature? = nil, evaluator: OrbitalEvaluator? = nil) -> Double {
        let q = quadrature ?? MolecularQuadrature(wavefunction: wf)
        let (o, w) = weightedOrbitals(wf, kind)
        let rho = (evaluator ?? OrbitalEvaluator(wavefunction: wf)).evaluate(.orbitalDensity(orbitals: o, weights: w), atBohr: q.points)
        return q.integrate(rho)
    }

    /// Becke atomic charges Z_A − ∫_A ρ (fuzzy-cell partition of the total density). Spin populations with `kind: .spin`.
    public static func beckePopulations(_ wf: Wavefunction, kind: DensityKind = .total,
                                        quadrature: MolecularQuadrature? = nil) -> [Double] {
        let q = quadrature ?? MolecularQuadrature(wavefunction: wf)
        let (o, w) = weightedOrbitals(wf, kind)
        let rho = OrbitalEvaluator(wavefunction: wf).evaluate(.orbitalDensity(orbitals: o, weights: w), atBohr: q.points)
        return q.integratePerAtom(rho)
    }

    public static func beckeCharges(_ wf: Wavefunction, quadrature: MolecularQuadrature? = nil) -> [Double] {
        let pop = beckePopulations(wf, quadrature: quadrature)
        return zip(wf.atomicNumbers, pop).map { Double($0) - $1 }
    }
}
