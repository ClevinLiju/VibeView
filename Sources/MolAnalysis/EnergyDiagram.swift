import Foundation

// Reaction energy diagram (potential energy surface profile), ported from the macOS app (MolAnalysis/EnergyDiagram.swift):
// stationary points left to right, each a short thick level at its relative energy, joined by dashed connectors,
// with labels and values. One layout feeds the SVG and PDF exports and the Windows preview, so they always match.
// Windows differences: plain Double points (no CoreGraphics), a Hartree unit, colours passed in, and a PDF writer.

public enum DiagramUnit: String, CaseIterable, Sendable, Codable {
    case kcal, kJ, eV, hartree
    public var title: String { switch self { case .kcal: "kcal/mol"; case .kJ: "kJ/mol"; case .eV: "eV"; case .hartree: "Eh" } }
    /// Factor from Hartree.
    public var perHartree: Double { switch self { case .kcal: 627.509_474; case .kJ: 2625.499_639; case .eV: 27.211_386_25; case .hartree: 1 } }
    public static func parse(_ s: String) -> DiagramUnit? {
        switch s.lowercased() {
        case "kcal", "kcal/mol": .kcal
        case "kj", "kj/mol": .kJ
        case "ev": .eV
        case "eh", "hartree", "au", "a.u.": .hartree
        default: nil
        }
    }
}

/// Which energy each level uses (when a file lacks it, the level falls back to the electronic energy).
public enum EnergyKind: String, CaseIterable, Sendable, Codable {
    case electronic, zpe, enthalpy, gibbs
    public var title: String {
        switch self { case .electronic: "Electronic E"; case .zpe: "E + ZPE"; case .enthalpy: "Enthalpy H"; case .gibbs: "Gibbs G" }
    }
    /// Axis label symbol ("ΔE", "ΔE₀", "ΔH", "ΔG").
    public var symbol: String {
        switch self { case .electronic: "ΔE"; case .zpe: "ΔE₀"; case .enthalpy: "ΔH"; case .gibbs: "ΔG" }
    }
}

public struct EnergyLevel: Sendable, Equatable, Codable {
    public var label: String
    /// Absolute energy, Hartree.
    public var energy: Double
    public var isTransitionState: Bool
    public init(label: String, energy: Double, isTransitionState: Bool = false) {
        self.label = label; self.energy = energy; self.isTransitionState = isTransitionState
    }
}

public struct DiagramPoint: Sendable, Equatable {
    public var x: Double, y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public struct EnergyDiagram: Sendable, Equatable {
    public var levels: [EnergyLevel]
    public var unit: DiagramUnit = .kcal
    public var kind: EnergyKind = .gibbs
    /// Index of the level at zero (default: the first).
    public var referenceIndex: Int = 0
    public var decimals: Int = 1
    public var title: String = ""
    public var showValues = true
    public var showAxis = true
    /// Draw transition states in the accent colour.
    public var highlightTS = true

    public init(levels: [EnergyLevel]) { self.levels = levels }

    /// Energies relative to the reference, in `unit`.
    public var relative: [Double] {
        guard levels.indices.contains(referenceIndex) else { return levels.map { _ in 0 } }
        let ref = levels[referenceIndex].energy
        return levels.map { ($0.energy - ref) * unit.perHartree }
    }

    public func formatted(_ v: Double) -> String {
        let s = String(format: "%.\(decimals)f", v)
        let zero = String(format: "%.\(decimals)f", 0.0)
        if s == zero || s == "-" + zero { return zero }
        return v > 0 ? "+" + s : s.replacingOccurrences(of: "-", with: "−")
    }

    // MARK: Layout

    public enum Primitive: Sendable, Equatable {
        case line(DiagramPoint, DiagramPoint, width: Double, dashed: Bool, accent: Bool, muted: Bool)
        /// anchor: -1 left, 0 centre, 1 right; `vertical` rotates 90° anticlockwise (axis title).
        case text(String, DiagramPoint, size: Double, anchor: Int, bold: Bool, accent: Bool, muted: Bool, vertical: Bool)
    }

    /// Drawing primitives for a canvas of `width` × `height` points (y down, origin top-left).
    public func layout(width: Double, height: Double) -> [Primitive] {
        var out: [Primitive] = []
        guard !levels.isEmpty else { return out }
        let rel = relative
        let n = Double(levels.count)
        // margins: room for the axis on the left, labels below, title above
        let right = 24.0
        let top = title.isEmpty ? 34.0 : 64.0, bottom = 58.0
        let plotH = max(10, height - top - bottom)
        // y range with headroom for the value labels
        var lo = rel.min()!, hi = rel.max()!
        if hi - lo < 1e-9 { lo -= unit == .hartree ? 0.001 : 1; hi += unit == .hartree ? 0.001 : 1 }
        let pad = (hi - lo) * 0.12
        let ticks = Self.niceTicks(lo - pad, hi + pad)
        let yMin = min(lo - pad, ticks.first ?? lo), yMax = max(hi + pad, ticks.last ?? hi)
        func Y(_ v: Double) -> Double { top + plotH * (yMax - v) / (yMax - yMin) }
        // font size from a first guess at the slot width; the left margin then fits the widest tick label so the
        // rotated axis title never overlaps it
        let fs = min(15, max(10, (width - 102) / n * 0.14))
        let tickLabels = Self.tickLabels(ticks)
        let widestTick = Double(tickLabels.map(\.count).max() ?? 1)
        let left = showAxis ? max(78, 23 + widestTick * (fs - 2) * 0.62 + 30) : 28
        let plotW = max(10, width - left - right)
        // x: level slots of equal width, bars 55 % of a slot
        let slot = plotW / n
        let bar = min(slot * 0.55, 110)
        func X(_ i: Int) -> Double { left + slot * (Double(i) + 0.5) }

        if !title.isEmpty {
            out.append(.text(title, DiagramPoint(left + plotW / 2, 24), size: fs + 3, anchor: 0, bold: true, accent: false, muted: false, vertical: false))
        }
        if showAxis {
            out.append(.line(DiagramPoint(left - 14, top), DiagramPoint(left - 14, top + plotH), width: 1.2, dashed: false, accent: false, muted: true))
            for (t, label) in zip(ticks, tickLabels) where t >= yMin - 1e-12 && t <= yMax + 1e-12 {
                let y = Y(t)
                out.append(.line(DiagramPoint(left - 19, y), DiagramPoint(left - 14, y), width: 1.2, dashed: false, accent: false, muted: true))
                out.append(.text(label, DiagramPoint(left - 23, y), size: fs - 2, anchor: 1, bold: false, accent: false, muted: true, vertical: false))
            }
            out.append(.text("\(kind.symbol) (\(unit.title))", DiagramPoint(16, top + plotH / 2), size: fs - 1, anchor: 0, bold: false, accent: false, muted: true, vertical: true))
            out.append(.text("Reaction coordinate", DiagramPoint(left + plotW / 2, height - 12), size: fs - 2, anchor: 0, bold: false, accent: false, muted: true, vertical: false))
        }
        // connectors first (under the levels)
        for i in 0..<(levels.count - 1) {
            let a = DiagramPoint(X(i) + bar / 2, Y(rel[i])), b = DiagramPoint(X(i + 1) - bar / 2, Y(rel[i + 1]))
            out.append(.line(a, b, width: 1.2, dashed: true, accent: false, muted: true))
        }
        for (i, l) in levels.enumerated() {
            let y = Y(rel[i])
            let ts = l.isTransitionState && highlightTS
            out.append(.line(DiagramPoint(X(i) - bar / 2, y), DiagramPoint(X(i) + bar / 2, y), width: 3.2, dashed: false, accent: ts, muted: false))
            if showValues {
                out.append(.text(formatted(rel[i]), DiagramPoint(X(i), y - fs * 0.85), size: fs, anchor: 0, bold: true, accent: ts, muted: false, vertical: false))
            }
            out.append(.text(l.label, DiagramPoint(X(i), y + fs * 1.1), size: fs - 1, anchor: 0, bold: false, accent: false, muted: false, vertical: false))
        }
        return out
    }

    /// Round tick values covering [lo, hi] (about five).
    public static func niceTicks(_ lo: Double, _ hi: Double) -> [Double] {
        let span = max(hi - lo, 1e-12)
        let raw = span / 5
        let mag = pow(10, floor(log10(raw)))
        let step = [1.0, 2, 2.5, 5, 10].map { $0 * mag }.first { $0 >= raw } ?? 10 * mag
        var t = (lo / step).rounded(.down) * step
        var out: [Double] = []
        while t <= hi + step * 0.001 { out.append(abs(t) < step * 1e-6 ? 0 : t); t += step }
        return out
    }

    /// Tick labels with as many decimals as the step needs (Hartree ticks are small).
    public static func tickLabels(_ ticks: [Double]) -> [String] {
        let step = ticks.count > 1 ? abs(ticks[1] - ticks[0]) : 1
        var dec = step >= 1 ? 0 : Int(-floor(log10(step) + 1e-9))
        let scale = pow(10, Double(dec))
        if !ticks.allSatisfy({ abs($0 * scale - ($0 * scale).rounded()) < 1e-6 }) { dec += 1 }
        dec = min(dec, 6)
        return ticks.map { String(format: "%.\(dec)f", $0).replacingOccurrences(of: "-", with: "−") }
    }

    static func tickLabel(_ t: Double) -> String { tickLabels([t]).first ?? "" }

    // MARK: SVG

    public func svg(width: Double = 760, height: Double = 460, accent: String = "#D0343A",
                    foreground: String = "#111111", muted: String = "#666666", background: String? = "#FFFFFF") -> String {
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        var out = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(Int(width))\" height=\"\(Int(height))\" viewBox=\"0 0 \(Int(width)) \(Int(height))\" font-family=\"Helvetica, Arial, sans-serif\">\n"
        if let background { out += "<rect width=\"100%\" height=\"100%\" fill=\"\(background)\"/>\n" }
        for p in layout(width: width, height: height) {
            switch p {
            case let .line(a, b, w, dashed, acc, mut):
                let c = acc ? accent : (mut ? muted : foreground)
                out += "<line x1=\"\(f(a.x))\" y1=\"\(f(a.y))\" x2=\"\(f(b.x))\" y2=\"\(f(b.y))\" stroke=\"\(c)\" stroke-width=\"\(f(w))\" stroke-linecap=\"round\"\(dashed ? " stroke-dasharray=\"5,4\"" : "")/>\n"
            case let .text(s, at, size, anchor, bold, acc, mut, vertical):
                let c = acc ? accent : (mut ? muted : foreground)
                let a = anchor < 0 ? "start" : anchor > 0 ? "end" : "middle"
                let rot = vertical ? " transform=\"rotate(-90 \(f(at.x)) \(f(at.y)))\"" : ""
                out += "<text x=\"\(f(at.x))\" y=\"\(f(at.y))\" font-size=\"\(f(size))\" text-anchor=\"\(a)\" dominant-baseline=\"middle\"\(bold ? " font-weight=\"bold\"" : "") fill=\"\(c)\"\(rot)>\(esc(s))</text>\n"
            }
        }
        return out + "</svg>\n"
    }

    // MARK: PDF (vector, one page; standard Helvetica fonts, Symbol for Δ)

    public func pdf(width: Double = 760, height: Double = 460, accent: String = "#D0343A",
                    foreground: String = "#111111", muted: String = "#666666", background: String? = "#FFFFFF") -> Data {
        func rgb(_ hex: String) -> String {
            var h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
            let v = UInt32(h, radix: 16) ?? 0
            return String(format: "%.3f %.3f %.3f", Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
        }
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        var ops = ""
        if let background { ops += "\(rgb(background)) rg 0 0 \(f(width)) \(f(height)) re f\n" }
        ops += "1 J\n"
        for p in layout(width: width, height: height) {
            switch p {
            case let .line(a, b, w, dashed, acc, mut):
                let c = acc ? accent : (mut ? muted : foreground)
                ops += "\(rgb(c)) RG \(f(w)) w \(dashed ? "[5 4] 0 d" : "[] 0 d") \(f(a.x)) \(f(height - a.y)) m \(f(b.x)) \(f(height - b.y)) l S\n"
            case let .text(s, at, size, anchor, bold, acc, mut, vertical):
                let c = acc ? accent : (mut ? muted : foreground)
                let runs = PDFText.runs(s, bold: bold)
                let w = runs.reduce(0) { $0 + $1.width * size }
                let dx = anchor < 0 ? 0 : anchor > 0 ? -w : -w / 2
                let dy = -size * 0.35   // "middle" baseline
                ops += "\(rgb(c)) rg BT "
                if vertical {
                    ops += "0 1 -1 0 \(f(at.x - dy)) \(f(height - at.y + dx)) Tm "
                } else {
                    ops += "1 0 0 1 \(f(at.x + dx)) \(f(height - at.y + dy)) Tm "
                }
                for r in runs {
                    let fs = r.subscript ? size * 0.7 : size
                    ops += "/\(r.font) \(f(fs)) Tf \(r.subscript ? f(-size * 0.2) : "0") Ts (\(r.text)) Tj "
                }
                ops += "ET\n"
            }
        }
        var objects: [String] = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(f(width)) \(f(height))] /Contents 4 0 R /Resources << /Font << /F1 5 0 R /F2 6 0 R /F3 7 0 R >> >> >>",
            "<< /Length \(ops.utf8.count) >>\nstream\n\(ops)endstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Symbol >>",
        ]
        if !title.isEmpty { objects.append("<< /Title (\(PDFText.escapeASCII(title))) /Producer (VibeView) >>") }
        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        // the content is ASCII (non-ASCII text is written as octal escapes), so byte offsets are character counts
        for (k, o) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(k + 1) 0 obj\n\(o)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for o in offsets { pdf += String(format: "%010d 00000 n \n", o) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R\(title.isEmpty ? "" : " /Info \(objects.count) 0 R") >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}

/// Text for the PDF writer: WinAnsi Helvetica runs, Δ from the Symbol font, subscript digits lowered and smaller.
enum PDFText {
    struct Run { var font: String; var text: String; var width: Double; var `subscript`: Bool }

    /// Helvetica advance widths (1/1000 em) for ASCII 32…126.
    static let helvetica: [Int] = [
        278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556, 556, 556, 556, 556,
        556, 556, 278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778,
        667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556, 333, 556, 556, 500, 556, 556, 278, 556,
        556, 222, 222, 500, 222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
    ]

    /// Greek letters and arrows from the Symbol font (its own encoding: "D" is Δ, 0xAE is →).
    static let symbolFont: [Unicode.Scalar: UInt8] = {
        var m: [Unicode.Scalar: UInt8] = ["→": 0xAE, "←": 0xAC, "↔": 0xAB, "⇌": 0xDB, "⇒": 0xDE, "±": 0xB1, "×": 0xB4, "≈": 0xBB]
        let greek: [(String, Character)] = [
            ("Α", "A"), ("Β", "B"), ("Γ", "G"), ("Δ", "D"), ("Ε", "E"), ("Ζ", "Z"), ("Η", "H"), ("Θ", "Q"), ("Ι", "I"), ("Κ", "K"),
            ("Λ", "L"), ("Μ", "M"), ("Ν", "N"), ("Ξ", "X"), ("Ο", "O"), ("Π", "P"), ("Ρ", "R"), ("Σ", "S"), ("Τ", "T"), ("Υ", "U"),
            ("Φ", "F"), ("Χ", "C"), ("Ψ", "Y"), ("Ω", "W"),
            ("α", "a"), ("β", "b"), ("γ", "g"), ("δ", "d"), ("ε", "e"), ("ζ", "z"), ("η", "h"), ("θ", "q"), ("ι", "i"), ("κ", "k"),
            ("λ", "l"), ("μ", "m"), ("ν", "n"), ("ξ", "x"), ("ο", "o"), ("π", "p"), ("ρ", "r"), ("σ", "s"), ("τ", "t"), ("υ", "u"),
            ("φ", "f"), ("χ", "c"), ("ψ", "y"), ("ω", "w"),
        ]
        for (g, l) in greek { m[g.unicodeScalars.first!] = l.asciiValue! }
        return m
    }()

    static func escapeASCII(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u {
            case "(", ")", "\\": out += "\\" + String(u)
            case _ where u.value >= 32 && u.value < 127: out.unicodeScalars.append(u)
            default: out += "?"
            }
        }
        return out
    }

    static func runs(_ s: String, bold: Bool) -> [Run] {
        var out: [Run] = []
        let base = bold ? "F2" : "F1"
        func add(_ font: String, _ code: UInt8, _ w: Double, sub: Bool = false) {
            let t: String
            switch code {
            case 40, 41, 92: t = "\\" + String(UnicodeScalar(code))
            case 32..<127: t = String(UnicodeScalar(code))
            default: t = String(format: "\\%03o", Int(code))
            }
            let width = w * (bold && font == "F2" ? 1.06 : 1) * (sub ? 0.7 : 1)
            if let last = out.last, last.font == font, last.subscript == sub {
                out[out.count - 1].text += t; out[out.count - 1].width += width
            } else { out.append(Run(font: font, text: t, width: width, subscript: sub)) }
        }
        for u in s.unicodeScalars {
            let v = u.value
            if v >= 32 && v < 127 { add(base, UInt8(v), Double(helvetica[Int(v) - 32]) / 1000) }
            else if u == "−" || u == "–" { add(base, v == 0x2212 ? 45 : 150, 0.584) }     // minus as hyphen-minus; en dash 0x96
            else if let c = symbolFont[u] { add("F3", c, 0.6) }
            else if (0x2080...0x2089).contains(v) { add(base, UInt8(48 + v - 0x2080), 0.556, sub: true) }
            else if u == "·" { add(base, 183, 0.278) }
            else if u == "°" { add(base, 176, 0.4) }
            else if u == "‡" { add(base, 135, 0.556) }
            else if v >= 160 && v < 256 { add(base, UInt8(v), 0.556) }
            else { add(base, 63, 0.556) }   // "?"
        }
        return out
    }
}
