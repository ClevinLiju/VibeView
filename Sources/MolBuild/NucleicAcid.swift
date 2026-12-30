import Foundation
import MolSIMD
import MolCore

// Regular B-DNA. Every base pair is planar, in the standard reference frame (Olson et al., J. Mol. Biol. 2001, 313, 229), and each step
// turns by 36.0° and climbs by 3.38 Å, the values of fibre diffraction (Arnott & Hukins 1972). A fibre model's coordinates are not used:
// the sugar–phosphate chain was fitted to standard bond lengths, angles, sugar pucker and mean torsions by windows/dev/nucleic-backbone.js,
// which prints the table below. The second strand follows from the pair's twofold axis.

public enum NucleicAcidBuilder {
    public static let limit = 200

    static let twist = 36.0, rise = 3.38
    /// Displacement of the pairs from the helix axis (Å, along their short axis) and their inclination (°).
    private static let displacement = -0.89, inclination = 0.1
    /// Sugar and phosphate of a nucleotide in its base's reference frame.
    private static let backbone: [(String, Double, Double, Double)] = [
        ("P", 0.204, 9.548, -1.160), ("OP1", -0.369, 10.918, -1.179), ("OP2", 1.371, 9.254, -0.290), ("O5'", -0.949, 8.510, -0.802),
        ("C5'", -2.125, 8.410, -1.618), ("C4'", -3.078, 7.386, -1.050), ("O4'", -2.528, 6.057, -1.238), ("C3'", -3.361, 7.519, 0.443),
        ("O3'", -4.735, 7.258, 0.715), ("C2'", -2.450, 6.466, 1.062), ("C1'", -2.479, 5.375, 0.000),
    ]

    /// Bases in the reference frame, z = 0. The first atom is bonded to C1′ (one place for all; the frames' own are within 0.03 Å of it).
    private static let bases: [Character: (atoms: [(String, Double, Double)], bonds: String, hydrogens: String)] = [
        "A": ([("N9", -1.291, 4.498), ("C8", 0.024, 4.897), ("N7", 0.877, 3.902), ("C5", 0.071, 2.771), ("C6", 0.369, 1.398), ("N6", 1.611, 0.909),
                                ("N1", -0.668, 0.532), ("C2", -1.912, 1.023), ("N3", -2.320, 2.290), ("C4", -1.267, 3.124)],
              "N9-C8 C8=N7 N7-C5 C5-C6 C6-N6 C6=N1 N1-C2 C2=N3 N3-C4 C4=C5 C4-N9", "N6:H61,H62"),
        "G": ([("N9", -1.289, 4.551), ("C8", 0.023, 4.962), ("N7", 0.870, 3.969), ("C5", 0.071, 2.833), ("C6", 0.424, 1.460), ("O6", 1.554, 0.955),
                                ("N1", -0.700, 0.641), ("C2", -1.999, 1.087), ("N2", -2.949, 0.139), ("N3", -2.342, 2.364), ("C4", -1.265, 3.177)],
              "N9-C8 C8=N7 N7-C5 C5-C6 C6=O6 C6-N1 N1-C2 C2-N2 C2=N3 N3-C4 C4=C5 C4-N9", "N1:H1 N2:H21,H22"),
        "C": ([("N1", -1.285, 4.542), ("C2", -1.472, 3.158), ("O2", -2.628, 2.709), ("N3", -0.391, 2.344), ("C4", 0.837, 2.868), ("N4", 1.875, 2.027),
                                ("C5", 1.056, 4.275), ("C6", -0.023, 5.068)],
              "N1-C2 C2=O2 C2-N3 N3=C4 C4-N4 C4-C5 C5=C6 C6-N1", "N4:H41,H42"),
        "T": ([("N1", -1.284, 4.500), ("C2", -1.462, 3.135), ("O2", -2.562, 2.608), ("N3", -0.298, 2.407), ("C4", 0.994, 2.897), ("O4", 1.944, 2.119),
                                ("C5", 1.106, 4.338), ("C7", 2.466, 4.961), ("C6", -0.024, 5.057)],
              "N1-C2 C2=O2 C2-N3 N3-C4 C4=O4 C4-C5 C5-C7 C5=C6 C6-N1", "N3:H3"),
    ]

    /// `sequence` is read 5′→3′ and becomes chain A; with `double`, its complement is chain B, also numbered from its 5′ end. Both ends are hydroxyls.
    public static func build(_ sequence: String, double: Bool = true, cancelled: () -> Bool = { false }) throws -> Molecule {
        let typed = PeptideBuilder.letters(sequence), known = "ACGT"
        guard !typed.isEmpty else { throw PolymerError.empty }
        guard typed.count <= limit else { throw PolymerError.tooLong(typed.count, limit: limit) }
        if typed.contains("U") { throw PolymerError.rna }
        if let bad = typed.first(where: { !known.contains($0) }) { throw PolymerError.letter(bad, known) }
        let pairs: [Character: Character] = ["A": "T", "T": "A", "G": "C", "C": "G"]
        let n = typed.count, c = cos(inclination * .pi / 180), s = sin(inclination * .pi / 180)
        /// From the reference frame of pair k into the helix (its axis is z).
        func placed(_ p: Vec3, _ k: Int, second: Bool) -> Vec3 {
            let q = second ? Vec3(p.x, -p.y, -p.z) : p
            let r = Vec3(q.x + displacement, c * q.y - s * q.z, s * q.y + c * q.z), t = Double(k) * twist * .pi / 180
            return Vec3(cos(t) * r.x - sin(t) * r.y, sin(t) * r.x + cos(t) * r.y, r.z + (Double(k) - Double(n - 1) / 2) * rise)
        }
        var out = Molecule()
        for second in double ? [false, true] : [false] {
            var link: Int?
            for step in 0..<n {
                if cancelled() { throw PolymerError.cancelled }
                let k = second ? n - 1 - step : step, letter = second ? pairs[typed[k]]! : typed[k], base = bases[letter]!
                var r = ResidueSketch()
                func at(_ x: Double, _ y: Double, _ z: Double = 0) -> Vec3 { placed(Vec3(x, y, z), k, second: second) }
                for (name, x, y, z) in backbone where step > 0 || !(name.hasSuffix("P") || name.hasPrefix("OP")) { r.add(name, at(x, y, z)) }
                for (name, x, y) in base.atoms { r.add(name, at(x, y)) }
                if step > 0 { r.bond("P", "OP1", .double); r.bond("P", "OP2"); r.bond("P", "O5'") }
                for (a, b) in [("O5'", "C5'"), ("C5'", "C4'"), ("C4'", "O4'"), ("C4'", "C3'"), ("C3'", "O3'"), ("C3'", "C2'"), ("C2'", "C1'"), ("C1'", "O4'"), ("C1'", base.atoms[0].0)] { r.bond(a, b) }
                for b in base.bonds.split(separator: " ") {
                    let ends = b.split(whereSeparator: { $0 == "-" || $0 == "=" }).map(String.init)
                    r.bond(ends[0], ends[1], b.contains("=") ? .double : .single)
                }
                func hydroxyl(_ h: String, _ o: String, _ a: String, _ b: String, _ torsion: Double) {
                    r.add(h, ZMatrix.place(dist: 0.97, angle: 108, dihedral: torsion, a: r.at(o), b: r.at(a), c: r.at(b)), on: o)
                }
                if step == 0 { hydroxyl("HO5'", "O5'", "C5'", "C4'", 180) }
                if step == n - 1 { hydroxyl("HO3'", "O3'", "C3'", "C4'", 180) }
                for h in base.hydrogens.split(separator: " ") {
                    let part = h.split(separator: ":").map(String.init)
                    r.hydrogens(part[1].split(separator: ",").map(String.init), on: part[0], inPlane: true)
                }
                r.carbonHydrogens(before: ["C5'": "C4'", "C2'": "C1'"], skip: [])
                // H5′ is pro-S, H5″ pro-R; H2″ is on the side of O3′.
                r.order("H5'", "H5''", chiral: ("C5'", "O5'", "C4'"))
                r.order("H2'", "H2''", chiral: ("C2'", "C1'", "C3'"))
                let names = r.append(to: &out, tag: ResidueTag(name: "D\(letter)", chain: second ? "B" : "A", seq: step + 1))
                if let l = link { out.bonds.append(Bond(l, names["P"]!)) }
                link = names["O3'"]
            }
        }
        out.charge = -(n - 1) * (double ? 2 : 1)
        out.title = "B-DNA \(n <= 30 ? String(typed) : "\(n) \(double ? "base pairs" : "nucleotides")")"
        return out
    }
}

extension ResidueSketch {
    /// Exchanges two hydrogens of a CH₂ where needed, so that the second one is the pro-R one: seen with the first one behind, the way
    /// a → b → second goes clockwise.
    mutating func order(_ first: String, _ second: String, chiral: (center: String, a: String, b: String)) {
        let p = at(chiral.center), i = index(first)!, j = index(second)!
        if simd_dot(simd_cross(at(chiral.a) - p, at(chiral.b) - p), m.atoms[j].position - p) > 0 {
            (m.atoms[i].position, m.atoms[j].position) = (m.atoms[j].position, m.atoms[i].position)
        }
    }
}
