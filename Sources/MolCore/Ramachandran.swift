import Foundation
import MolSIMD

// Ramachandran regions, computed here from atom contacts and not copied from a data set: a dipeptide with standard bond
// lengths and angles (N–CA–C 111°) is turned through φ and ψ, and its non-bonded contacts are held against the normal
// and outer limits of Ramachandran & Sasisekharan, Adv. Protein Chem. 1968, 23, 283. The regions are therefore
// approximate: they show where atoms collide, not how often a conformation is found in crystal structures.

public enum RamachandranClass: String, CaseIterable, Sendable { case general, glycine, proline, preProline }

public enum Ramachandran {
    /// Grid step (°); cell k covers -180 + k·step ... -180 + (k + 1)·step.
    public static let step = 5

    /// 72 rows of ψ (from -180) with 72 characters of φ each: "2" inside the normal limits, "1" the outer ones, "0" neither.
    public static let grids: [RamachandranClass: [String]] = {
        var out: [RamachandranClass: [String]] = [:]
        for k in RamachandranClass.allCases {
            out[k] = (0..<72).map { y in
                (0..<72).map { x in String(level(phi: -177.5 + 5 * Double(x), psi: -177.5 + 5 * Double(y), k)) }.joined()
            }
        }
        return out
    }()

    /// The level of the grid cell that φ and ψ fall in: what the plot shows.
    public static func gridLevel(phi: Double, psi: Double, _ kind: RamachandranClass) -> Int {
        func cell(_ a: Double) -> Int { max(0, min(71, Int((a.remainder(dividingBy: 360) + 180) / Double(step)))) }
        return Int(Array(grids[kind]![cell(psi)].utf8)[cell(phi)] - UInt8(ascii: "0"))
    }

    /// The class of a residue: glycine, proline, one before proline, or any other.
    public static func kind(_ name: String, next: String) -> RamachandranClass {
        name == "GLY" ? .glycine : name == "PRO" ? .proline : next == "PRO" ? .preProline : .general
    }

    private enum Kind: Int { case h, n, o, c, m }   // m: CH, CH2, CH3 (their limits differ from those of C=O)
    /// Normal and outer contact limits (Å).
    private static func limits(_ a: Kind, _ b: Kind) -> (Double, Double) {
        switch (min(a.rawValue, b.rawValue), max(a.rawValue, b.rawValue)) {
        case (0, 0): return (2.0, 1.9)
        case (0, _): return (2.4, 2.2)
        case (1, 1), (1, 2), (2, 2): return (2.7, 2.6)
        case (1, _): return (2.9, 2.8)
        case (2, _): return (2.8, 2.7)
        case (3, 3): return (3.0, 2.9)
        default: return (3.2, 3.0)
        }
    }
    // Atoms: 0 C', 1 O', 2 CA' (residue before); 3 N, 4 CA, 5 C, 6 O; 7 N", 8 CA" (after); 9 HA; 10 CB or HA3; 11 H or CD; 12 H" or CD".
    private static let bonds = [(0, 1), (0, 2), (0, 3), (3, 4), (3, 11), (4, 5), (4, 9), (4, 10), (5, 6), (5, 7), (7, 8), (7, 12)]
    /// Pairs at least four bonds apart, without three that stay at their limit whatever the angles (HA…O', the second
    /// HA or CB hydrogen…O' and N…H", or CD" of a proline there).
    private static let pairs: [(Int, Int)] = {
        var d = [[Int]](repeating: [Int](repeating: 99, count: 13), count: 13)
        for i in 0..<13 { d[i][i] = 0 }
        for (a, b) in bonds { d[a][b] = 1; d[b][a] = 1 }
        for k in 0..<13 { for i in 0..<13 { for j in 0..<13 { d[i][j] = min(d[i][j], d[i][k] + d[k][j]) } } }
        var out: [(Int, Int)] = []
        for i in 0..<13 { for j in (i + 1)..<13 where d[i][j] >= 4 && (i, j) != (1, 9) && (i, j) != (3, 12) { out.append((i, j)) } }
        return out
    }()

    /// 2: no contact below the normal limits; 1: none below the outer ones; 0: atoms collide.
    public static func level(phi: Double, psi: Double, _ kind: RamachandranClass) -> Int {
        func put(_ a: Vec3, _ b: Vec3, _ c: Vec3, _ dist: Double, _ angle: Double, _ torsion: Double) -> Vec3 {
            ZMatrix.place(dist: dist, angle: angle, dihedral: torsion, a: a, b: b, c: c)
        }
        // The ring of proline holds φ at -65 ± 15° (MacArthur & Thornton, J. Mol. Biol. 1991, 218, 397); twice that and a little are let through.
        if kind == .proline, abs((phi + 65).remainder(dividingBy: 360)) > 35 { return 0 }
        let n = Vec3.zero, ca = Vec3(1.458, 0, 0), c = put(ca, n, Vec3(0, 1, 0), 1.525, 111, 0)
        let c0 = put(n, ca, c, 1.329, 121.7, phi), n2 = put(c, ca, n, 1.329, 117.2, psi)
        let gly = kind == .glycine, pro = kind == .proline, pre = kind == .preProline
        let at: [Vec3] = [
            c0, put(c0, n, ca, 1.231, 122.7, 0), put(c0, n, ca, 1.525, 116.6, 180), n, ca, c, put(c, ca, n, 1.231, 120.1, psi + 180),
            n2, put(n2, c, ca, 1.458, 121.7, 180), put(ca, n, c, 1.08, 109, 118.5),
            gly ? put(ca, n, c, 1.08, 109, -118.5) : put(ca, n, c, 1.53, 110.5, -122.8),
            pro ? put(n, ca, c, 1.473, 112, phi + 180) : put(n, ca, c, 1.0, 119, phi + 180),
            pre ? put(n2, c, ca, 1.473, 125, 0) : put(n2, c, ca, 1.0, 119.2, 0),
        ]
        let kinds: [Kind] = [.c, .o, .m, .n, .m, .c, .o, .n, .m, .h, gly ? .h : .m, pro ? .m : .h, pre ? .m : .h]
        var out = 2
        for (i, j) in pairs where !(gly && i == 1 && j == 10) {
            let (normal, outer) = limits(kinds[i], kinds[j]), d = VecMath.distance(at[i], at[j])
            if d < outer { return 0 }
            if d < normal { out = 1 }
        }
        return out
    }
}
