import Foundation
import MolSIMD

/// Atomic displacement parameters (`Atom.displacement`), in Å² and Cartesian axes: one number is Uiso, six are the tensor
/// U11 U22 U33 U12 U13 U23. Files give them in the axes of the cell (`cartesian`).
public enum Displacement {
    public static func matrix(_ u: [Double]) -> simd_double3x3? {
        guard u.allSatisfy(\.isFinite) else { return nil }
        if u.count == 1 { return simd_double3x3(rows: [Vec3(u[0], 0, 0), Vec3(0, u[0], 0), Vec3(0, 0, u[0])]) }
        guard u.count == 6 else { return nil }
        return simd_double3x3(rows: [Vec3(u[0], u[3], u[4]), Vec3(u[3], u[1], u[5]), Vec3(u[4], u[5], u[2])])
    }

    static func components(_ m: simd_double3x3) -> [Double] {
        [m[0][0], m[1][1], m[2][2], (m[1][0] + m[0][1]) / 2, (m[2][0] + m[0][2]) / 2, (m[2][1] + m[1][2]) / 2]
    }

    /// R·U·Rᵀ.
    public static func turned(_ u: [Double], by r: simd_double3x3) -> [Double] {
        guard u.count == 6, let m = matrix(u) else { return u }
        return components(r * m * r.transpose)
    }

    /// The tensor in fractional coordinates, mean ⟨Δx Δxᵀ⟩, from a CIF's Uij: these refer to axes along a*, b*, c*.
    public static func fractional(cif u: [Double], cell: UnitCell) -> [Double] {
        let (x, y, z) = reciprocal(cell)
        return [u[0] * x * x, u[1] * y * y, u[2] * z * z, u[3] * x * y, u[4] * x * z, u[5] * y * z]
    }
    public static func cartesian(fractional u: [Double], cell: UnitCell) -> [Double] { turned(u, by: cell.matrix) }
    /// The Uij a CIF writes for a Cartesian tensor.
    public static func cif(cartesian u: [Double], cell: UnitCell) -> [Double] {
        let f = turned(u, by: cell.matrix.inverse), (x, y, z) = reciprocal(cell)
        return [f[0] / (x * x), f[1] / (y * y), f[2] / (z * z), f[3] / (x * y), f[4] / (x * z), f[5] / (y * z)]
    }
    /// Lengths of a*, b*, c* (1/Å).
    static func reciprocal(_ c: UnitCell) -> (Double, Double, Double) {
        (simd_length(simd_cross(c.b, c.c)) / c.volume, simd_length(simd_cross(c.a, c.c)) / c.volume, simd_length(simd_cross(c.a, c.b)) / c.volume)
    }

    /// The principal axes, each as long as the root-mean-square displacement along it (Å), right-handed. nil when the tensor is
    /// not positive definite: no ellipsoid exists for it.
    public static func axes(_ u: [Double]) -> [Vec3]? {
        guard let m = matrix(u) else { return nil }
        let e = VecMath.symmetricEigen(m)
        guard e.values.x > 1e-7, e.values.z.isFinite else { return nil }
        return [e.vectors[0] * e.values.x.squareRoot(), e.vectors[1] * e.values.y.squareRoot(), e.vectors[2] * e.values.z.squareRoot()]
    }

    /// Ueq, a third of the trace (Å²).
    public static func equivalent(_ u: [Double]) -> Double { u.count == 6 ? (u[0] + u[1] + u[2]) / 3 : u.first ?? 0 }
}

extension Atom {
    /// Turns the displacement ellipsoid with the atom.
    public mutating func turnDisplacement(_ r: simd_double3x3) {
        if let u = displacement, u.count == 6 { displacement = Displacement.turned(u, by: r) }
    }
}
