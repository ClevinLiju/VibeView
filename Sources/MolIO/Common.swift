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
// second. These compare UTF-8 bytes and give the same answer for the ASCII markers the readers look for.
extension StringProtocol {
    /// True when `needle` occurs in the text (exact, case-sensitive byte match).
    @inline(__always)
    func fastContains(_ needle: String) -> Bool { fastRange(of: needle) != nil }

    /// `hasPrefix` by bytes (exact match; the readers test every line of a big output against ASCII markers).
    @inline(__always)
    func fastHasPrefix(_ prefix: String) -> Bool {
        var p = prefix
        let r: Bool? = utf8.withContiguousStorageIfAvailable { hay -> Bool in
            p.withUTF8 { pre -> Bool in
                guard pre.count <= hay.count else { return false }
                guard pre.count > 0, let hb = hay.baseAddress, let pb = pre.baseAddress else { return true }
                return memcmp(hb, pb, pre.count) == 0
            }
        }
        return r ?? hasPrefix(prefix)
    }

    /// Range of the first occurrence of `needle` (exact, case-sensitive byte match).
    func fastRange(of needle: String) -> Range<Index>? {
        var n = needle
        let found: Int?? = utf8.withContiguousStorageIfAvailable { hay -> Int? in
            n.withUTF8 { nd -> Int? in byteSearch(hay, nd) }
        }
        guard let found else { return range(of: needle) }   // non-contiguous (bridged) text: Foundation's search
        guard let off = found else { return nil }
        let lo = utf8.index(utf8.startIndex, offsetBy: off)
        let hi = utf8.index(lo, offsetBy: needle.utf8.count)
        return lo..<hi
    }
}

/// Offset of the first occurrence of `needle` in `hay` (memchr on the first byte, then a byte compare; the C
/// runtime on Windows has no memmem).
func byteSearch(_ hay: UnsafeBufferPointer<UInt8>, _ needle: UnsafeBufferPointer<UInt8>) -> Int? {
    let m = needle.count, n = hay.count
    guard m > 0, n >= m, let hb = hay.baseAddress, let nb = needle.baseAddress else { return nil }
    let first = Int32(nb[0])
    var i = 0
    let last = n - m
    while i <= last {
        guard let p = memchr(hb + i, first, last - i + 1) else { return nil }
        let k = UnsafeRawPointer(p) - UnsafeRawPointer(hb)
        if m == 1 || memcmp(hb + k + 1, nb + 1, m - 1) == 0 { return k }
        i = k + 1
    }
    return nil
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

/// Split text into lines, accepting \n, \r\n and \r. Works on the UTF-8 bytes (line breaks are ASCII), which is
/// many times faster than splitting by Character on big outputs.
func splitLines(_ text: String) -> [Substring] {
    let fast: [Substring]? = text.utf8.withContiguousStorageIfAvailable { b -> [Substring] in
        var out: [Substring] = []
        out.reserveCapacity(b.count / 60 + 1)
        let u = text.utf8
        let n = b.count
        var i = 0, start = 0
        var startIndex = u.startIndex   // String.Index of byte offset `start`
        while i < n {
            let c = b[i]
            guard c == 10 || c == 13 else { i += 1; continue }
            let endIndex = u.index(startIndex, offsetBy: i - start)
            out.append(text[startIndex..<endIndex])
            let br = (c == 13 && i + 1 < n && b[i + 1] == 10) ? 2 : 1
            i += br
            startIndex = u.index(endIndex, offsetBy: br)
            start = i
        }
        out.append(text[startIndex...])
        return out
    }
    return fast ?? text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
}

/// Whitespace tokenization (space and tab; byte-level on native strings).
@inline(__always)
func tokens<S: StringProtocol>(_ s: S) -> [Substring] where S.SubSequence == Substring {
    let fast: [Substring]? = s.utf8.withContiguousStorageIfAvailable { b -> [Substring] in
        var out: [Substring] = []
        let u = s.utf8
        var i = 0
        let n = b.count
        var idx = u.startIndex
        var pos = 0
        while i < n {
            while i < n, b[i] == 32 || b[i] == 9 { i += 1 }
            if i >= n { break }
            let st = i
            while i < n, b[i] != 32, b[i] != 9 { i += 1 }
            let lo = u.index(idx, offsetBy: st - pos)
            let hi = u.index(lo, offsetBy: i - st)
            out.append(s[lo..<hi])
            idx = hi; pos = i
        }
        return out
    }
    return fast ?? s.split(whereSeparator: { $0 == " " || $0 == "\t" })
}

/// Parse a number that may use a Fortran exponent ("1.0D-03", "-0.5d+2").
public func parseFortranDouble<S: StringProtocol>(_ s: S) -> Double? {
    if let d = Double(s) { return d }
    let fixed = s.replacingOccurrences(of: "D", with: "E").replacingOccurrences(of: "d", with: "e")
    return Double(fixed)
}

/// A whole number from a file that goes into arithmetic: nil beyond ±`limit`. Taken as they are, damaged numbers would
/// overflow when they are added up, and that ends the process.
public func boundedInt<S: StringProtocol>(_ s: S, limit: Int = 1_000_000_000) -> Int? {
    Int(s).flatMap { (-limit...limit).contains($0) ? $0 : nil }
}

/// The total charge a file states (at most ±9999).
public func statedCharge<S: StringProtocol>(_ s: S) -> Int? { boundedInt(s, limit: 9_999) }

/// The spin multiplicity a file states (1 to 9999).
public func statedMultiplicity<S: StringProtocol>(_ s: S) -> Int? { boundedInt(s, limit: 9_999).flatMap { $0 >= 1 ? $0 : nil } }

/// Read a text file as UTF-8, falling back to Latin-1. A leading byte-order mark is removed; files with a
/// UTF-16 BOM (Windows Notepad "Unicode") are decoded as UTF-16. Line endings are left as they are
/// (`splitLines` accepts \n, \r\n and \r).
public func readText(_ url: URL) throws -> String {
    guard let data = try? Data(contentsOf: url) else { throw MolIOError.unreadable(url.path) }
    return try decodeText(data, path: url.path)
}

/// Decode file bytes as `readText` does (exposed for callers that already hold the data).
public func decodeText(_ data: Data, path: String = "data") throws -> String {
    let b = [UInt8](data.prefix(3))
    if b.count >= 2, (b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF) {
        if let s = String(data: data, encoding: .utf16) { return stripBOM(s) }
    }
    var body = data
    if b.count == 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { body = data.dropFirst(3) }
    if let s = String(data: body, encoding: .utf8) { return stripBOM(s) }
    if let s = String(data: body, encoding: .isoLatin1) { return s }
    throw MolIOError.unreadable(path)
}

@inline(__always) private func stripBOM(_ s: String) -> String {
    s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
}

/// Progress of a file read, for the "Opening …" card of big files. The caller sets one as a task-local around
/// `MolecularFileLoader.load`; the readers of big outputs report how far they got through `report`, which also stops
/// the read (throws `CancellationError`) once the task that asked for it is cancelled.
public final class ReadProgress: @unchecked Sendable {
    @TaskLocal public static var current: ReadProgress?

    private let lock = NSLock()
    private var value = 0.0, lo = 0.0, hi = 1.0
    private let onChange: (@Sendable (Double) -> Void)?
    public init(onChange: (@Sendable (Double) -> Void)? = nil) { self.onChange = onChange }

    /// 0…1 over the whole read.
    public var fraction: Double { lock.lock(); defer { lock.unlock() }; return value }

    private func set(_ f: Double) {
        lock.lock(); value = max(value, min(1, f)); let v = value; lock.unlock()
        onChange?(v)
    }

    /// The next part of the read covers `from`…`to` of the bar.
    static func stage(_ from: Double, _ to: Double) {
        guard let p = current else { return }
        p.lock.lock(); p.lo = from; p.hi = to; p.lock.unlock()
        p.set(from)
    }

    /// `done` of `total` units of the current part (call every few thousand lines). Throws when the read is cancelled.
    static func report(_ done: Int, of total: Int) throws {
        guard let p = current else { return }
        p.lock.lock(); let lo = p.lo, hi = p.hi; p.lock.unlock()
        p.set(lo + (hi - lo) * Double(done) / Double(max(1, total)))
        if Task.isCancelled { throw CancellationError() }
    }
}
