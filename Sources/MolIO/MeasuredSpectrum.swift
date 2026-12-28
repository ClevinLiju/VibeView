import Foundation

/// A measured IR, Raman, UV-Vis or circular dichroism spectrum read from JCAMP-DX (.dx, .jdx) or two-column text (.csv, .txt, .tsv), to
/// draw over a computed one. Points are in ascending x.
public struct MeasuredSpectrum: Sendable, Equatable {
    public enum XUnit: String, Sendable, CaseIterable, Codable, Identifiable {
        case wavenumber = "cm-1", nanometre = "nm", micrometre = "um", electronVolt = "eV"
        public var id: String { rawValue }
        public var title: String { switch self { case .wavenumber: "cm⁻¹"; case .nanometre: "nm"; case .micrometre: "µm"; case .electronVolt: "eV" } }
    }
    /// What the y values are.
    public enum YKind: String, Sendable, CaseIterable, Codable, Identifiable {
        case percentT, fractionT, absorbance, epsilon, logEpsilon, intensity
        // Circular dichroism. [θ] in deg cm² dmol⁻¹ is 3298.2·Δε.
        case deltaEpsilon, molarEllipticity, mdeg, deltaA
        public var id: String { rawValue }
        public var title: String {
            switch self { case .percentT: "%T"; case .fractionT: "T (0–1)"; case .absorbance: "Absorbance"; case .epsilon: "ε"; case .logEpsilon: "log ε"; case .intensity: "Intensity"
                case .deltaEpsilon: "Δε"; case .molarEllipticity: "[θ]"; case .mdeg: "mdeg"; case .deltaA: "ΔA" }
        }
        /// A value as absorbance or intensity (what adds up and scales linearly).
        public func linear(_ v: Double) -> Double {
            switch self {
            case .percentT: -log10(max(v / 100, 1e-4))
            case .fractionT: -log10(max(v, 1e-4))
            case .logEpsilon: pow(10, v)
            case .molarEllipticity: v / 3298.2
            default: v
            }
        }
    }
    /// The computed spectrum it goes over.
    public enum Kind: String, Sendable {
        case ir, raman, vcd, uvvis, ecd
        public var isDichroism: Bool { self == .vcd || self == .ecd }
        /// What the y values of such a file can be.
        public var yKinds: [YKind] {
            isDichroism ? [.deltaEpsilon, .molarEllipticity, .mdeg, .deltaA, .intensity] : [.percentT, .fractionT, .absorbance, .epsilon, .logEpsilon, .intensity]
        }
    }

    public var x: [Double], y: [Double]
    /// nil: the file doesn't say (see `guessUnits`).
    public var xUnit: XUnit?, yKind: YKind?
    /// Separate peaks rather than a curve.
    public var isPeakList = false
    public var title = ""
    /// Things to tell the user ("3 columns in the file: the first two are used.").
    public var notes: [String] = []

    static func fail(_ m: String) -> MolIOError { .parse(format: "spectrum", line: nil, message: m) }

    public static let fileExtensions = ["csv", "txt", "tsv", "dat", "asc", "xy", "dx", "jdx", "jcm", "jcamp"]
    static let maximumBytes = 60_000_000

    public static func read(url: URL) throws -> MeasuredSpectrum {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { throw MolIOError.unreadable(url.path) }
        guard size <= maximumBytes else { throw fail("the file is too large for a spectrum") }
        let data = try Data(contentsOf: url)
        let b = [UInt8](data.prefix(2))
        let text: String? = b == [0xFF, 0xFE] || b == [0xFE, 0xFF] ? String(data: data, encoding: .utf16)
            : String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1)
        guard let text else { throw MolIOError.unreadable(url.path) }
        return try parse(text, name: url.lastPathComponent)
    }

    public static func parse(_ text: String, name: String = "") throws -> MeasuredSpectrum {
        let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let jcamp = matches(text, #"##\s*(TITLE|JCAMP)"#) && matches(text, #"(?m)^\s*##"#)
        var s = try jcamp ? readJCAMP(text) : readColumns(text)
        if s.title.isEmpty { s.title = (name as NSString).deletingPathExtension }
        let order = s.x.indices.filter { s.x[$0].isFinite && s.y[$0].isFinite }.sorted { s.x[$0] < s.x[$1] }
        guard order.count >= (s.isPeakList ? 1 : 2) else { throw fail("no spectrum found in this file") }
        (s.x, s.y) = (order.map { s.x[$0] }, order.map { s.y[$0] })
        return s
    }

    // MARK: Units

    static let eVInWavenumbers = 8065.543937

    /// A position in another unit (nil when it has no meaning there, e.g. 0 cm⁻¹ in nm).
    public static func convert(_ v: Double, from: XUnit, to: XUnit) -> Double? {
        if from == to { return v }
        let cm: Double
        switch from {
        case .wavenumber: cm = v
        case .electronVolt: cm = v * eVInWavenumbers
        case .nanometre: guard v > 0 else { return nil }; cm = 1e7 / v
        case .micrometre: guard v > 0 else { return nil }; cm = 1e4 / v
        }
        switch to {
        case .wavenumber: return cm
        case .electronVolt: return cm / eVInWavenumbers
        case .nanometre: return cm > 0 ? 1e7 / cm : nil
        case .micrometre: return cm > 0 ? 1e4 / cm : nil
        }
    }

    /// Fills in units the file doesn't give from the numbers.
    public func guessUnits(for kind: Kind) -> (xUnit: XUnit, yKind: YKind, guessed: Bool) {
        let x0 = x.first ?? 0, x1 = x.last ?? 0
        let unit = xUnit ?? (kind == .uvvis || kind == .ecd ? (x1 < 20 ? .electronVolt : x1 > 3500 ? .wavenumber : .nanometre)
                                            : (kind == .ir && x1 <= 60 && x0 > 0 ? .micrometre : .wavenumber))
        let what: YKind
        // The same column titles mean other things in a CD file ("A" is ΔA), and the CD kinds mean nothing elsewhere.
        var yKind = self.yKind
        if let k = yKind, !kind.yKinds.contains(k) { yKind = kind.isDichroism ? (k == .epsilon ? .deltaEpsilon : k == .absorbance ? .deltaA : nil) : nil }
        if yKind == nil, kind.isDichroism { return (unit, kind == .vcd ? .deltaA : .mdeg, true) }
        if let yKind { what = yKind } else if kind == .raman { what = .intensity } else {
            let sorted = y.sorted(), lo = sorted.first ?? 0, hi = sorted.last ?? 0
            if kind == .uvvis { what = hi > 50 ? .epsilon : .absorbance } else {
                // The baseline is where most points are: near the top for transmittance, near the bottom for absorbance.
                let mid = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
                what = !isPeakList && hi > lo && (mid - lo) / (hi - lo) > 0.5 ? (hi > 2 ? .percentT : .fractionT) : .absorbance
            }
        }
        return (unit, what, xUnit == nil || yKind == nil)
    }

    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

    static func xUnit(label: String) -> XUnit? {
        let t = label.replacingOccurrences(of: "⁻¹", with: "-1").replacingOccurrences(of: "µ", with: "u").replacingOccurrences(of: "μ", with: "u")
        if matches(t, #"cm\s*\^?\s*\(?\s*-\s*1|1\s*/\s*cm|wave\s*num|raman\s*shift|kayser"#) { return .wavenumber }
        if matches(t, #"micro\s*met|micron|\bum\b"#) { return .micrometre }
        if matches(t, #"nano\s*met|\bnm\b|wave\s*length"#) { return .nanometre }
        if matches(t, #"\bev\b|electron\s*-?\s*volt"#) { return .electronVolt }
        return nil
    }

    static func yKind(label t: String, values: [Double]) -> YKind? {
        if matches(t, #"mdeg|milli\s*deg"#) { return .mdeg }
        if matches(t, #"\[\s*(θ|theta)\s*\]|molar\s*ellip|deg\W*cm"#) { return .molarEllipticity }
        if matches(t, #"(Δ|∆|delta|\bd)\s*[-_]?\s*(ε|eps)"#) { return .deltaEpsilon }
        if matches(t, #"(Δ|∆|delta)\s*[-_]?\s*(a\b|abs)"#) { return .deltaA }
        if matches(t, #"ellip|\bcd\b"#) { return .mdeg }
        if matches(t, #"trans|%\s*t\b|^\s*t\s*$|\bt\s*[\[(]?\s*%"#) { return (values.filter(\.isFinite).max() ?? 0) > 2 ? .percentT : .fractionT }
        if matches(t, #"log\w*[\s.(]*(ε|e\b|eps|molar|abs|ext)"#) { return .logEpsilon }
        if matches(t, #"ε|epsilon|extinction|molar\s*abs|m-1\s*cm-1|l\s*/?\s*\(?mol"#) { return .epsilon }
        if matches(t, #"absorb|\babs\b|optical\s*dens|^\s*(a|od)\s*$|a\.\s*u\.|micromol"#) { return .absorbance }
        if matches(t, #"raman|intens|counts|arbitrary|scatter|\bcps\b"#) { return .intensity }
        return nil
    }

    // MARK: Two columns

    /// A plain decimal number ("1.5e3", Fortran "1.5D3", and "4000,5" with `comma`); nothing else Double() would take.
    static func number(_ field: Substring, comma: Bool) -> Double? {
        let t = field.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || "+-.,eEdD".utf8.contains($0) }) else { return nil }
        if t.contains(",") {
            guard comma, !t.contains("."), t.filter({ $0 == "," }).count == 1 else { return nil }
            return Double(t.replacingOccurrences(of: ",", with: "."))
        }
        return Double(t.replacingOccurrences(of: "d", with: "e", options: .caseInsensitive))
    }

    /// One line's fields and whether a comma in them is a decimal comma.
    static func fields(_ line: Substring) -> ([Substring], Bool) {
        if line.contains("\"") {   // quoted fields: "4000,5","0,98"
            let sep: Character = matches(String(line), #""\s*;|;\s*""#) ? ";" : line.contains("\t") ? "\t" : ","
            var out: [Substring] = [], cur = Substring(), quoted = false
            for ch in line { if ch == "\"" { quoted.toggle() } else if ch == sep && !quoted { out.append(cur); cur = "" } else { cur.append(ch) } }
            return (out + [cur], true)
        }
        if line.contains(";") { return (line.split(separator: ";", omittingEmptySubsequences: false), true) }
        if line.contains("\t") { return (line.split(separator: "\t", omittingEmptySubsequences: false), true) }
        let words = line.split(whereSeparator: \.isWhitespace)
        // "4000,5 0,98" is two numbers with decimal commas; "4000, 0.98" and "4000,0.98" are separated by the comma.
        if words.count > 1, !words.contains(where: { $0.hasSuffix(",") || $0.hasPrefix(",") }) { return (words, true) }
        if line.contains(",") { return (line.split(separator: ",", omittingEmptySubsequences: false), false) }
        return (words, false)
    }

    static func readColumns(_ text: String) throws -> MeasuredSpectrum {
        var s = MeasuredSpectrum(x: [], y: [])
        var header: [[Substring]] = [], columns = 0, skipped = 0
        for raw in splitLines(text) {
            guard raw.contains(where: { !$0.isWhitespace }) else { continue }
            let (f, comma) = fields(raw)
            let v = f.map { number($0, comma: comma) }
            if v.count >= 2, let a = v[0], let b = v[1] {
                s.x.append(a); s.y.append(b)
                columns = max(columns, v.compactMap { $0 }.count)
            } else if s.x.isEmpty {
                // Titles have blanks of their own: "nm,[θ] (deg cm2 dmol-1)" is two of them.
                let plain = !raw.contains { ";\t\"".contains($0) } && raw.contains(",")
                header.append(plain ? raw.split(separator: ",", omittingEmptySubsequences: false) : f)
            } else { skipped += 1 }
        }
        guard s.x.count >= 2 else { throw fail("no two columns of numbers found; the file needs x and y values on each line") }
        if columns > 2 { s.notes.append("\(columns) columns in the file: the first two are used.") }
        if skipped > 0 { s.notes.append("\(skipped) line\(skipped == 1 ? "" : "s") without numbers skipped.") }
        // Units: a header with one title per column ("Wavenumber (cm-1);%T"), the last one before the data first.
        for f in header.reversed() where f.count >= 2 {
            if s.xUnit == nil { s.xUnit = xUnit(label: String(f[0])) }
            if s.yKind == nil { s.yKind = yKind(label: String(f[1]), values: s.y) }
        }
        return s
    }

    // MARK: JCAMP-DX (4.24 / 5.0x)

    enum ASDF: Equatable { case value(Double), difference(Double), repeats(Double) }

    /// The numbers of one data line. `packed`: the data uses the ASDF forms, where E and e are digits (5 and −5) unless a
    /// signed exponent follows.
    static func asdfTokens(_ line: Substring, packed: Bool) -> [ASDF] {
        let b = Array(line.utf8)
        let squeezed = Array("@ABCDEFGHI".utf8), squeezedNeg = Array("abcdefghi".utf8), dif = Array("%JKLMNOPQR".utf8)
        let difNeg = Array("jklmnopqr".utf8), dup = Array("STUVWXYZs".utf8)
        var out: [ASDF] = [], i = 0
        func isDigit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
        func digits() -> String {
            let s = i
            while i < b.count, isDigit(b[i]) || b[i] == 46 { i += 1 }
            return String(decoding: b[s..<i], as: UTF8.self)
        }
        while i < b.count {
            let c = b[i]; i += 1
            if isDigit(c) || c == 46 || c == 43 || c == 45 {
                var t = String(UnicodeScalar(c)) + digits()
                // exponent
                if i < b.count, b[i] == 69 || b[i] == 101 {
                    var j = i + 1
                    let signed = j < b.count && (b[j] == 43 || b[j] == 45)
                    if signed { j += 1 }
                    let d0 = j
                    while j < b.count, isDigit(b[j]) { j += 1 }
                    if (signed || !packed), j > d0, j - d0 <= 3 { t += String(decoding: b[i..<j], as: UTF8.self); i = j }
                }
                if let v = Double(t), v.isFinite { out.append(.value(v)) }
                continue
            }
            if c == 63 { out.append(.value(.nan)); continue }   // "?": no value
            if let k = squeezed.firstIndex(of: c) { out.append(.value(Double("\(k)" + digits()) ?? .nan)) }
            else if let k = squeezedNeg.firstIndex(of: c) { out.append(.value(-(Double("\(k + 1)" + digits()) ?? .nan))) }
            else if let k = dif.firstIndex(of: c) { out.append(.difference(Double("\(k)" + digits()) ?? .nan)) }
            else if let k = difNeg.firstIndex(of: c) { out.append(.difference(-(Double("\(k + 1)" + digits()) ?? .nan))) }
            else if let k = dup.firstIndex(of: c) { out.append(.repeats(Double("\(k + 1)" + digits()) ?? .nan)) }
            // anything else separates numbers (blanks, commas, semicolons)
        }
        return out
    }

    /// (X++(Y..Y)) data. `lines`: the x at the start of each line and the point it belongs to.
    static func decodeXppYY(_ data: [Substring]) throws -> (y: [Double], lines: [(x: Double, index: Int)], badChecks: Int) {
        let packed = data.contains { $0.utf8.contains { c in c == 37 || c == 64 || ((c | 32) >= 97 && (c | 32) <= 122 && (c | 32) != 101) } }
        var y: [Double] = [], lines: [(x: Double, index: Int)] = []
        var wasDif = false, bad = 0
        for line in data {
            let t = asdfTokens(line, packed: packed)
            guard case .value(let x0)? = t.first else { continue }
            var k = 1
            lines.append((x0, y.count))
            var last = y.last ?? 0, step: Double?
            // After a line ending in differences, the next line repeats its last value as a check.
            if wasDif, t.count > 1, case .value(let check) = t[1], !y.isEmpty {
                if abs(check - last) > 1e-6 * max(1, abs(last)) { bad += 1 }
                last = check; y[y.count - 1] = check
                lines[lines.count - 1].index = y.count - 1
                k = 2
            }
            for token in t.dropFirst(k) {
                switch token {
                case .value(let v): last = v; step = nil; y.append(v)
                case .difference(let d): step = d; last += d; y.append(last)
                case .repeats(let n):
                    guard n <= 10_000_000, y.count <= 20_000_000 else { throw fail("damaged JCAMP-DX data") }
                    if n >= 2 { for _ in 1..<Int(n) { if let step { last += step }; y.append(last) } }
                }
            }
            wasDif = step != nil
        }
        return (y, lines, bad)
    }

    static func readJCAMP(_ text: String) throws -> MeasuredSpectrum {
        struct Record { var value: String; var lines: [Substring] = [] }
        // Labelled data records, in blocks (TITLE … END); compound files hold several.
        var blocks: [[String: Record]] = [], current: String?
        for raw in splitLines(text) {
            let line = raw.range(of: "$$").map { raw[..<$0.lowerBound] } ?? raw
            let t = line.drop(while: \.isWhitespace)
            if t.hasPrefix("##"), let eq = t.firstIndex(of: "=") {
                let label = t[t.index(t.startIndex, offsetBy: 2)..<eq].uppercased().filter { !$0.isWhitespace && !"-/_".contains($0) }
                current = nil
                if label == "END" { continue }
                if label == "TITLE" || blocks.isEmpty { blocks.append([:]) }
                if blocks[blocks.count - 1][label] == nil {
                    blocks[blocks.count - 1][label] = Record(value: t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces))
                    current = label
                }
            } else if let current, t.contains(where: { !$0.isWhitespace }) { blocks[blocks.count - 1][current]!.lines.append(line) }
        }
        let kinds = ["XYDATA", "XYPOINTS", "PEAKTABLE", "PEAKASSIGNMENTS"]
        let withData = blocks.filter { b in kinds.contains { b[$0] != nil } }
        guard let b = withData.first, let label = kinds.first(where: { b[$0] != nil }), let rec = b[label] else {
            if blocks.contains(where: { $0["NTUPLES"] != nil || $0["DATATABLE"] != nil }) { throw fail("this JCAMP-DX file holds NTUPLES data (NMR or multi-page), which can’t be overlaid here") }
            throw fail("this JCAMP-DX file holds no spectrum")
        }
        var s = MeasuredSpectrum(x: [], y: [])
        if withData.count > 1 { s.notes.append("\(withData.count) spectra in the file: the first is used.") }
        func num(_ l: String) -> Double? {
            guard let w = b[l]?.value.split(whereSeparator: \.isWhitespace).first else { return nil }
            return number(w, comma: true).flatMap { $0.isFinite ? $0 : nil }
        }
        func factor(_ l: String) -> Double { num(l).flatMap { $0 != 0 ? $0 : nil } ?? 1 }
        let xf = factor("XFACTOR"), yf = factor("YFACTOR")
        let form = rec.value.uppercased().filter { !$0.isWhitespace }
        if form.contains("++") {
            let d = try decodeXppYY(rec.lines)
            s.y = d.y.map { $0 * yf }
            if d.badChecks > 0 { s.notes.append("\(d.badChecks) line check\(d.badChecks == 1 ? "" : "s") failed: the file may be damaged.") }
            let n = s.y.count, np = num("NPOINTS")
            if let first = num("FIRSTX"), let last = num("LASTX"), n > 1, np == nil || np == Double(n) {
                s.x = (0..<n).map { first + (last - first) * Double($0) / Double(n - 1) }
            } else if let l0 = d.lines.first, let l1 = d.lines.last {
                // The header doesn't fit the data: positions from the x at the start of each line.
                if let np, np != Double(n) { s.notes.append("The header says \(String(format: "%.0f", np)) points, the file has \(n).") }
                let span = d.lines.count > 1 ? (l1.x - l0.x) * xf / Double(max(1, l1.index - l0.index)) : 0
                guard let dx = span != 0 && span.isFinite ? span : num("DELTAX") else { throw fail("this JCAMP-DX file gives no positions for its points") }
                var k = 0
                for i in 0..<n {
                    while k + 1 < d.lines.count, d.lines[k + 1].index <= i { k += 1 }
                    let a = d.lines[k]
                    if k + 1 < d.lines.count, d.lines[k + 1].index > a.index {
                        let c = d.lines[k + 1]
                        s.x.append(xf * (a.x + (c.x - a.x) * Double(i - a.index) / Double(c.index - a.index)))
                    } else { s.x.append(xf * a.x + dx * Double(i - a.index)) }
                }
            }
        } else {
            // (XY..XY), (XYW..XYW) or assignments (XYA): numbers in groups, one group per line or separated by semicolons.
            let width = form.contains("XYW") ? 3 : 2
            let single = form.contains("XYA") || form.contains("XYWA") || form.contains("XYMA") || label == "PEAKASSIGNMENTS"
            let first = rec.value.replacingOccurrences(of: #"^\([^)]*\)"#, with: "", options: .regularExpression)
            for line in [Substring(first)] + rec.lines {
                let clean = String(line).replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression).map { "()".contains($0) ? " " : $0 }
                let v = asdfTokens(Substring(String(clean)), packed: false).map { t -> Double in if case .value(let x) = t { return x }; return .nan }
                var i = 0
                while i + 1 < v.count { s.x.append(v[i] * xf); s.y.append(v[i + 1] * yf); i += single ? v.count : width }
            }
        }
        let units = b["XUNITS"]?.value ?? ""
        s.xUnit = xUnit(label: units)
        if s.xUnit == nil, matches(units, #"hz|hertz|ppm|second|minute|m/z|kelvin|celsius"#) {
            throw fail("this is not an infrared, Raman or UV spectrum (x axis in \(units.lowercased()))")
        }
        s.yKind = yKind(label: b["YUNITS"]?.value ?? "", values: s.y)
        s.isPeakList = label.hasPrefix("PEAK")
        s.title = b["TITLE"]?.value ?? ""
        return s
    }

    // MARK: Fitting onto a computed spectrum

    /// The axes of the chart it goes on. `top`: the strongest computed band (as absorbance, −log₁₀ T, for %T).
    public struct ChartAxes: Sendable, Equatable {
        public enum Y: Sendable, Equatable {
            case percentT, epsilon, linear
            /// Circular dichroism: the plotted units per L mol⁻¹ cm⁻¹. Signs stay, and the strongest band up or down counts.
            case deltaEpsilon(Double)
        }
        public var xUnit: XUnit, range: ClosedRange<Double>, y: Y, top: Double
        public init(xUnit: XUnit, range: ClosedRange<Double>, y: Y, top: Double) { self.xUnit = xUnit; self.range = range; self.y = y; self.top = top }
        /// Whether "as measured" means something on this axis: %T from T or absorbance, ε from ε or log ε.
        public func fitsMeasured(_ k: YKind) -> Bool {
            switch y { case .percentT: [.percentT, .fractionT, .absorbance].contains(k); case .epsilon: [.epsilon, .logEpsilon].contains(k)
            case .deltaEpsilon: [.deltaEpsilon, .molarEllipticity].contains(k); case .linear: false }
        }
    }

    /// The spectrum in the axes of a chart: ascending x inside the range, nil when nothing lies there. `match`: the
    /// strongest band in the range is scaled to the strongest computed one; `height`: an extra factor.
    public func fitted(xUnit: XUnit, yKind: YKind, match: Bool = true, height: Double = 1, to axes: ChartAxes) -> [(x: Double, y: Double)]? {
        var pts: [(x: Double, y: Double)] = [], top = 0.0, unit = 1.0, signed = false
        if case .deltaEpsilon(let u) = axes.y { unit = u; signed = true }
        for i in x.indices {
            guard let v = Self.convert(x[i], from: xUnit, to: axes.xUnit), axes.range.contains(v) else { continue }
            let q = yKind.linear(y[i])
            guard q.isFinite else { continue }
            pts.append((v, q)); top = max(top, signed ? abs(q) : q)
        }
        guard !pts.isEmpty else { return nil }
        if let a = pts.first, let b = pts.last, a.x > b.x { pts.reverse() }
        let k = ((match || !axes.fitsMeasured(yKind)) && top > 0 ? (axes.top > 0 ? axes.top : 1) / top : unit) * height
        return pts.map { ($0.x, axes.y == .percentT ? 100 * pow(10, -$0.y * k) : $0.y * k) }
    }

    /// Long spectra keep the lowest and highest point of each stretch, so the curve looks the same and draws fast.
    public static func thinned(_ p: [(x: Double, y: Double)], to limit: Int = 3000) -> [(x: Double, y: Double)] {
        guard p.count > limit, limit >= 2 else { return p }
        var out: [(x: Double, y: Double)] = []
        let size = 2 * Double(p.count) / Double(limit)
        var s = 0.0
        while Int(s) < p.count {
            let r = Int(s)..<max(Int(s) + 1, min(p.count, Int(s + size)))
            let lo = r.min { p[$0].y < p[$1].y }!, hi = r.max { p[$0].y < p[$1].y }!
            out.append(p[min(lo, hi)]); if lo != hi { out.append(p[max(lo, hi)]) }
            s += size
        }
        return out
    }
}
