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
    ]
}
