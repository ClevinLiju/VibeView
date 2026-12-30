import Foundation

// Isotopes: `Atom.isotope` is a mass number (nil = the natural mixture). Masses in u (AME atomic mass evaluations, to about 1e-6).

public enum Isotopes {
    /// Mass numbers an atom may be given: at least one nucleon per proton, and no more neutrons than any known nuclide has.
    public static func isPossible(_ a: Int, z: Int) -> Bool { z > 0 && z <= Elements.maxAtomicNumber && a >= z && a <= 3 * z + 6 }

    private static let table: [Int: [Int: Double]] = [
        1: [1: 1.007825, 2: 2.014102, 3: 3.016049], 2: [3: 3.016029, 4: 4.002603], 3: [6: 6.015123, 7: 7.016003],
        4: [9: 9.012183], 5: [10: 10.012937, 11: 11.009305], 6: [11: 11.011433, 12: 12.0, 13: 13.003355, 14: 14.003242],
        7: [13: 13.005739, 14: 14.003074, 15: 15.000109], 8: [15: 15.003066, 16: 15.994915, 17: 16.999132, 18: 17.999160],
        9: [18: 18.000937, 19: 18.998403], 11: [23: 22.989769], 12: [24: 23.985042, 25: 24.985837, 26: 25.982593], 13: [27: 26.981538],
        14: [28: 27.976927, 29: 28.976495, 30: 29.973770], 15: [31: 30.973762, 32: 31.973908, 33: 32.971726],
        16: [32: 31.972071, 33: 32.971459, 34: 33.967867, 35: 34.969032, 36: 35.967081], 17: [35: 34.968853, 36: 35.968307, 37: 36.965903],
        19: [39: 38.963706, 40: 39.963998, 41: 40.961825], 20: [40: 39.962591, 42: 41.958618, 43: 42.958766, 44: 43.955481],
        24: [50: 49.946041, 52: 51.940505, 53: 52.940646, 54: 53.938877], 25: [55: 54.938043],
        26: [54: 53.939608, 56: 55.934936, 57: 56.935392, 58: 57.933274], 27: [59: 58.933194, 60: 59.933816],
        28: [58: 57.935342, 60: 59.930785, 61: 60.931055, 62: 61.928345, 64: 63.927966], 29: [63: 62.929597, 65: 64.927790],
        30: [64: 63.929142, 66: 65.926034, 67: 66.927127, 68: 67.924844, 70: 69.925319],
        34: [74: 73.922476, 76: 75.919214, 77: 76.919914, 78: 77.917309, 80: 79.916522, 82: 81.916700],
        35: [79: 78.918338, 81: 80.916290], 53: [123: 122.905590, 125: 124.904629, 127: 126.904472, 131: 130.906126],
    ]

    /// Mass of a nuclide. One that isn't in the table gets its mass number and the mass defect of the element's main isotope,
    /// which is right to a few hundredths of a u.
    public static func mass(z: Int, a: Int) -> Double {
        if let m = table[z]?[a] { return m }
        let main = Molecule.monoMass(z)
        return Double(a) + (main - main.rounded())
    }
}

extension Atom {
    /// Mass in u: the stated isotope's, else the standard atomic weight.
    public var mass: Double { isotope.map { Isotopes.mass(z: atomicNumber, a: $0) } ?? element.mass }
    /// "D", "T", "¹³C"…: the symbol with a stated isotope as people write it.
    public var isotopeSymbol: String {
        guard let a = isotope else { return Elements.symbol(atomicNumber) }
        if atomicNumber == 1, a == 2 || a == 3 { return a == 2 ? "D" : "T" }
        let digits: [Character] = ["⁰", "¹", "²", "³", "⁴", "⁵", "⁶", "⁷", "⁸", "⁹"]
        return String(String(a).compactMap { $0.wholeNumberValue.map { digits[$0] } }) + Elements.symbol(atomicNumber)
    }
}

extension Molecule {
    public var hasIsotopes: Bool { atoms.contains { $0.isotope != nil } }

    /// Hill formula with the stated isotopes apart, after their element: "CDCl₃" is CDCl3, labelled acetic acid C[13C]H4O2.
    /// Without stated isotopes this is `formula`, which names elements only and is what databases use.
    public var isotopicFormula: String {
        guard hasIsotopes else { return formula }
        var counts: [Int: [Int: Int]] = [:]   // element → mass number (0: natural) → atoms
        for a in atoms where a.atomicNumber > 0 { counts[a.atomicNumber, default: [:]][a.isotope ?? 0, default: 0] += 1 }
        let carbon = counts[6] != nil
        func place(_ z: Int) -> (Int, String) { (carbon ? (z == 6 ? 0 : z == 1 ? 1 : 2) : 2, Elements.symbol(z)) }
        return counts.keys.sorted { place($0) < place($1) }.flatMap { z in
            counts[z]!.sorted { $0.key < $1.key }.map { a, n in
                let s = a == 0 ? Elements.symbol(z) : z == 1 && a == 2 ? "D" : z == 1 && a == 3 ? "T" : "[\(a)\(Elements.symbol(z))]"
                return n == 1 ? s : "\(s)\(n)"
            }
        }.joined()
    }
}

public struct IsotopeError: LocalizedError, CustomStringConvertible, Equatable {
    public var description: String
    public var errorDescription: String? { description }
}

extension Molecule {
    /// States the isotope of some atoms (nil: the natural mixture); throws when one of them has no such isotope.
    public mutating func setIsotope(_ mass: Int?, atoms chosen: some Collection<Int>) throws {
        if let mass, let i = chosen.first(where: { !Isotopes.isPossible(mass, z: atoms[$0].atomicNumber) }) {
            throw IsotopeError(description: "\(atoms[i].element.name) has no isotope with mass number \(mass).")
        }
        for i in chosen { atoms[i].isotope = mass }
    }
}
