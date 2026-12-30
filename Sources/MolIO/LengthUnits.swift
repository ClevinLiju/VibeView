import Foundation
import MolSIMD
import MolCore

/// Coordinates that were probably not written in Å. An XYZ file doesn't say its unit: MD tools write nm, some quantum
/// chemistry programs bohr. Judged by the distance of every atom to its nearest neighbour, divided by the sum of their
/// covalent radii (about 1 for bonded atoms). Only what fits the other unit well is reported: single atoms, noble gases,
/// metals, traces of one atom per residue and coarse-grained beads say nothing.
public enum LengthUnits: String, Sendable, CaseIterable {
    case nanometre = "nm", bohr

    /// Å per unit.
    public var factor: Double { self == .nanometre ? 10 : 0.529177210903 }

    /// The unit the frames seem to be in; nil: Å, or no telling. The first and the last must agree, so a scan that ends with
    /// atoms pushed together or pulled apart is not taken for one.
    public static func suspected(_ frames: [Molecule]) -> LengthUnits? {
        guard let first = frames.first, let last = frames.last, let u = suspected(last) else { return nil }
        return frames.count == 1 || suspected(first) == u ? u : nil
    }

    static func suspected(_ m: Molecule) -> LengthUnits? {
        let atoms = Array(m.atoms.lazy.filter { $0.atomicNumber > 0 }.prefix(20_000))   // the first ones are enough
        guard atoms.count >= 2 else { return nil }
        let radius = atoms.map(\.element.covalentRadius), longest = 2 * (radius.max() ?? 1), positions = atoms.map(\.position)

        /// The neighbour with the smallest distance per sum of radii, up to `limit` of these; infinite: none.
        func nearest(_ limit: Double) -> [(ratio: Double, partner: Int)]? {
            let reach = limit * longest
            guard let pairs = NeighborGrid(positions: positions, cellSize: reach).pairs(within: reach, atMost: 300 * atoms.count) else { return nil }
            var out = [(ratio: Double, partner: Int)](repeating: (.infinity, -1), count: atoms.count)
            for (i, j) in pairs {
                let q = simd_length(positions[i] - positions[j]) / (radius[i] + radius[j])
                if q < out[i].ratio { out[i] = (q, j) }
                if q < out[j].ratio { out[j] = (q, i) }
            }
            return out
        }

        // nm: nearly every atom has a neighbour at a tenth of a bond length, which no structure in Å has.
        if let near = nearest(0.13), Double(near.filter { $0.ratio > 0.07 && $0.ratio < 0.13 }.count) >= 0.9 * Double(atoms.count),
           !near.contains(where: { $0.ratio < 0.05 }) { return .nanometre }

        // bohr: bonds 1.89 times too long, for every atom. Hydrogens next to hydrogens are a model (H chains), and oxygens
        // without hydrogens (water in low-resolution models) are 2.1 times a bond apart in Å.
        guard atoms.count >= 4, let near = nearest(1.09 / LengthUnits.bohr.factor) else { return nil }
        let nonmetals: Set<Int> = [1, 5, 6, 7, 8, 9, 14, 15, 16, 17, 34, 35, 53]
        var counted = 0, fits = 0
        for (i, n) in near.enumerated() where nonmetals.contains(atoms[i].atomicNumber) {
            if n.ratio < 1.35 { return nil }   // a normal bond
            counted += 1
            let r = n.ratio * LengthUnits.bohr.factor
            if r > 0.74, r < 1.09, atoms[i].atomicNumber != 1 || atoms[n.partner].atomicNumber != 1 { fits += 1 }
        }
        return counted >= 4 && 2 * counted >= atoms.count && Double(fits) >= 0.95 * Double(counted) ? .bohr : nil
    }
}

extension Molecule {
    /// The structure with its coordinates (and cell) read as `unit` instead of Å.
    public func converted(from unit: LengthUnits) -> Molecule {
        var m = self
        let f = unit.factor
        for i in m.atoms.indices { m.atoms[i].position *= f }
        m.moveHiddenAtoms { $0.position *= f }
        if let c = m.cell { m.cell = UnitCell(origin: c.origin * f, a: c.a * f, b: c.b * f, c: c.c * f) }
        m.bonds = []   // perceived again: at the wrong scale they mean nothing
        m.lengthScale = (m.lengthScale ?? 1) * f
        return m
    }
}
