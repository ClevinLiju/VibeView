import Foundation
import simd

/// A periodic cell given by its three lattice vectors (Å, Cartesian) and an origin. Crystals (CIF), VASP POSCAR
/// files and extended XYZ carry one; molecules don't. The renderer draws it (RenderOptions.unitCell).
public struct UnitCell: Sendable, Codable, Hashable {
    public var origin: Vec3
    public var a: Vec3
    public var b: Vec3
    public var c: Vec3

    public init(origin: Vec3 = .zero, a: Vec3, b: Vec3, c: Vec3) {
        self.origin = origin; self.a = a; self.b = b; self.c = c
    }

    /// From lengths (Å) and angles (degrees) in the usual setting: a along x, b in the xy plane.
    /// Impossible angle sets give a flat cell (volume 0); check `volume` when the numbers come from a file.
    public init(a la: Double, b lb: Double, c lc: Double, alpha: Double, beta: Double, gamma: Double, origin: Vec3 = .zero) {
        let r = Double.pi / 180
        let (ca, cb, cg, sg) = (cos(alpha * r), cos(beta * r), cos(gamma * r), sin(gamma * r))
        let cx = lc * cb
        let cy = abs(sg) > 1e-12 ? lc * (ca - cb * cg) / sg : 0
        let cz = max(0, lc * lc - cx * cx - cy * cy).squareRoot()
        self.init(origin: origin, a: Vec3(la, 0, 0), b: Vec3(lb * cg, lb * sg, 0), c: Vec3(cx, cy, cz))
    }

    public var matrix: simd_double3x3 { simd_double3x3(columns: (a, b, c)) }

    public var lengths: Vec3 { Vec3(simd_length(a), simd_length(b), simd_length(c)) }

    /// α (b,c), β (a,c), γ (a,b) in degrees.
    public var angles: Vec3 {
        func ang(_ u: Vec3, _ v: Vec3) -> Double {
            acos(max(-1, min(1, simd_dot(u, v) / (simd_length(u) * simd_length(v))))) * 180 / .pi
        }
        return Vec3(ang(b, c), ang(a, c), ang(a, b))
    }

    public var volume: Double { abs(simd_dot(a, simd_cross(b, c))) }

    public func cartesian(_ frac: Vec3) -> Vec3 { origin + a * frac.x + b * frac.y + c * frac.z }
    public func fractional(_ cart: Vec3) -> Vec3 { matrix.inverse * (cart - origin) }

    /// The 8 corners, index bits (i,j,k) -> origin + i*a + j*b + k*c, i = bit0.
    public var corners: [Vec3] {
        (0..<8).map { (n: Int) -> Vec3 in
            let i = Double(n & 1), j = Double((n >> 1) & 1), k = Double((n >> 2) & 1)
            let ab: Vec3 = i * a + j * b
            return origin + ab + k * c
        }
    }
    /// The 12 edges as corner-index pairs.
    public static let edges: [(Int, Int)] = [(0,1),(2,3),(4,5),(6,7),(0,2),(1,3),(4,6),(5,7),(0,4),(1,5),(2,6),(3,7)]

    /// "a 5.430  b 5.430  c 5.430 Å · α 90.0  β 90.0  γ 90.0°"
    public var summary: String {
        let l = lengths, g = angles
        return String(format: "a %.3f  b %.3f  c %.3f Å · α %.1f  β %.1f  γ %.1f°", l.x, l.y, l.z, g.x, g.y, g.z)
    }
}

public extension Molecule {
    /// The atoms repeated `na × nb × nc` times along the lattice vectors; the cell grows to match.
    /// Bonds are copied within each image (bonds across image boundaries are left for bond perception).
    func supercell(_ na: Int, _ nb: Int, _ nc: Int) -> Molecule {
        guard let cell, na >= 1, nb >= 1, nc >= 1 else { return self }
        var out = self
        out.atoms = []
        out.bonds = []
        let n = atoms.count
        var k = 0
        for i in 0..<na { for j in 0..<nb { for l in 0..<nc {
            let shift = cell.a * Double(i) + cell.b * Double(j) + cell.c * Double(l)
            for var at in atoms {
                at.position += shift
                at.id = out.atoms.count
                out.atoms.append(at)
            }
            for bd in bonds { out.bonds.append(Bond(bd.a + k * n, bd.b + k * n, order: bd.order)) }
            k += 1
        } } }
        out.cell = UnitCell(origin: cell.origin, a: cell.a * Double(na), b: cell.b * Double(nb), c: cell.c * Double(nc))
        return out
    }

    /// Density in g/cm³ of the atoms in the cell, or nil without a cell.
    var cellDensity: Double? {
        guard let cell, cell.volume > 1e-9 else { return nil }
        let grams = masses.reduce(0, +) / 6.02214076e23
        return grams / (cell.volume * 1e-24)
    }

    /// Moves every atom into the cell (fractional coordinates in [0, 1)).
    func wrappedIntoCell() -> Molecule {
        guard let cell else { return self }
        var out = self
        for i in out.atoms.indices {
            var f = cell.fractional(out.atoms[i].position)
            f -= Vec3(floor(f.x), floor(f.y), floor(f.z))
            out.atoms[i].position = cell.cartesian(f)
        }
        return out
    }
}
