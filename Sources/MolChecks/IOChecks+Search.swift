import Foundation
import MolCore
@testable import MolIO

// Byte-level text search (fastContains / fastRange), line splitting and tokens used by the big-output readers, and the
// read progress of the "Opening …" card (ReadProgress).

extension Checks {
    static let ioSearch: [Check] = [
        Check("io.search.fastContainsMatchesFoundation") {
            let text = "  Program Version 6.0.1\n Total Charge           Charge          ....    0\n ΔE = 1.0 Å\n****ORCA TERMINATED NORMALLY****\n"
            for n in ["Program Version", "....", "ORCA TERMINATED NORMALLY", "Å", "missing", "\n", "  ", "0\n", "****\n"] {
                try expect(text.fastContains(n) == text.contains(n), n)
                try expect((text.fastRange(of: n) == nil) == (text.range(of: n) == nil), n)
                if let r = text.fastRange(of: n) { try expect(String(text[r]) == n, "range of \(n) gives \(text[r])") }
            }
            try expect(!text.fastContains(""), "empty needle")
            try expect(!"ab".fastContains("abc"), "needle longer than text")
            try expect("aab".fastRange(of: "ab").map { "aab".utf8.distance(from: "aab".startIndex, to: $0.lowerBound) } == 1, "overlapping start")
            try expect("abcab".fastContains("cab") && !"abcab".fastContains("cba"), "tail match")
        },
        Check("io.search.substringRange") {
            // On a Substring the range must be in the parent's indices, like range(of:).
            let text = "xx Epsilon ... 78.4\nEpsilon ....  80.0\n"
            let line = text[text.index(text.startIndex, offsetBy: 20)...]
            let r = line.fastRange(of: "....")
            try expect(r != nil && r == line.range(of: "...."), "\(String(describing: r))")
            try expect(OrcaOutput.settingValue(text, label: "Epsilon") == "78.4")
        },
        Check("io.search.splitLinesAndTokensMatchCharacterSplit") {
            // The byte-level splitLines / tokens give what splitting by Character gave (\n, \r\n and \r; spaces, tabs).
            let samples = ["", "\n", "a", "a\n", "a\r\nb\rc\n\nd", "\r\n\r\n", " x  y\tz \t", "Å 1.0  ΔE\t2\r\n  é  \n", "\r", "a\r"]
            for s in samples {
                let ref = s.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
                try expect(splitLines(s).map(String.init) == ref.map(String.init), "lines of \(s.debugDescription)")
                for l in ref {
                    let want = l.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                    try expect(tokens(l).map(String.init) == want, "tokens of \(l.debugDescription)")
                }
                try expect(tokens(s).map(String.init) == s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init), "tokens of \(s.debugDescription)")
            }
            // Substrings of the lines index into the parent string.
            let text = "one two\r\nthree  four\n"
            let lines = splitLines(text)
            try expect(lines.count == 3 && text[lines[1].startIndex..<lines[1].endIndex] == "three  four")
            try expect(tokens(lines[1]).map(String.init) == ["three", "four"])
        },
        Check("io.readProgress.reportsAndStops") {
            // A read with a ReadProgress set moves it to the end of the bar; the same read in a cancelled task stops.
            let url = testDataURL("io/orca/water_optfreq.out")
            let seen = SeenFractions()
            let p = ReadProgress { seen.add($0) }
            let f = try ReadProgress.$current.withValue(p) { try MolecularFileLoader.load(url: url) }
            try expect(f.wavefunction != nil, "printed orbitals still read")
            try expect(p.fraction >= 0.9 && seen.count >= 3, "fraction \(p.fraction), \(seen.count) reports")
            try expect(seen.isMonotonic, "progress went backwards")
            // Without a ReadProgress the readers do not report or stop.
            _ = try MolecularFileLoader.load(url: url)
            let outcome = CancelOutcome()
            let done = DispatchSemaphore(value: 0)
            let task = Task.detached {
                while !Task.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000) }
                do {
                    _ = try ReadProgress.$current.withValue(ReadProgress()) { try MolecularFileLoader.load(url: url) }
                    outcome.set("finished")
                } catch is CancellationError { outcome.set("cancelled") } catch { outcome.set("\(error)") }
                done.signal()
            }
            task.cancel()
            done.wait()
            try expect(outcome.value == "cancelled", "cancelled read ended with \(outcome.value)")
        },
        Check("io.readProgress.gaussianQChemNWChem") {
            // The Gaussian, Q-Chem and NWChem readers move the bar too, and stop in a cancelled task.
            for path in ["io/gaussian/water_optfreq_td.log", "io/qchem/water_optfreq.out", "io/nwchem/water_optfreq.out"] {
                let url = testDataURL(path)
                let p = ReadProgress()
                _ = try ReadProgress.$current.withValue(p) { try MolecularFileLoader.load(url: url) }
                try expect(p.fraction >= 0.9,"\(path): fraction \(p.fraction)")
                let outcome = CancelOutcome()
                let done = DispatchSemaphore(value: 0)
                let text = try String(contentsOf: url, encoding: .utf8)
                let task = Task.detached {
                    while !Task.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000) }
                    do {
                        try ReadProgress.$current.withValue(ReadProgress()) {
                            if path.hasSuffix(".log") { _ = try GaussianLog.parse(text) }
                            else if path.contains("qchem") { _ = try QChemOutput.parse(text) }
                            else { _ = try NWChemOutput.parse(text) }
                        }
                        outcome.set("finished")
                    } catch is CancellationError { outcome.set("cancelled") } catch { outcome.set("\(error)") }
                    done.signal()
                }
                task.cancel()
                done.wait()
                try expect(outcome.value == "cancelled", "\(path): cancelled read ended with \(outcome.value)")
            }
        },
    ]
}

private final class SeenFractions: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ f: Double) { lock.lock(); values.append(f); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return values.count }
    var isMonotonic: Bool { lock.lock(); defer { lock.unlock() }; return zip(values, values.dropFirst()).allSatisfy { $0 <= $1 } }
}

private final class CancelOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var v = ""
    func set(_ s: String) { lock.lock(); v = s; lock.unlock() }
    var value: String { lock.lock(); defer { lock.unlock() }; return v }
}
