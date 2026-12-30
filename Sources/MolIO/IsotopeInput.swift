import Foundation
import MolCore

// Stated isotopes (Atom.isotope) in program inputs: Gaussian "C(Iso=13)" (gaussian.com/molspec), ORCA "H x y z M = 2.014"
// (manual, Vibrational Frequencies ▸ Isotope Shifts), Q-Chem $isotopes with ISOTOPES TRUE (manual, Isotopic Substitutions).
// xtb inputs have none (CalcSpec.notes says so).

public enum IsotopeInput {
    private static let gaussian = "(?i)iso(tope)?\\s*=\\s*([0-9]+)"

    /// The mass number an atom label states: "C(Iso=13)", "H(Iso=2,Fragment=1)", "D", "T".
    public static func massNumber(label: String, z: Int) -> Int? {
        if z == 1, let l = label.first(where: { $0.isLetter }), label.prefix(while: { $0.isLetter }).count == 1 {
            if "Dd".contains(l) { return 2 }
            if "Tt".contains(l) { return 3 }
        }
        guard label.contains("("), let r = label.range(of: gaussian, options: .regularExpression),
              let a = Int(label[r].split(separator: "=").last?.trimmingCharacters(in: .whitespaces) ?? ""), Isotopes.isPossible(a, z: z) else { return nil }
        return a
    }

    /// `label` stating the atom's isotope as it is now, in Gaussian's form.
    static func gaussianLabel(_ label: String, _ a: Atom) -> String {
        guard massNumber(label: label, z: a.atomicNumber) != a.isotope else { return label }
        var l = label
        if ["D", "T"].contains(l.uppercased()) { l = "H" }
        if let r = l.range(of: gaussian, options: .regularExpression) {
            l.removeSubrange(r)
            l = l.replacingOccurrences(of: "(,", with: "(").replacingOccurrences(of: ",,", with: ",").replacingOccurrences(of: ",)", with: ")").replacingOccurrences(of: "()", with: "")
        }
        guard let n = a.isotope else { return l }
        if let p = l.firstIndex(of: "(") { l.insert(contentsOf: "Iso=\(n),", at: l.index(after: p)); return l }
        return l + "(Iso=\(n))"
    }

    /// XYZ text for Calculation Setup's geometry box, isotopes as in a Gaussian input: "H(Iso=2) 0.0 0.0 0.74".
    public static func labelledXYZ(_ m: Molecule) -> String {
        "\(m.atoms.count)\n\(m.title.replacingOccurrences(of: "\n", with: " "))\n" + m.atoms.map {
            String(format: "%@ %.8f %.8f %.8f\n", gaussianLabel(IOElements.symbol($0.atomicNumber), $0), $0.position.x, $0.position.y, $0.position.z)
        }.joined()
    }

    /// The nuclide of a mass written in an input, or nil when no nuclide has it (an average or an invented mass).
    static func massNumber(mass: Double, z: Int) -> Int? {
        guard mass.isFinite, mass > 0.5, mass < 400 else { return nil }
        let a = Int(mass.rounded())
        // Written with few decimals ("2.014", "13.0"): 0.02 u tells them from average masses such as 35.45.
        return Isotopes.isPossible(a, z: z) && abs(Isotopes.mass(z: z, a: a) - mass) < 0.02 ? a : nil
    }

    /// The mass after an ORCA atom's coordinates: "M = 2.014".
    static func orcaMass(_ line: String) -> Double? {
        guard let r = line.range(of: "(?i)(?<![A-Za-z])m\\s*=\\s*[0-9.]+", options: .regularExpression) else { return nil }
        return Double(line[r].split(separator: "=").last?.trimmingCharacters(in: .whitespaces) ?? "")
    }

    /// Q-Chem's section for one substituted run (it computes the ordinary masses first).
    static func qchemSection(_ m: Molecule) -> String {
        let atoms = m.atoms.enumerated().filter { $0.element.isotope != nil }
        return "\n$isotopes\n1 0\n\(atoms.count)\n" + atoms.map { "\($0.offset + 1) \(String(format: "%.6f", $0.element.mass))\n" }.joined() + "$end\n"
    }

    /// Atom index → mass number of a $isotopes section with one substitution and no temperatures of its own; else nil.
    static func qchem(_ body: String, _ m: Molecule) -> [Int: Int]? {
        let rows = body.split(separator: "\n").map { tokens($0).map(String.init) }.filter { !$0.isEmpty }
        guard rows.count >= 2, rows[0] == ["1", "0"], rows[1].count == 1, let n = Int(rows[1][0]), n > 0, rows.count == n + 2 else { return nil }
        var out: [Int: Int] = [:]
        for r in rows.dropFirst(2) {
            guard r.count == 2, let k = Int(r[0]), m.atoms.indices.contains(k - 1), let mass = Double(r[1]),
                  let a = massNumber(mass: mass, z: m.atoms[k - 1].atomicNumber) else { return nil }
            out[k - 1] = a
        }
        return out
    }
}
