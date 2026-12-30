import Foundation
import MolCore

/// Sums and differences of volumes (difference densities), point by point on one grid.
public enum CubeArithmetic {
    public struct Mismatch: Error, CustomStringConvertible { public var description: String }

    /// How two grids differ, in words, or nil when they are the same: equal counts, and every corner within a hundredth of a
    /// step (cube files round their numbers).
    public static func difference(_ a: VolumeGrid, _ b: VolumeGrid) -> String? {
        guard a.counts.count == 3, b.counts.count == 3, a.axes.count == 3, b.axes.count == 3 else { return "one of them is not a three-dimensional grid" }
        func size(_ g: VolumeGrid) -> String { g.counts.map(String.init).joined(separator: " × ") }
        if a.counts != b.counts { return "\(size(a)) points against \(size(b))" }
        func length(_ v: Vec3) -> Double { (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot() }
        let step = a.axes.map(length).min() ?? 0
        for k in 0..<3 where length(a.axes[k] - b.axes[k]) * Double(a.counts[k]) > max(0.01 * step, 1e-4) {
            return String(format: "steps of %.4f Å against %.4f Å, or in another direction", length(a.axes[k]), length(b.axes[k]))
        }
        let shift = length(a.origin - b.origin)
        return shift > max(0.01 * step, 1e-4) ? String(format: "their first points are %.3f Å apart", shift) : nil
    }

    /// scaleA·a + scaleB·b. Different grids are refused: values between the points would be guesses.
    public static func combine(_ a: VolumeGrid, _ scaleA: Double, _ b: VolumeGrid, _ scaleB: Double) throws -> VolumeGrid {
        if let why = difference(a, b) { throw Mismatch(description: "The two volumes are not on the same grid: \(why). Calculate both on one grid.") }
        guard a.values.count == b.values.count else { throw Mismatch(description: "One of the volumes is incomplete.") }
        var g = a
        for i in g.values.indices { g.values[i] = Float(scaleA * Double(a.values[i]) + scaleB * Double(b.values[i])) }
        return g
    }

    public static func scale(_ a: VolumeGrid, _ s: Double) -> VolumeGrid {
        var g = a
        for i in g.values.indices { g.values[i] = Float(s * Double(a.values[i])) }
        return g
    }
}
