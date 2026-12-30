import Foundation
import MolSIMD
import MolCore
import MolIO

/// Minima and maxima of the electrostatic potential on a density surface (V_S,min and V_S,max): lone pairs and π faces,
/// acidic hydrogens and σ-holes.
///
/// The vertices of the isosurface mesh give the candidates. Each one is refined on the surface itself, ρ(r) = isovalue,
/// with the analytic potential: a quadratic through nine points in the tangent plane, every point put back on the surface.
/// So the values do not depend on the mesh.
public enum SurfaceExtrema {
    public struct Point: Sendable, Equatable {
        public var isMaximum: Bool
        public var position: Vec3     // Å
        public var value: Double      // Hartree/e
        /// A linear molecule: every point of the circle around the axis has this value.
        public var isRing: Bool
    }

    /// Maxima (highest first), then minima (lowest first). nil when cancelled.
    public static func find(_ wf: Wavefunction, isovalue: Double, quality: OrbitalGridQuality = .normal,
                            isCancelled: @escaping @Sendable () -> Bool = { false }, progress: GridProgress? = nil) -> [Point]? {
        progress?.stage(from: 0, to: 0.4, units: 1)
        let band = SurfaceBand(wf, spin: false, grid: GridSpec.adaptive(wf, quality: quality))
        guard let rho = band.values(around: isovalue, isCancelled: isCancelled) else { return nil }
        let mesh = MarchingCubes.extract(grid: rho, isovalue: isovalue)
        guard !mesh.vertices.isEmpty else { return [] }
        let potential = ElectrostaticPotential(wavefunction: wf)
        progress?.stage(from: 0.4, to: 0.8, units: 1)
        let values = potential.evaluate(atAngstrom: mesh.vertices, isCancelled: isCancelled)
        if isCancelled() { return nil }
        progress?.stage(from: 0.8, to: 1, units: 1)

        let nuclei = wf.nuclearPositions, axis = linearAxis(nuclei)
        let surface = DensityPoints(wf, isovalue: isovalue)
        let starts = candidates(mesh, values, nuclei: nuclei)
        var found = [Point?](repeating: nil, count: starts.count)
        found.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let out = buf.baseAddress!   // each start is written by one thread
            DispatchQueue.concurrentPerform(iterations: starts.count) { k in
                if isCancelled() { return }
                let s = starts[k]
                guard let r = refine(s.position, maximum: s.maximum, surface, potential, linear: axis != nil) else { return }
                out[k] = Point(isMaximum: s.maximum, position: r.position * PhysConst.bohrToAngstrom, value: r.value, isRing: false)
            }
        }
        if isCancelled() { return nil }
        var kept: [Point] = []
        for var p in found.compactMap({ $0 }).sorted(by: { $0.isMaximum == $1.isMaximum ? ($0.isMaximum ? $0.value > $1.value : $0.value < $1.value) : $0.isMaximum }) {
            var along = 0.0
            if let axis {
                along = simd_dot(p.position - axis.origin, axis.direction)
                p.isRing = simd_length(p.position - axis.origin - along * axis.direction) > 0.1
            }
            let known = kept.contains { q in
                guard q.isMaximum == p.isMaximum else { return false }
                if p.isRing, q.isRing, let axis { return abs(simd_dot(q.position - axis.origin, axis.direction) - along) < 0.15 }
                return simd_distance(q.position, p.position) < 0.15
            }
            if !known { kept.append(p) }
        }
        return kept
    }

    /// The line through all nuclei (Å), when there is one.
    private static func linearAxis(_ nuclei: [Vec3]) -> (origin: Vec3, direction: Vec3)? {
        guard let a = nuclei.first, let b = nuclei.max(by: { simd_distance($0, a) < simd_distance($1, a) }), simd_distance(a, b) > 0.1 else { return nil }
        let d = simd_normalize(b - a)
        guard nuclei.allSatisfy({ simd_length(simd_cross($0 - a, d)) < 1e-3 }) else { return nil }
        return (a * PhysConst.bohrToAngstrom, d)
    }

    /// Vertices higher (or lower) than all their neighbours, one per 0.3 Å.
    private static func candidates(_ mesh: IsoSurfaceMesh, _ values: [Double], nuclei: [Vec3]) -> [(position: Vec3, maximum: Bool)] {
        var isMax = [Bool](repeating: true, count: values.count), isMin = isMax
        for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            let v = (0..<3).map { Int(mesh.indices[t + $0]) }
            for (a, b) in [(v[0], v[1]), (v[1], v[2]), (v[2], v[0])] {
                if values[a] < values[b] { isMax[a] = false; isMin[b] = false } else if values[b] < values[a] { isMax[b] = false; isMin[a] = false }
            }
        }
        var out: [(position: Vec3, maximum: Bool)] = []
        for maximum in [true, false] {
            var taken: [Vec3] = []
            for k in values.indices.filter({ maximum ? isMax[$0] : isMin[$0] }).sorted(by: { maximum ? values[$0] > values[$1] : values[$0] < values[$1] }) {
                let p = Vec3(mesh.vertices[k]) * PhysConst.angstromToBohr
                // The speck around a nucleus whose core electrons an ECP replaced (as in ElectrostaticPotential.extremes).
                if nuclei.contains(where: { simd_distance($0, p) < 0.57 }) || taken.contains(where: { simd_distance($0, p) < 0.57 }) { continue }
                taken.append(p)
                out.append((p, maximum))
            }
        }
        return out
    }

    private static func refine(_ start: Vec3, maximum: Bool, _ surface: DensityPoints, _ potential: ElectrostaticPotential,
                               linear: Bool) -> (position: Vec3, value: Double)? {
        guard var p = surface.project([start]).first ?? nil else { return nil }
        let h = 0.12, sign = maximum ? 1.0 : -1.0
        for _ in 0..<40 {
            let n = simd_normalize(surface.gradient(p))
            let e1 = simd_normalize(simd_cross(n, abs(n.x) < 0.7 ? Vec3(1, 0, 0) : Vec3(0, 1, 0))), e2 = simd_cross(n, e1)
            var stencil: [Vec3] = []
            for i in -1...1 { for j in -1...1 { stencil.append(p + h * (Double(i) * e1 + Double(j) * e2)) } }
            let on = surface.project(stencil)
            guard on.allSatisfy({ $0 != nil }) else { return nil }
            let v = potential.evaluate(atBohr: on.map { $0! }).map { sign * $0 }   // a maximum either way
            let gx = (v[7] - v[1]) / (2 * h), gy = (v[5] - v[3]) / (2 * h)
            let hxx = (v[7] - 2 * v[4] + v[1]) / (h * h), hyy = (v[5] - 2 * v[4] + v[3]) / (h * h)
            let hxy = (v[8] - v[6] - v[2] + v[0]) / (4 * h * h)
            // Along the two principal directions of the Hessian.
            let mean = (hxx + hyy) / 2, r = ((hxx - hyy) * (hxx - hyy) / 4 + hxy * hxy).squareRoot()
            let angle = 0.5 * atan2(2 * hxy, hxx - hyy), c = cos(angle), s = sin(angle)
            let l = [mean + r, mean - r], g = [c * gx + s * gy, -s * gx + c * gy], dirs = [c * e1 + s * e2, -s * e1 + c * e2]
            let flat = 2e-5   // around the axis of a linear molecule the potential does not change
            var step = Vec3.zero
            for k in 0..<2 where !(linear && abs(l[k]) < flat) {
                let d = l[k] < -1e-7 ? -g[k] / l[k] : 0.3 * (g[k] < 0 ? -1 : 1)
                step += min(0.3, max(-0.3, d)) * dirs[k]
            }
            if simd_length(step) < 1e-4 {
                guard l.allSatisfy({ $0 < -1e-7 || (linear && abs($0) < flat) }), l.contains(where: { $0 < -flat }) || !linear else { return nil }
                return (p, sign * v[4])
            }
            guard let q = surface.project([p + step]).first ?? nil else { return nil }
            p = q
        }
        return nil
    }

    /// The electron density at single points, in double precision.
    struct DensityPoints: Sendable {
        let evaluator: OrbitalEvaluator
        let field: OrbitalEvaluator.Field
        let isovalue: Double

        init(_ wf: Wavefunction, isovalue: Double) {
            evaluator = OrbitalEvaluator(wavefunction: wf)
            field = WavefunctionSurfaces.fileDensityField(wf, spin: false)
            self.isovalue = isovalue
        }

        func values(_ points: [Vec3]) -> [Double] {
            evaluator.basisValues(atBohr: points).map { x in
                switch field {
                case .orbital(let c): return zip(c, x).reduce(0) { $0 + $1.0 * $1.1 }
                case .orbitalDensity(let orbitals, let w):
                    var s = 0.0
                    for (c, w) in zip(orbitals, w) { let v = PortableLA.dot(c, x); s += w * v * v }
                    return s
                case .densityMatrix(let P):
                    let n = x.count
                    var s = 0.0
                    P.withUnsafeBufferPointer { P in
                        for i in 0..<n where abs(x[i]) > 1e-14 { var t = 0.0; for j in 0..<n { t += P[i * n + j] * x[j] }; s += x[i] * t }
                    }
                    return s
                }
            }
        }

        func gradient(_ p: Vec3) -> Vec3 { gradients([p])[0].gradient }

        private func gradients(_ points: [Vec3]) -> [(value: Double, gradient: Vec3)] {
            let h = 1e-3
            var all: [Vec3] = []
            for p in points { all.append(p); for a in 0..<3 { for s in [h, -h] { var q = p; q[a] += s; all.append(q) } } }
            let v = values(all)
            return points.indices.map { k in
                let b = 7 * k
                return (v[b], Vec3(v[b + 1] - v[b + 2], v[b + 3] - v[b + 4], v[b + 5] - v[b + 6]) / (2 * h))
            }
        }

        /// Each point moved along the gradient of ln ρ onto the surface; nil where that does not converge within 1 Bohr.
        func project(_ points: [Vec3]) -> [Vec3?] {
            var q = points, ok = [Bool](repeating: false, count: points.count)
            for _ in 0..<12 {
                for (k, r) in gradients(q).enumerated() where !ok[k] {
                    guard r.value > 1e-12 else { continue }
                    let f = log(r.value / isovalue)
                    if abs(f) < 1e-9 { ok[k] = true; continue }
                    let g = r.gradient / r.value, step = -f * g / max(simd_length_squared(g), 1e-6)
                    q[k] += step * min(1, 0.4 / max(simd_length(step), 1e-12))
                }
                if ok.allSatisfy({ $0 }) { break }
            }
            return points.indices.map { ok[$0] && simd_distance(q[$0], points[$0]) < 1 ? q[$0] : nil }
        }
    }
}
