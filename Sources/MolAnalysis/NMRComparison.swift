import Foundation
import MolCore

/// Measured chemical shifts typed or pasted by the user, against the computed ones of a structure.
///
/// Text: one shift or assignment per line (or between semicolons): "C1 128.4", "H4,H5 7.26", "4 7.26" (atom 4), or shifts alone,
/// "128.4, 77.0, 21.2". Text in brackets, such as "(2H, d)", is skipped. Atom numbers are 1-based.
public struct NMRComparison: Sendable, Equatable {
    public struct Measured: Sendable, Equatable {
        public var atoms: [Int]     // 0-based; empty: not assigned
        public var shift: Double
        public init(atoms: [Int], shift: Double) { self.atoms = atoms; self.shift = shift }
    }

    public struct Pair: Sendable, Equatable {
        public var signal: Int      // index into NMRShiftTable.signals
        public var atoms: [Int]
        public var measured: Double
        public var computed: Double
        /// Computed shift after the linear scaling.
        public var scaled: Double?
        /// False: paired by size only.
        public var assigned: Bool
    }

    public struct Statistics: Sendable, Equatable {
        public var mae: Double, rmsd: Double, maximum: Double
        init(_ deviations: [Double]) {
            let n = Double(max(1, deviations.count))
            mae = deviations.reduce(0) { $0 + abs($1) } / n
            rmsd = (deviations.reduce(0) { $0 + $1 * $1 } / n).squareRoot()
            maximum = deviations.map(abs).max() ?? 0
        }
    }

    public struct Problem: Error, CustomStringConvertible, Equatable { public var description: String }

    public var pairs: [Pair]
    public var raw: Statistics
    /// computed = slope · measured + intercept, by least squares; with three pairs or more. The scaled shift is
    /// (computed − intercept) / slope.
    public var slope: Double?, intercept: Double?, r2: Double?
    public var scaled: Statistics?

    // MARK: Reading

    public static func parse(_ text: String, elements z: [Int]) throws -> [Measured] {
        var out: [Measured] = []
        let plain = text.replacingOccurrences(of: #"\([^()]*\)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\u{2212}", with: "-")
        for part in plain.split(whereSeparator: { $0.isNewline || $0 == ";" }) {
            let line = part.trimmingCharacters(in: .whitespaces)
            var atoms: [Int] = [], numbers: [(text: String, value: Double)] = []
            for word in line.replacingOccurrences(of: ", ", with: " ").split(whereSeparator: { $0.isWhitespace || $0 == ":" || $0 == "=" }) {
                let pieces = word.split(separator: ",").map(String.init)
                if pieces.count > 1, pieces.allSatisfy({ Double($0) != nil }), !pieces.allSatisfy({ $0.contains(".") }) {
                    throw Problem(description: "'\(word)': write decimals with a point, and a space after a comma between shifts")
                }
                for t in pieces {
                    if let v = Double(t), v.isFinite, abs(v) < 100_000 { numbers.append((t, v)); continue }
                    let letters = t.prefix { $0.isLetter }
                    guard numbers.isEmpty, !letters.isEmpty, let n = Int(t.dropFirst(letters.count)) else {
                        throw Problem(description: "can't read '\(t)' in '\(line)': write C1 128.4, or the shift alone")
                    }
                    try atoms.append(atom(n, symbol: String(letters), z))
                }
            }
            if numbers.isEmpty {
                if atoms.isEmpty { continue }
                throw Problem(description: "'\(line)' has no shift")
            }
            if atoms.isEmpty, numbers.count == 2, let n = Int(numbers[0].text), numbers[1].text.contains(".") {
                atoms = [try atom(n, symbol: nil, z)]
                numbers.removeFirst()
            }
            if atoms.isEmpty { out += numbers.map { Measured(atoms: [], shift: $0.value) }; continue }
            guard numbers.count == 1 else { throw Problem(description: "'\(line)': one shift for each assignment") }
            out.append(Measured(atoms: atoms, shift: numbers[0].value))
        }
        return out
    }

    private static func atom(_ n: Int, symbol: String?, _ z: [Int]) throws -> Int {
        guard n >= 1, n <= z.count else { throw Problem(description: "there is no atom \(n) (the structure has \(z.count))") }
        let own = Elements.symbol(z[n - 1])
        if let symbol, symbol.lowercased() != own.lowercased() { throw Problem(description: "atom \(n) is \(own), not \(symbol)") }
        return n - 1
    }

    // MARK: Comparing

    /// Assigned shifts go to the signal of their atoms (the mean of the signals when they span several; shifts given apart for
    /// equivalent atoms are averaged). The rest is paired in order of size, which needs as many shifts as computed signals
    /// are left: with fewer, any choice would be a guess.
    public init(measured all: [Measured], table: NMRShiftTable, element: Int) throws {
        let signals = table.signals(element: element)
        guard !signals.isEmpty else { throw Problem(description: "no computed \(Elements.symbol(element)) shifts") }
        guard signals.allSatisfy({ table.signals[$0].delta != nil }) else { throw Problem(description: "choose a reference for \(Elements.symbol(element)) first") }
        let signalOf = Dictionary(table.entries.map { ($0.atomIndex, $0.signal) }, uniquingKeysWith: { a, _ in a })
        var given: [Int: [Double]] = [:]
        var free: [Double] = []
        for m in all {
            if m.atoms.isEmpty { free.append(m.shift); continue }
            let own = Set(m.atoms.compactMap { signalOf[$0] }).filter { table.signals[$0].element == element }
            for s in own { given[s, default: []].append(m.shift) }
        }
        var pairs = given.map { s, shifts in
            Pair(signal: s, atoms: table.signals[s].atoms, measured: shifts.reduce(0, +) / Double(shifts.count),
                 computed: table.signals[s].delta!, scaled: nil, assigned: true)
        }
        if !free.isEmpty {
            let left = signals.filter { given[$0] == nil }.sorted { table.signals[$0].delta! > table.signals[$1].delta! }
            guard left.count == free.count else {
                throw Problem(description: "\(free.count) shift\(free.count == 1 ? "" : "s") without an atom, but \(left.count) computed \(Elements.symbol(element)) signal\(left.count == 1 ? " is" : "s are") left to pair. Name the atoms, for example \(Elements.symbol(element))\((table.signals[signals[0]].atoms.first ?? 0) + 1) \(String(format: "%.2f", free[0]))")
            }
            for (s, d) in zip(left, free.sorted(by: >)) {
                pairs.append(Pair(signal: s, atoms: table.signals[s].atoms, measured: d, computed: table.signals[s].delta!, scaled: nil, assigned: false))
            }
        }
        guard !pairs.isEmpty else { throw Problem(description: "no measured \(Elements.symbol(element)) shifts") }
        pairs.sort { $0.measured == $1.measured ? $0.signal < $1.signal : $0.measured > $1.measured }
        raw = Statistics(pairs.map { $0.computed - $0.measured })
        let n = Double(pairs.count)
        let mx = pairs.reduce(0) { $0 + $1.measured } / n, my = pairs.reduce(0) { $0 + $1.computed } / n
        let sxx = pairs.reduce(0) { $0 + ($1.measured - mx) * ($1.measured - mx) }, syy = pairs.reduce(0) { $0 + ($1.computed - my) * ($1.computed - my) }
        let sxy = pairs.reduce(0) { $0 + ($1.measured - mx) * ($1.computed - my) }
        if pairs.count >= 3, sxx > 1e-9, syy > 1e-9, abs(sxy) > 1e-9 {
            let a = sxy / sxx, b = my - a * mx
            for k in pairs.indices { pairs[k].scaled = (pairs[k].computed - b) / a }
            slope = a; intercept = b; r2 = sxy * sxy / (sxx * syy)
            scaled = Statistics(pairs.map { $0.scaled! - $0.measured })
        }
        self.pairs = pairs
    }
}
