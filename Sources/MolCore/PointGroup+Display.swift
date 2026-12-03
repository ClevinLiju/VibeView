import Foundation
import MolSIMD

// Symmetry elements for drawing in 3D (port of the macOS display refinement, origin/main PointGroup.swift, plus
// the element titles of MolRender/SymmetryLayer.swift). Each element is re-fitted to the actual atoms by least
// squares so that, on a nearly symmetric structure, axes and planes sit where the atoms are.

/// One drawable symmetry element: the (refined) element through `SymmetryDisplay.center`, its short symbol and title.
public struct SymmetryElementDisplay: Sendable, Equatable {
    /// "rotation" | "improper" | "reflection" | "inversion"
    public var kind: String
    /// The refined element (axes and normals are unit vectors through the centre).
    public var element: SymmetryElement
    /// The element as detected (before the least-squares refinement).
    public var detected: SymmetryElement
    /// "C6", "C2", "C∞", "S6", "σh", "σv", "σd", "σ", "i".
    public var symbol: String
    /// "C6 axis", "σv mirror plane", "S6 improper axis", "i inversion centre".
    public var title: String
    /// Rotation order (0 for C∞, nil for planes and the inversion centre).
    public var order: Int?
    /// Axis direction (rotation, improper) or plane normal (reflection); nil for the inversion centre.
    public var direction: Vec3? {
        switch element {
        case .rotation(let a, _), .improperRotation(let a, _): return a
        case .reflection(let n): return n
        default: return nil
        }
    }
}

public struct SymmetryDisplay: Sendable {
    public var pointGroup: String
    public var order: Int
    public var tolerance: Double
    /// Mass-weighted centre: every element passes through it.
    public var center: Vec3
    /// Half-size for drawing (Å): largest atom distance from the centre + 0.8 (as on macOS).
    public var radius: Double
    public var principalAxis: Vec3?
    /// Every element except the identity, in the detector's order.
    public var elements: [SymmetryElementDisplay]
}

extension Symmetry {
    /// Detects the point group of `m` at `tolerance` and returns its elements ready to draw: refined to the atoms,
    /// classified (σh / σv / σd) and titled.
    public static func displayElements(_ m: Molecule, tolerance: Double = 0.1) -> SymmetryDisplay {
        let r = detect(m, tolerance: tolerance)
        let pos = m.atoms.map(\.position)
        let masses = m.atoms.map { let w = Elements.element($0.atomicNumber).mass; return w > 0 ? w : 1.0 }
        let c = pos.isEmpty ? Vec3.zero : Geometry.centerOfMass(pos, masses: masses)
        let radius = (pos.map { simd_distance($0, c) }.max() ?? 0) + 0.8
        let planeNames = planeSymbols(r, positions: pos.map { $0 - c }, tolerance: tolerance)
        var out: [SymmetryElementDisplay] = []
        for (k, e) in r.elements.enumerated() {
            let fit = refined(e, molecule: m, center: c)
            switch e {
            case .identity: continue
            case .inversion:
                out.append(.init(kind: "inversion", element: fit, detected: e, symbol: "i", title: "i inversion centre", order: nil))
            case .rotation(_, let n):
                let s = n == 0 ? "C∞" : "C\(n)"
                out.append(.init(kind: "rotation", element: fit, detected: e, symbol: s, title: "\(s) axis", order: n))
            case .improperRotation(_, let n):
                out.append(.init(kind: "improper", element: fit, detected: e, symbol: "S\(n)", title: "S\(n) improper axis", order: n))
            case .reflection:
                let s = planeNames[k] ?? "σ"
                out.append(.init(kind: "reflection", element: fit, detected: e, symbol: s, title: "\(s) mirror plane", order: nil))
            }
        }
        return SymmetryDisplay(pointGroup: r.schoenflies, order: r.order, tolerance: tolerance, center: c, radius: radius,
                               principalAxis: r.principalAxis, elements: out)
    }

    /// σh / σv / σd / σ per mirror plane (keyed by index in `r.elements`), by the usual conventions:
    /// σh ⟂ principal axis; vertical planes are σd in Dnd and Td; in Cnv/Dnh with even n (n > 2 for Cnv) the two
    /// alternating classes are σv (the one with more atoms in it, e.g. through the carbons of benzene) and σd;
    /// Oh: σh ⟂ a C4 axis, else σd; D2h and Ih planes are plain σ; Cs, Cnh and Th planes are σh.
    static func planeSymbols(_ r: PointGroupResult, positions p: [Vec3], tolerance: Double) -> [Int: String] {
        let g = r.schoenflies
        var planes: [(Int, Vec3)] = []
        for (k, e) in r.elements.enumerated() { if case .reflection(let n) = e { planes.append((k, simd_normalize(n))) } }
        var out: [Int: String] = [:]
        guard !planes.isEmpty else { return out }
        func all(_ s: String) -> [Int: String] { Dictionary(uniqueKeysWithValues: planes.map { ($0.0, s) }) }
        if g == "Cs" || g == "Th" || (g.hasPrefix("C") && g.hasSuffix("h")) { return all("σh") }
        if g == "D2h" || g == "Ih" { return all("σ") }
        if g == "Td" { return all("σd") }
        if g == "Oh" {
            let c4 = r.elements.compactMap { e -> Vec3? in if case .rotation(let a, 4) = e { return simd_normalize(a) }; return nil }
            for (k, n) in planes { out[k] = c4.contains { abs(simd_dot($0, n)) > 0.98 } ? "σh" : "σd" }
            return out
        }
        guard let pa = r.principalAxis, simd_length(pa) > 1e-9 else { return all("σ") }
        let u = simd_normalize(pa)
        let principalOrder = r.elements.compactMap { e -> Int? in
            if case .rotation(let a, let n) = e, abs(simd_dot(simd_normalize(a), u)) > 0.98 { return n }; return nil
        }.max() ?? 0
        var vertical: [(Int, Vec3)] = []
        for (k, n) in planes {
            let c = abs(simd_dot(n, u))
            if c > 0.98 { out[k] = "σh" } else if c < 0.05 { vertical.append((k, n)) } else { out[k] = "σ" }
        }
        let isDnd = g.hasPrefix("D") && g.hasSuffix("d")
        let alternate = principalOrder > 0 && principalOrder % 2 == 0 && vertical.count >= 2
            && ((g.hasPrefix("D") && g.hasSuffix("h")) || (g.hasPrefix("C") && g.hasSuffix("v") && principalOrder > 2))
        if isDnd { for (k, _) in vertical { out[k] = "σd" }; return out }
        guard alternate else { for (k, _) in vertical { out[k] = "σv" }; return out }
        // Sort the vertical planes by the azimuth of their normal (mod 180°); neighbours alternate between the classes.
        var ref = simd_cross(u, Vec3(1, 0, 0))
        if simd_length(ref) < 0.3 { ref = simd_cross(u, Vec3(0, 1, 0)) }
        ref = simd_normalize(ref)
        let ref2 = simd_cross(u, ref)
        let sorted = vertical.map { (k, n) -> (Int, Vec3, Double) in
            var a = atan2(simd_dot(n, ref2), simd_dot(n, ref))
            if a < 0 { a += .pi }
            if a >= .pi { a -= .pi }
            return (k, n, a)
        }.sorted { $0.2 < $1.2 }
        func inPlane(_ n: Vec3) -> Int { p.filter { abs(simd_dot($0, n)) <= max(tolerance, 0.05) }.count }
        var count = [0, 0]
        for (j, s) in sorted.enumerated() { count[j % 2] += inPlane(s.1) }
        let vClass = count[1] > count[0] ? 1 : 0
        for (j, s) in sorted.enumerated() { out[s.0] = j % 2 == vClass ? "σv" : "σd" }
        return out
    }

    /// The element re-fitted to the actual atoms by least squares (for drawing on a nearly symmetric structure):
    /// the atom pairing comes from applying `e` about `center`, then the axis or plane normal is the direction that
    /// best explains how the paired atoms move. Inversion and identity are returned unchanged.
    /// (Port of origin/main Sources/MolCore/PointGroup.swift `Symmetry.refined`.)
    public static func refined(_ e: SymmetryElement, molecule m: Molecule, center c: Vec3) -> SymmetryElement {
        let p = m.atoms.map { $0.position - c }
        // pairing: each atom → nearest same-element atom after the operation
        func partner(_ i: Int) -> Int {
            let q = apply(e, to: p[i])
            var best = i, bd = Double.infinity
            for j in p.indices where m.atoms[j].atomicNumber == m.atoms[i].atomicNumber {
                let d = simd_distance_squared(p[j], q)
                if d < bd { bd = d; best = j }
            }
            return best
        }
        func outer(_ a: Vec3, _ b: Vec3) -> simd_double3x3 { simd_double3x3(columns: (a * b.x, a * b.y, a * b.z)) }
        func scatter(_ vs: [Vec3]) -> simd_double3x3 {
            var s = simd_double3x3()
            for v in vs { s += outer(v, v) }
            return s
        }
        func eig(_ s: simd_double3x3) -> (values: Vec3, vectors: simd_double3x3) { VecMath.symmetricEigen(s) }
        func aligned(_ v: Vec3, like ref: Vec3) -> Vec3 { simd_dot(v, ref) < 0 ? -v : v }
        func smallest(_ v: Vec3) -> Int { v.x <= v.y ? (v.x <= v.z ? 0 : 2) : (v.y <= v.z ? 1 : 2) }
        let pairs = p.indices.map { ($0, partner($0)) }
        /// Σ |op(p_i) − p_π(i)|² over the fixed pairing: the refined element is kept only if it does not raise it,
        /// so refinement never makes the drawn element fit the atoms worse.
        func cost(_ x: SymmetryElement) -> Double { pairs.reduce(0) { $0 + simd_distance_squared(apply(x, to: p[$1.0]), p[$1.1]) } }
        func accept(_ x: SymmetryElement, _ dir: Vec3, _ ref: Vec3) -> SymmetryElement {
            guard abs(simd_dot(simd_normalize(dir), simd_normalize(ref))) > 0.98 else { return e }  // degenerate fit
            return cost(x) <= cost(e) + 1e-12 ? x : e
        }
        switch e {
        case .identity, .inversion: return e
        case .reflection(let n):
            // Exact least squares for the fixed pairing q_i = p_π(i): with d = p − q,
            // Σ|p − 2(p·n)n − q|² = Σ|d|² + 4 nᵀ[Σ (p pᵀ − ½(p dᵀ + d pᵀ))] n, minimised by the smallest eigenvector.
            var M = simd_double3x3()
            for (i, j) in pairs { let d = p[i] - p[j]; M += outer(p[i], p[i]) - 0.5 * (outer(p[i], d) + outer(d, p[i])) }
            let r = eig(M)
            let u = aligned(simd_normalize(r.vectors[smallest(r.values)]), like: n)
            return accept(.reflection(normal: u), u, n)
        case .rotation(let axis, let order) where order == 2:
            // C2: R p = 2(p·u)u − p. With s = p + q: Σ|2(p·u)u − s|² = Σ|s|² + 4 uᵀ[Σ (p pᵀ − ½(p sᵀ + s pᵀ))] u,
            // minimised by the smallest eigenvector.
            var M = simd_double3x3()
            for (i, j) in pairs { let s = p[i] + p[j]; M += outer(p[i], p[i]) - 0.5 * (outer(p[i], s) + outer(s, p[i])) }
            let r = eig(M)
            let u = aligned(simd_normalize(r.vectors[smallest(r.values)]), like: axis)
            return accept(.rotation(axis: u, order: order), u, axis)
        case .rotation(let axis, let order), .improperRotation(let axis, let order):
            // Cn (n > 2): displacements p_π(i) − p_i are perpendicular to the axis. Sn: the reflection flips the axial
            // part, so the sums p_i + p_π(i) are (differences would carry 2z along the axis).
            guard order > 2 else { return e }
            let improper: Bool
            if case .improperRotation = e { improper = true } else { improper = false }
            let d = pairs.map { improper ? p[$0.1] + p[$0.0] : p[$0.1] - p[$0.0] }.filter { simd_length($0) > 1e-3 }
            guard d.count >= 2 else { return e }
            let r = eig(scatter(d))
            let u = aligned(simd_normalize(r.vectors[smallest(r.values)]), like: axis)
            return accept(improper ? .improperRotation(axis: u, order: order) : .rotation(axis: u, order: order), u, axis)
        }
    }
}
