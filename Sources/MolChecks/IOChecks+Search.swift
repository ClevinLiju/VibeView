import Foundation
import MolCore
@testable import MolIO

// Byte-level text search (fastContains / fastRange) used by the big-output readers.

extension Checks {
    static let ioSearch: [Check] = [
        Check("io.search.fastContainsMatchesFoundation") {
            let text = "  Program Version 6.0.1\n Total Charge           Charge          ....    0\n ΔE = 1.0 Å\n****ORCA TERMINATED NORMALLY****\n"
            for n in ["Program Version", "....", "ORCA TERMINATED NORMALLY", "Å", "missing", "\n", "  "] {
                try expect(text.fastContains(n) == text.contains(n), n)
                try expect((text.fastRange(of: n) == nil) == (text.range(of: n) == nil), n)
                if let r = text.fastRange(of: n) { try expect(String(text[r]) == n, "range of \(n) gives \(text[r])") }
            }
            try expect(!text.fastContains(""), "empty needle")
            try expect(!"ab".fastContains("abc"), "needle longer than text")
        },
        Check("io.search.substringRange") {
            // On a Substring the range must be in the parent's indices, like range(of:).
            let text = "xx Epsilon ... 78.4\nEpsilon ....  80.0\n"
            let line = text[text.index(text.startIndex, offsetBy: 20)...]
            let r = line.fastRange(of: "....")
            try expect(r != nil && r == line.range(of: "...."), "\(String(describing: r))")
            try expect(OrcaOutput.settingValue(text, label: "Epsilon") == "78.4")
        },
        Check("io.search.splitLinesMatchesCharacterSplit") {
            for text in ["a\nb\r\nc\rd", "", "\n", "x\n", "\r\n\r\n", "Å\nβ γ\r\n\n end", "no newline", "a\r"] {
                let ref = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
                try expect(splitLines(text) == ref, "\(text.debugDescription): \(splitLines(text)) vs \(ref)")
            }
        },
        Check("io.progress.reportsAndCancels") {
            let text = try String(contentsOf: testDataURL("io/orca/h2co_optfreq.out"), encoding: .utf8)
            // Unbound: readers behave as before.
            _ = try OrcaOutput.parse(text)
            // Bound: the bar ends full, and a phase maps into its share.
            let p = ParseProgress()
            try ParseProgress.$current.withValue(p) {
                try ParseProgress.phase(0...0.5) { _ = try OrcaOutput.parse(text) }
                try expect(abs(p.fraction - 0.5) < 1e-9, "after the first half: \(p.fraction)")
                try ParseProgress.phase(0.5...1) {
                    try ParseProgress.phase(0...0.5) { try ParseProgress.step(50, of: 100) }
                    try expect(abs(p.fraction - 0.75) < 1e-9, "nested phase end: \(p.fraction)")
                }
                try expect(p.fraction == 1, "full at the end: \(p.fraction)")
            }
            // Cancelled: the reader stops with CancellationError.
            let c = ParseProgress()
            c.cancel()
            var stopped = false
            do { try ParseProgress.$current.withValue(c) { _ = try OrcaOutput.parse(text) } } catch is CancellationError { stopped = true }
            try expect(stopped, "cancelled parse should throw")
            var gStopped = false
            let g = try String(contentsOf: testDataURL("io/gaussian/water_optfreq_td.log"), encoding: .utf8)
            do { try ParseProgress.$current.withValue(c) { _ = try GaussianLog.parse(g) } } catch is CancellationError { gStopped = true }
            try expect(gStopped, "cancelled Gaussian parse should throw")
        },
    ]
}
