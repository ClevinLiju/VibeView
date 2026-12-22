import Foundation
import MolCore

// NMR sections of program outputs: isotropic shieldings (+ anisotropy) and indirect spin-spin couplings, read
// from the public text layouts of
//  * Gaussian: "SCF GIAO Magnetic shielding tensor (ppm):" blocks ("  1  C    Isotropic =  182.9692   Anisotropy =
//    23.5352"), and the lower-triangular "Total nuclear spin-spin coupling J (Hz):" matrix (columns of 5, Fortran
//    D exponents). The last block wins (multi-step jobs).
//  * ORCA 4–6: the "CHEMICAL SHIELDING SUMMARY (ppm)" table (Nucleus Element Isotropic Anisotropy, 0-based
//    nucleus numbers) and the SSCC output ("SUMMARY OF ISOTROPIC COUPLING CONSTANTS (Hz)" matrix, or per-pair
//    "NUCLEUS A = C    0 NUCLEUS B = H    3" blocks followed by "J[..] ... (total)" / "Total ... iso=" lines).
// A separate pass over the lines so the main parsers stay untouched; it only runs when the text mentions shieldings
// or couplings.

public enum NMROutputParser {

    // MARK: Gaussian

    public static func gaussian(_ text: String) -> NMRData? {
        guard text.fastContains("Magnetic shielding") || text.fastContains("spin-spin coupling J") else { return nil }
        let lines = splitLines(text)
        var data = NMRData()
        var i = 0
        while i < lines.count {
            let l = lines[i]
            if l.fastContains("Magnetic shielding tensor (ppm)") {
                let tk = tokens(l)
                if let m = tk.firstIndex(of: "Magnetic"), m > 0 { data.method = String(tk[m - 1]) }   // "GIAO", "CSGT", "IGAIM"
                var sh: [NMRNucleusShielding] = []
                var k = i + 1
                while k < lines.count {
                    let r = lines[k]
                    if r.fastContains("Isotropic =") {
                        if let s = gaussianShieldingLine(r) { sh.append(s) }
                    } else if r.fastContains("Eigenvalues:") || r.fastContains("XX=") || r.fastContains("XY=") || r.fastContains("XZ=") {
                        // tensor rows of the current nucleus
                    } else { break }
                    k += 1
                }
                if !sh.isEmpty { data.shieldings = sh }
                i = k
                continue
            }
            if l.fastContains("Total nuclear spin-spin coupling J (Hz):") {
                let (c, next) = lowerTriangular(lines, from: i + 1)
                if !c.isEmpty { data.couplings = c }
                i = next
                continue
            }
            i += 1
        }
        return data.isEmpty ? nil : data
    }

    /// "  1  C    Isotropic =   182.9692   Anisotropy =    23.5352"
    static func gaussianShieldingLine(_ l: Substring) -> NMRNucleusShielding? {
        guard let r = l.fastRange(of: "Isotropic =") else { return nil }
        let head = tokens(l[..<r.lowerBound])
        guard head.count >= 2, let idx = Int(head[0]), idx >= 1, idx <= 10_000_000, let z = Elements.atomicNumber(symbol: String(head[1])) else { return nil }
        let rest = l[r.upperBound...]
        var iso: Double?
        var aniso: Double?
        if let a = rest.fastRange(of: "Anisotropy =") {
            iso = tokens(rest[..<a.lowerBound]).first.flatMap { parseFortranDouble($0) }
            aniso = tokens(rest[a.upperBound...]).first.flatMap { parseFortranDouble($0) }
        } else {
            iso = tokens(rest).first.flatMap { parseFortranDouble($0) }
        }
        guard let iso else { return nil }
        return NMRNucleusShielding(atomIndex: idx - 1, element: z, isotropic: iso, anisotropy: aniso)
    }

    /// Gaussian lower-triangular matrix printed in column blocks: a header of column numbers, then rows
    /// "  i  v_i1 v_i2 ...". 1-based indices in the file; returned 0-based, diagonal skipped.
    static func lowerTriangular(_ lines: [Substring], from start: Int) -> ([NMRCoupling], Int) {
        var cols: [Int] = []
        var values: [Int: [Int: Double]] = [:]
        var k = start
        while k < lines.count {
            let tk = tokens(lines[k])
            if tk.isEmpty { break }
            let ints = tk.compactMap { Int($0) }
            if ints.count == tk.count {
                cols = ints
            } else if let row = Int(tk[0]), !cols.isEmpty, tk.count >= 2, tk.count - 1 <= cols.count {
                let vs = tk.dropFirst().compactMap { parseFortranDouble($0) }
                guard vs.count == tk.count - 1 else { break }
                for (c, v) in zip(cols, vs) { values[row, default: [:]][c] = v }
            } else { break }
            k += 1
        }
        var out: [NMRCoupling] = []
        for (r, row) in values {
            for (c, v) in row where c < r && c >= 1 { out.append(NMRCoupling(a: c - 1, b: r - 1, j: v)) }
        }
        out.sort { ($0.a, $0.b) < ($1.a, $1.b) }
        return (out, k)
    }

    // MARK: ORCA

    public static func orca(_ text: String) -> NMRData? {
        let hasShield = text.fastContains("CHEMICAL SHIELDING SUMMARY")
        let hasSSCC = text.fastContains("SPIN-SPIN COUPLING") || text.fastContains("ISOTROPIC COUPLING CONSTANTS")
        guard hasShield || hasSSCC else { return nil }
        let lines = splitLines(text)
        var data = NMRData()
        data.method = "GIAO"
        var i = 0
        var pairCouplings: [NMRCoupling] = []
        var summaryCouplings: [NMRCoupling] = []
        var symbols: [Int: Int] = [:]          // atom index -> Z seen in SSCC blocks
        var pendingPair: (Int, Int)?
        while i < lines.count {
            let l = lines[i]
            if l.fastContains("CHEMICAL SHIELDING SUMMARY") {
                var k = i + 1
                while k < lines.count, !(lines[k].fastContains("Nucleus") && lines[k].fastContains("Isotropic")) { k += 1; if k > i + 8 { break } }
                guard k < lines.count, lines[k].fastContains("Isotropic") else { i += 1; continue }
                k += 1
                if k < lines.count, lines[k].fastContains("---") { k += 1 }
                var sh: [NMRNucleusShielding] = []
                while k < lines.count {
                    let tk = tokens(lines[k])
                    guard tk.count >= 3, let idx = Int(tk[0]), idx >= 0, idx < 10_000_000, let z = Elements.atomicNumber(symbol: String(tk[1])),
                          let iso = parseFortranDouble(tk[2]) else { break }
                    sh.append(NMRNucleusShielding(atomIndex: idx, element: z, isotropic: iso,
                                                  anisotropy: tk.count > 3 ? parseFortranDouble(tk[3]) : nil))
                    k += 1
                }
                if !sh.isEmpty { data.shieldings = sh }
                i = k
                continue
            }
            // Per-pair SSCC block: " NUCLEUS A = C    0 NUCLEUS B = H    3"
            if l.fastContains("NUCLEUS A =") && l.fastContains("NUCLEUS B =") {
                pendingPair = orcaPair(l, symbols: &symbols)
                i += 1
                continue
            }
            if let p = pendingPair {
                // ORCA 5/6: " J[0,3](Total)  ...  iso=  125.123" or "Total  ...  iso= ..." / "J (total) ... Hz"
                let t = l.trimmingCharacters(in: .whitespaces)
                let isTotal = t.lowercased().hasPrefix("total") || (t.hasPrefix("J[") && t.lowercased().fastContains("total"))
                if isTotal, let v = isoValue(l) {
                    pairCouplings.append(NMRCoupling(a: p.0, b: p.1, j: v))
                    pendingPair = nil
                }
            }
            if l.fastContains("SUMMARY OF ISOTROPIC COUPLING CONSTANTS") {
                let (c, next) = orcaCouplingSummary(lines, from: i + 1)
                if !c.isEmpty { summaryCouplings = c }
                i = next
                continue
            }
            i += 1
        }
        data.couplings = summaryCouplings.isEmpty ? pairCouplings : summaryCouplings
        // Last value per pair wins (multi-step outputs), sorted.
        var byPair: [Int64: NMRCoupling] = [:]
        for c in data.couplings { byPair[Int64(c.a) << 32 | Int64(c.b)] = c }
        data.couplings = byPair.values.sorted { ($0.a, $0.b) < ($1.a, $1.b) }
        return data.isEmpty ? nil : data
    }

    /// " NUCLEUS A = C    0 NUCLEUS B = H    3" -> (0, 3).
    static func orcaPair(_ l: Substring, symbols: inout [Int: Int]) -> (Int, Int)? {
        guard let ra = l.fastRange(of: "NUCLEUS A ="), let rb = l.fastRange(of: "NUCLEUS B =") else { return nil }
        let ta = tokens(l[ra.upperBound..<rb.lowerBound]), tb = tokens(l[rb.upperBound...])
        func parse(_ t: [Substring]) -> Int? {
            // "C 0" or "C0"
            if t.count >= 2, let n = Int(t[1]) { if let z = Elements.atomicNumber(symbol: String(t[0])) { symbols[n] = z }; return n }
            if let f = t.first {
                let digits = f.drop { !$0.isNumber }
                return Int(digits)
            }
            return nil
        }
        guard let a = parse(ta), let b = parse(tb) else { return nil }
        return (a, b)
    }

    /// Value after "iso=" or the last number of a "Total" line.
    static func isoValue(_ l: Substring) -> Double? {
        if let r = l.fastRange(of: "iso=") ?? l.fastRange(of: "iso =") {
            return tokens(l[r.upperBound...]).first.flatMap { parseFortranDouble($0) }
        }
        let nums = tokens(l).compactMap { parseFortranDouble($0) }
        return nums.last
    }

    /// ORCA isotropic coupling summary: column headers like "0 C  3 H ..." are hard to tokenise reliably across
    /// versions, so the rows are read as "<i> <El> v v v ..." with the column order taken from the header row's
    /// integers.
    static func orcaCouplingSummary(_ lines: [Substring], from start: Int) -> ([NMRCoupling], Int) {
        var k = start
        var cols: [Int] = []
        var out: [NMRCoupling] = []
        var blank = 0
        while k < lines.count {
            let tk = tokens(lines[k])
            if tk.isEmpty || tk.allSatisfy({ $0.allSatisfy { $0 == "-" } }) {
                blank += 1
                if blank > 3 && !out.isEmpty { break }
                k += 1; continue
            }
            blank = 0
            // header: integers interleaved with element symbols, no decimals
            if !tk.contains(where: { $0.fastContains(".") }) {
                let ints = tk.compactMap { Int($0) }
                if !ints.isEmpty { cols = ints; k += 1; continue }
                if !out.isEmpty { break }
                k += 1; continue
            }
            guard let row = Int(tk[0]) else { break }
            var vals = Array(tk.dropFirst())
            if let f = vals.first, Elements.atomicNumber(symbol: String(f)) != nil, parseFortranDouble(f) == nil { vals.removeFirst() }
            let nums = vals.compactMap { parseFortranDouble($0) }
            guard nums.count == vals.count, !cols.isEmpty else { break }
            for (c, v) in zip(cols, nums) where c != row { out.append(NMRCoupling(a: row, b: c, j: v)) }
            k += 1
        }
        return (out, k)
    }
}
