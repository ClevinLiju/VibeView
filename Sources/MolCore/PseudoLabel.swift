import Foundation

// Free-text atom labels ("R1", "Ar", "R'") on generic atoms: `Atom.pseudoLabel`. They are drawn in 2D in place of the
// element symbol and kept in MDL files as R-groups (R# + M  RGP) or atom aliases (A  n + text line).

public enum PseudoLabel {
    /// Trimmed text without control characters, at most one MDL line (80); nil when nothing is left.
    public static func clean(_ s: String?) -> String? {
        guard let s else { return nil }
        let kept = String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        let t = String(kept.trimmingCharacters(in: .whitespaces).prefix(80)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    /// n of a label "R<n>" (1…999, as M  RGP can hold it); nil for any other text ("R", "R01", "R1a").
    public static func rGroup(_ s: String) -> Int? {
        guard s.hasPrefix("R"), let n = Int(s.dropFirst()), (1...999).contains(n), s == "R\(n)" else { return nil }
        return n
    }

    /// "R12" → ("R", "12"); no digits when the label ends otherwise or is only digits.
    public static func splitTrailingDigits(_ s: String) -> (base: String, digits: String) {
        let digits = String(s.reversed().prefix { $0.isASCII && $0.isNumber }.reversed())
        return digits.count == s.count ? (s, "") : (String(s.dropLast(digits.count)), digits)
    }

    // MARK: MDL files

    /// Atom-block symbol of a labelled atom ("R#", "*" or the element's own); nil without a label.
    public static func mdlSymbol(_ a: Atom) -> String? {
        guard let l = a.pseudoLabel, a.atomicNumber == 0 else { return nil }
        return rGroup(l) != nil ? "R#" : "*"
    }

    /// V2000 property lines for the labels of `m`: aliases, then M  RGP (eight atoms a line).
    public static func mdlPropertyLines(_ m: Molecule) -> String {
        var out = "", groups: [(Int, Int)] = []
        for (i, a) in m.atoms.enumerated() {
            guard let l = a.pseudoLabel else { continue }
            if a.atomicNumber == 0, let n = rGroup(l) { groups.append((i + 1, n)) } else { out += "A  " + pad(i + 1) + "\n" + l + "\n" }
        }
        return out + mdlLines("M  RGP", groups) + mdlLines("M  ISO", m.atoms.enumerated().compactMap { i, a in a.isotope.map { (i + 1, $0) } })
    }

    private static func pad(_ v: Int) -> String { let s = String(v); return String(repeating: " ", count: max(0, 3 - s.count)) + s }

    /// Property lines of (atom, value) pairs, eight to a line.
    private static func mdlLines(_ head: String, _ pairs: [(Int, Int)]) -> String {
        stride(from: 0, to: pairs.count, by: 8).map { k in
            let part = pairs[k..<min(k + 8, pairs.count)]
            return head + pad(part.count) + part.map { " " + pad($0.0) + " " + pad($0.1) }.joined() + "\n"
        }.joined()
    }
}

/// Advance widths of Arial / Helvetica, the font of the 2D drawings.
public enum TextMetrics {
    /// 1/1000 em for ASCII 32…126.
    public static let helvetica: [Int] = [
        278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556, 556, 556, 556, 556,
        556, 556, 278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778,
        667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556, 333, 556, 556, 500, 556, 556, 278, 556,
        556, 222, 222, 500, 222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
    ]

    /// Width of `s` in em. Characters outside ASCII count as a digit's width, primes (′ ″ ’) as an apostrophe's.
    public static func width(_ s: some StringProtocol) -> Double {
        var w = 0
        for u in s.unicodeScalars {
            switch u.value {
            case 32...126: w += helvetica[Int(u.value) - 32]
            case 0x2019, 0x2032: w += 191
            case 0x2033: w += 355
            default: w += 556
            }
        }
        return Double(w) / 1000
    }
}
