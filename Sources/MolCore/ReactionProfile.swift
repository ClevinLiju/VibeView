import Foundation
import MolSIMD

/// Energy along a relaxed scan or an IRC path, with the geometry at each point when the output (or a companion
/// file) gives it. Program-neutral; parsers fill it in `CalculationExtras.profile`.
public struct ReactionProfile: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable { case scan, irc }

    public struct Point: Sendable, Codable, Equatable {
        /// Scan: the scanned coordinate (Å or degrees). IRC: the signed path coordinate (TS at 0, reverse branch negative).
        public var coordinate: Double
        /// Hartree.
        public var energy: Double
        public var geometry: Molecule?
        public init(coordinate: Double, energy: Double, geometry: Molecule? = nil) {
            self.coordinate = coordinate; self.energy = energy; self.geometry = geometry
        }
    }

    public var kind: Kind
    /// Axis title, e.g. "O1–H2 (Å)", "H3–C1–N2 (°)", "Reaction coordinate (Bohr·amu½)".
    public var coordinateLabel: String
    public var points: [Point]
    /// The transition state's point (IRC), or the highest point of a scan.
    public var peakIndex: Int? {
        guard !points.isEmpty else { return nil }
        return points.indices.max { points[$0].energy < points[$1].energy }
    }

    public init(kind: Kind, coordinateLabel: String, points: [Point]) {
        self.kind = kind; self.coordinateLabel = coordinateLabel; self.points = points
    }

    /// Energies relative to the lowest point (kcal/mol).
    public var relativeKcal: [Double] {
        let lo = points.map(\.energy).min() ?? 0
        return points.map { ($0.energy - lo) * 627.509474 }
    }

    /// Barrier (kcal/mol) from the first point to the highest one, and from the last point back.
    public var barriers: (forward: Double, reverse: Double)? {
        guard let f = points.first, let l = points.last, let p = peakIndex else { return nil }
        return ((points[p].energy - f.energy) * 627.509474, (points[p].energy - l.energy) * 627.509474)
    }

    /// The point with every geometry, in order (for a trajectory of the path).
    public var geometries: [Molecule] { points.compactMap(\.geometry) }
}

/// Labels for scanned internal coordinates from 0-based atom indices ("O1–H2", "H3–O1–H2").
public enum ScanCoordinateLabel {
    public static func label(atoms: [Int], in molecule: Molecule) -> String {
        let names = atoms.map { i -> String in
            guard i >= 0, i < molecule.atoms.count else { return "#\(i + 1)" }
            return Elements.symbol(molecule.atoms[i].atomicNumber) + "\(i + 1)"
        }
        let unit = atoms.count == 2 ? "Å" : "°"
        return names.joined(separator: "–") + " (\(unit))"
    }

    /// Bond length (Å), angle or dihedral (degrees) of 0-based atoms in `m`; nil when an index is out of range.
    public static func value(atoms a: [Int], in m: Molecule) -> Double? {
        guard a.allSatisfy({ $0 >= 0 && $0 < m.atoms.count }) else { return nil }
        let p = a.map { m.atoms[$0].position }
        switch p.count {
        case 2: return simd_length(p[1] - p[0])
        case 3:
            let u = simd_normalize(p[0] - p[1]), v = simd_normalize(p[2] - p[1])
            return acos(max(-1, min(1, simd_dot(u, v)))) * 180 / .pi
        case 4:
            let b0 = p[0] - p[1], b1 = simd_normalize(p[2] - p[1]), b2 = p[3] - p[2]
            let v = b0 - simd_dot(b0, b1) * b1, w = b2 - simd_dot(b2, b1) * b1
            return atan2(simd_dot(simd_cross(b1, v), w), simd_dot(v, w)) * 180 / .pi
        default: return nil
        }
    }
}
