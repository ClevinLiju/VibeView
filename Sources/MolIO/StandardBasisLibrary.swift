import Foundation

/// Standard basis sets VibeView carries, to rebuild the basis of a Gaussian log that prints MO coefficients
/// (`pop=full`) but not the basis (`gfinput`). Data in `StandardBasisData.swift` (Gaussian general-basis format,
/// as printed by Gaussian's gfinput, so exponents and contraction coefficients match what the program used).
public enum StandardBasisLibrary {
    public struct Shell: Sendable, Equatable {
        /// "S", "P", "SP", "D", "F", ...
        public var type: String
        public var exponents: [Double]
        public var coefficients: [Double]
        public var spCoefficients: [Double]?
    }

    /// Canonical key: upper case without "-" and blanks, "*" spelled out ("6-31G*" → "631G(D)", "6-31G**" →
    /// "631G(D,P)", "def2-SVP" and Gaussian's "Def2SVP" → "DEF2SVP").
    public static func key(_ name: String) -> String {
        var n = name.uppercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
        if n.hasSuffix("**") { n = String(n.dropLast(2)) + "(D,P)" } else if n.hasSuffix("*") { n = String(n.dropLast()) + "(D)" }
        return n
    }

    static let table: [String: [Int: [Shell]]] = {
        var out: [String: [Int: [Shell]]] = [:]
        for (name, text) in StandardBasisData.sets { out[key(name)] = parse(text) }
        return out
    }()

    /// Names (as stored) of the basis sets in the library.
    public static var names: [String] { StandardBasisData.sets.map(\.0) }

    /// The library has this basis (for at least one element).
    public static func knows(_ name: String) -> Bool { table[key(name)] != nil }

    /// Shells per atom, or nil when the basis or an element is missing.
    public static func shells(basis name: String, atomicNumbers: [Int]) -> [[Shell]]? {
        guard let set = table[key(name)] else { return nil }
        var out: [[Shell]] = []
        for z in atomicNumbers {
            guard let s = set[z] else { return nil }
            out.append(s)
        }
        return out
    }

    /// Elements covered by `name`.
    public static func elements(basis name: String) -> [Int] { (table[key(name)] ?? [:]).keys.sorted() }

    /// "-Z 0" or "Sym 0" atom headers, shell lines "S 3 1.00", primitive lines, "****" terminators.
    static func parse(_ text: String) -> [Int: [Shell]] {
        var out: [Int: [Shell]] = [:]
        let lines = splitLines(text).map { tokens($0) }
        var z: Int? = nil
        var i = 0
        while i < lines.count {
            let t = lines[i]
            i += 1
            if t.isEmpty { continue }
            if t[0] == "****" { z = nil; continue }
            if z == nil {
                z = Int(t[0]) ?? IOElements.atomicNumber(label: String(t[0]))
                if let zz = z { out[zz] = [] }
                continue
            }
            guard t.count >= 2, let np = Int(t[1]) else { continue }
            let type = t[0].uppercased()
            var s = Shell(type: type, exponents: [], coefficients: [], spCoefficients: type == "SP" ? [] : nil)
            for _ in 0..<np where i < lines.count {
                let v = lines[i].compactMap { parseFortranDouble($0) }
                i += 1
                guard v.count >= 2 else { continue }
                s.exponents.append(v[0]); s.coefficients.append(v[1])
                if type == "SP" { s.spCoefficients!.append(v.count > 2 ? v[2] : 0) }
            }
            out[z!, default: []].append(s)
        }
        return out
    }
}
