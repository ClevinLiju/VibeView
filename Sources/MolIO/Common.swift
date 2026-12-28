import Foundation
import MolCore

// Shared helpers for all MolIO readers/writers (owned by Lead 2).

/// Bohr → Ångström (CODATA 2018).
public let bohrToAngstrom: Double = 0.529177210903
public let angstromToBohr: Double = 1.0 / 0.529177210903

public enum MolIOError: Error, CustomStringConvertible, Equatable {
    case unreadable(String)                                  // path or reason
    case parse(format: String, line: Int?, message: String)  // line is 1-based when known
    case unsupported(String)

    public var description: String {
        switch self {
        case .unreadable(let s): return "cannot read \(s)"
        case .parse(let f, let l, let m): return "\(f) parse error\(l.map { " at line \($0)" } ?? ""): \(m)"
        case .unsupported(let s): return "unsupported: \(s)"
        }
    }
}

/// Private element lookup (to be replaced by Lead 1's MolCore element table once it lands).
/// Z = 0 is used for dummy / ghost atoms ("X", "Bq").
public enum IOElements {
    public static let symbols: [String] = [
        "X",
        "H", "He", "Li", "Be", "B", "C", "N", "O", "F", "Ne",
        "Na", "Mg", "Al", "Si", "P", "S", "Cl", "Ar", "K", "Ca",
        "Sc", "Ti", "V", "Cr", "Mn", "Fe", "Co", "Ni", "Cu", "Zn",
        "Ga", "Ge", "As", "Se", "Br", "Kr", "Rb", "Sr", "Y", "Zr",
        "Nb", "Mo", "Tc", "Ru", "Rh", "Pd", "Ag", "Cd", "In", "Sn",
        "Sb", "Te", "I", "Xe", "Cs", "Ba", "La", "Ce", "Pr", "Nd",
        "Pm", "Sm", "Eu", "Gd", "Tb", "Dy", "Ho", "Er", "Tm", "Yb",
        "Lu", "Hf", "Ta", "W", "Re", "Os", "Ir", "Pt", "Au", "Hg",
        "Tl", "Pb", "Bi", "Po", "At", "Rn", "Fr", "Ra", "Ac", "Th",
        "Pa", "U", "Np", "Pu", "Am", "Cm", "Bk", "Cf", "Es", "Fm",
        "Md", "No", "Lr", "Rf", "Db", "Sg", "Bh", "Hs", "Mt", "Ds",
        "Rg", "Cn", "Nh", "Fl", "Mc", "Lv", "Ts", "Og",
    ]
    private static let table: [String: Int] = {
        var d: [String: Int] = [:]
        for (z, s) in symbols.enumerated() { d[s.uppercased()] = z }
        d["BQ"] = 0; d["GH"] = 0; d["D"] = 1; d["T"] = 1
        return d
    }()

    /// Symbol for Z ("X" for 0 or out-of-range).
    public static func symbol(_ z: Int) -> String { (z >= 0 && z < symbols.count) ? symbols[z] : "X" }

    /// Exact symbol match, case-insensitive ("cl", "CL", "Cl" → 17).
    public static func atomicNumber(exact s: String) -> Int? { table[s.uppercased()] }

    /// Lenient match for labels such as "C1", "C-CA-0.1", "Cl(Fragment=2)", "H_a", "16" (numeric Z).
    public static func atomicNumber(label raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if let z = Int(s), z >= 0, z < symbols.count { return z }
        let letters = s.prefix { $0.isLetter }
        guard !letters.isEmpty else { return nil }
        if letters.count >= 2, let z = table[String(letters.prefix(2)).uppercased()] { return z }
        return table[String(letters.prefix(1)).uppercased()]
    }
}

// Byte-level text search. Foundation's `contains` / `range(of:)` on Swift strings walk the text Character by
// Character; on a 30 MB output, each whole-text search, or each test repeated on all 400 000 lines, cost about half a
// second. These compare UTF-8 bytes (`memmem`) and give the same answer for the ASCII markers the readers look for.
extension StringProtocol {
    /// True when `needle` occurs in the text (exact, case-sensitive byte match).
    @inline(__always)
    func fastContains(_ needle: String) -> Bool { fastRange(of: needle) != nil }

    /// Range of the first occurrence of `needle` (exact, case-sensitive byte match).
    func fastRange(of needle: String) -> Range<Index>? {
        var n = needle
        let found: Int?? = utf8.withContiguousStorageIfAvailable { hay -> Int? in
            n.withUTF8 { nd -> Int? in
                guard nd.count > 0, hay.count >= nd.count, let hb = hay.baseAddress, let nb = nd.baseAddress,
                      let p = memmem(hb, hay.count, nb, nd.count) else { return nil }
                return UnsafeRawPointer(p) - UnsafeRawPointer(hb)
            }
        }
        guard let found else { return range(of: needle) }   // non-contiguous (bridged) text: Foundation's search
        guard let off = found else { return nil }
        let lo = utf8.index(utf8.startIndex, offsetBy: off)
        let hi = utf8.index(lo, offsetBy: needle.utf8.count)
        return lo..<hi
    }
}

/// The text without leading and trailing spaces and tabs, as a slice (byte-level; Foundation's
/// `trimmingCharacters(in: .whitespaces)` makes a new string and is slow when run on every line of a big output).
@inline(__always)
func trimBlanks<S: StringProtocol>(_ s: S) -> Substring where S.SubSequence == Substring {
    let r: Range<Int>? = s.utf8.withContiguousStorageIfAvailable { b -> Range<Int> in
        var lo = 0, hi = b.count
        while lo < hi, b[lo] == 32 || b[lo] == 9 { lo += 1 }
        while hi > lo, b[hi - 1] == 32 || b[hi - 1] == 9 { hi -= 1 }
        return lo..<hi
    }
    guard let r else { return Substring(s.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))) }   // bridged text
    let u = s.utf8
    let lo = u.index(u.startIndex, offsetBy: r.lowerBound)
    return s[lo..<u.index(lo, offsetBy: r.count)]
}

/// Split text into lines, accepting \n, \r\n and \r.
/// Scans UTF-8 bytes rather than Characters (grapheme breaking made this about a second on a 30 MB output, and the
/// big readers split their text more than once). Same result as splitting on the "\n", "\r\n" and "\r" Characters
/// without omitting empty lines.
func splitLines(_ text: String) -> [Substring] {
    let u = text.utf8
    var out: [Substring] = []
    out.reserveCapacity(u.count / 48 + 1)
    var start = u.startIndex
    var i = start
    while i != u.endIndex {
        let b = u[i]
        if b == 10 || b == 13 {
            out.append(text[start..<i])
            var next = u.index(after: i)
            if b == 13, next != u.endIndex, u[next] == 10 { next = u.index(after: next) }
            start = next
            i = next
        } else {
            i = u.index(after: i)
        }
    }
    out.append(text[start..<u.endIndex])
    return out
}

/// Whitespace tokenization.
@inline(__always)
func tokens<S: StringProtocol>(_ s: S) -> [Substring] where S.SubSequence == Substring {
    s.split(whereSeparator: { $0 == " " || $0 == "\t" })
}

/// Parse a number that may use a Fortran exponent ("1.0D-03", "-0.5d+2").
public func parseFortranDouble<S: StringProtocol>(_ s: S) -> Double? {
    if let d = Double(s) { return d }
    let fixed = s.replacingOccurrences(of: "D", with: "E").replacingOccurrences(of: "d", with: "e")
    return Double(fixed)
}

/// Read a text file as UTF-8, falling back to Latin-1.
/// The start of a file, for Quick Look (Finder previews any .log or .out, however large): at most `maxBytes`, cut
/// back to the last complete line when the file is longer, read as UTF-8 or else Latin-1. `isBinary`: NUL bytes near
/// the start, so the file isn't worth showing as text.
public struct PreviewText: Sendable, Equatable {
    public var text: String
    public var truncated: Bool
    public var isBinary: Bool

    public static func read(_ url: URL, maxBytes: Int) throws -> PreviewText {
        guard let h = try? FileHandle(forReadingFrom: url) else { throw MolIOError.unreadable(url.path) }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: maxBytes + 1)) ?? Data()
        let truncated = data.count > maxBytes
        var bytes = truncated ? data.prefix(maxBytes) : data
        let isBinary = bytes.prefix(8192).contains(0)
        if truncated, let nl = bytes.lastIndex(of: 0x0A) { bytes = bytes[...nl] }
        var text = String(data: bytes, encoding: .utf8)
        // One long line cut inside a multi-byte character: drop the partial character rather than read it all as Latin-1.
        if text == nil, truncated {
            for k in 1...3 where text == nil && bytes.count > k { text = String(data: bytes.dropLast(k), encoding: .utf8) }
        }
        return PreviewText(text: text ?? String(data: bytes, encoding: .isoLatin1) ?? "", truncated: truncated, isBinary: isBinary)
    }
}

public func readText(_ url: URL) throws -> String {
    guard let data = try? Data(contentsOf: url) else { throw MolIOError.unreadable(url.path) }
    if let s = String(data: data, encoding: .utf8) { return s }
    if let s = String(data: data, encoding: .isoLatin1) { return s }
    throw MolIOError.unreadable(url.path)
}
