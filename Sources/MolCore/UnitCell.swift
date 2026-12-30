import Foundation
import MolSIMD

/// A periodic cell given by its three lattice vectors (Å, Cartesian) and an origin. Crystals (CIF), VASP POSCAR
/// files and extended XYZ carry one; molecules don't. The renderer draws it (RenderOptions.unitCell).
///
/// Windows: the vectors are kept as plain Doubles, not inline SIMD3 values. Molecule holds a cell, and structs
/// holding inline SIMD vectors must not cross async boundaries on Swift-for-Windows (docs/WINDOWS.md,
/// MolSIMD/AsyncCapture.swift). The public API (origin/a/b/c as Vec3, Codable as {origin, a, b, c} arrays)
/// matches the macOS struct.
public struct UnitCell: Sendable, Codable, Hashable {
    /// origin, a, b, c (x, y, z each).
    private var v: [Double]

    private func vec(_ k: Int) -> Vec3 { Vec3(v[3 * k], v[3 * k + 1], v[3 * k + 2]) }
    private mutating func put(_ k: Int, _ x: Vec3) { v[3 * k] = x.x; v[3 * k + 1] = x.y; v[3 * k + 2] = x.z }

    public var origin: Vec3 { get { vec(0) } set { put(0, newValue) } }
    public var a: Vec3 { get { vec(1) } set { put(1, newValue) } }
    public var b: Vec3 { get { vec(2) } set { put(2, newValue) } }
    public var c: Vec3 { get { vec(3) } set { put(3, newValue) } }

    public init(origin: Vec3 = .zero, a: Vec3, b: Vec3, c: Vec3) {
        v = [origin.x, origin.y, origin.z, a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z]
    }

    private enum CodingKeys: String, CodingKey { case origin, a, b, c }

    public init(from decoder: Decoder) throws {
        let k = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ key: CodingKeys) throws -> Vec3 {
            let x = try k.decode([Double].self, forKey: key)
            guard x.count == 3 else { throw DecodingError.dataCorruptedError(forKey: key, in: k, debugDescription: "expected 3 numbers") }
            return Vec3(x[0], x[1], x[2])
        }
        self.init(origin: try k.decodeIfPresent([Double].self, forKey: .origin) == nil ? .zero : try read(.origin),
                  a: try read(.a), b: try read(.b), c: try read(.c))
    }

    public func encode(to encoder: Encoder) throws {
        var k = encoder.container(keyedBy: CodingKeys.self)
        for (key, n) in [(CodingKeys.origin, 0), (.a, 1), (.b, 2), (.c, 3)] { try k.encode(Array(v[(3 * n)..<(3 * n + 3)]), forKey: key) }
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
            if let hidden = disorder?.hidden {
                if k == 0 { out.disorder?.hidden = [] }
                for var at in hidden { at.position += shift; out.disorder?.hidden.append(at) }
            }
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
        func wrap(_ a: inout Atom) {
            var f = cell.fractional(a.position)
            f -= Vec3(floor(f.x), floor(f.y), floor(f.z))
            a.position = cell.cartesian(f)
        }
        for i in out.atoms.indices { wrap(&out.atoms[i]) }
        out.moveHiddenAtoms(wrap)
        return out
    }
}
