import Foundation
import CoreGraphics

// Reaction energy diagram (potential energy surface profile): stationary points left to right, each a short thick
// level at its relative energy, joined by dashed connectors, with labels and values. One layout feeds both the
// SVG export and the app's live preview, so they always match.

public enum DiagramUnit: String, CaseIterable, Sendable, Codable {
    case kcal, kJ, eV
    public var title: String { switch self { case .kcal: "kcal/mol"; case .kJ: "kJ/mol"; case .eV: "eV" } }
    /// Factor from Hartree.
    public var perHartree: Double { switch self { case .kcal: 627.509_474; case .kJ: 2625.499_639; case .eV: 27.211_386_25 } }
}

/// Which energy each level uses (when a file lacks it, the level falls back to the electronic energy).
public enum EnergyKind: String, CaseIterable, Sendable, Codable {
    case electronic, zpe, enthalpy, gibbs
    public var title: String {
        switch self { case .electronic: "Electronic E"; case .zpe: "E + ZPE"; case .enthalpy: "Enthalpy H"; case .gibbs: "Gibbs G" }
    }
    /// Axis label symbol ("ΔE", "ΔE(ZPE)", "ΔH", "ΔG").
    public var symbol: String {
        switch self { case .electronic: "ΔE"; case .zpe: "ΔE₀"; case .enthalpy: "ΔH"; case .gibbs: "ΔG" }
    }
}

public struct EnergyLevel: Sendable, Equatable, Identifiable, Codable {
    public var id: UUID
    public var label: String
    /// Absolute energy, Hartree.
    public var energy: Double
    public var isTransitionState: Bool
    public init(id: UUID = UUID(), label: String, energy: Double, isTransitionState: Bool = false) {
        self.id = id; self.label = label; self.energy = energy; self.isTransitionState = isTransitionState
    }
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
        case line(CGPoint, CGPoint, width: CGFloat, dashed: Bool, accent: Bool, muted: Bool)
        /// anchor: -1 left, 0 centre, 1 right; `vertical` rotates 90° anticlockwise (axis title).
        case text(String, CGPoint, size: CGFloat, anchor: Int, bold: Bool, accent: Bool, muted: Bool, vertical: Bool)
    }

    /// Drawing primitives for a canvas of `size` points (y down, origin top-left).
    public func layout(size: CGSize) -> [Primitive] {
        var out: [Primitive] = []
        guard !levels.isEmpty else { return out }
        let rel = relative
        let n = CGFloat(levels.count)
        // margins: room for the axis on the left, labels below, title above
        let right: CGFloat = 24
        let top: CGFloat = title.isEmpty ? 34 : 64, bottom: CGFloat = 58
        let plotH = max(10, size.height - top - bottom)
        // y range with headroom for the value labels
        var lo = rel.min()!, hi = rel.max()!
        if hi - lo < 1e-9 { lo -= 1; hi += 1 }
        let pad = (hi - lo) * 0.12
        let ticks = Self.niceTicks(lo - pad, hi + pad)
        let yMin = min(lo - pad, ticks.first ?? lo), yMax = max(hi + pad, ticks.last ?? hi)
        func Y(_ v: Double) -> CGFloat { top + plotH * CGFloat((yMax - v) / (yMax - yMin)) }
        // font size from a first guess at the slot width; the left margin then fits the widest tick label so the
        // rotated axis title never overlaps it
        let fs = min(15, max(10, (size.width - 102) / n * 0.14))
        let widestTick = CGFloat(ticks.map { Self.tickLabel($0).count }.max() ?? 1)
        let left: CGFloat = showAxis ? max(78, 23 + widestTick * (fs - 2) * 0.62 + 30) : 28
        let plotW = max(10, size.width - left - right)
        // x: level slots of equal width, bars 55 % of a slot
        let slot = plotW / n
        let bar = min(slot * 0.55, 110)
        func X(_ i: Int) -> CGFloat { left + slot * (CGFloat(i) + 0.5) }

        if !title.isEmpty {
            out.append(.text(title, CGPoint(x: left + plotW / 2, y: 24), size: fs + 3, anchor: 0, bold: true, accent: false, muted: false, vertical: false))
        }
        if showAxis {
            out.append(.line(CGPoint(x: left - 14, y: top), CGPoint(x: left - 14, y: top + plotH), width: 1.2, dashed: false, accent: false, muted: true))
            for t in ticks where t >= yMin - 1e-9 && t <= yMax + 1e-9 {
                let y = Y(t)
                out.append(.line(CGPoint(x: left - 19, y: y), CGPoint(x: left - 14, y: y), width: 1.2, dashed: false, accent: false, muted: true))
                out.append(.text(Self.tickLabel(t), CGPoint(x: left - 23, y: y), size: fs - 2, anchor: 1, bold: false, accent: false, muted: true, vertical: false))
            }
            out.append(.text("\(kind.symbol) (\(unit.title))", CGPoint(x: 16, y: top + plotH / 2), size: fs - 1, anchor: 0, bold: false, accent: false, muted: true, vertical: true))
            out.append(.text("Reaction coordinate", CGPoint(x: left + plotW / 2, y: size.height - 12), size: fs - 2, anchor: 0, bold: false, accent: false, muted: true, vertical: false))
        }
        // connectors first (under the levels)
        for i in 0..<(levels.count - 1) {
            let a = CGPoint(x: X(i) + bar / 2, y: Y(rel[i])), b = CGPoint(x: X(i + 1) - bar / 2, y: Y(rel[i + 1]))
            out.append(.line(a, b, width: 1.2, dashed: true, accent: false, muted: true))
        }
        for (i, l) in levels.enumerated() {
            let y = Y(rel[i])
            let ts = l.isTransitionState && highlightTS
            out.append(.line(CGPoint(x: X(i) - bar / 2, y: y), CGPoint(x: X(i) + bar / 2, y: y), width: 3.2, dashed: false, accent: ts, muted: false))
            if showValues {
                out.append(.text(formatted(rel[i]), CGPoint(x: X(i), y: y - fs * 0.85), size: fs, anchor: 0, bold: true, accent: ts, muted: false, vertical: false))
            }
            out.append(.text(l.label, CGPoint(x: X(i), y: y + fs * 1.1), size: fs - 1, anchor: 0, bold: false, accent: false, muted: false, vertical: false))
        }
        return out
    }

    /// Round tick values covering [lo, hi] (about five).
    public static func niceTicks(_ lo: Double, _ hi: Double) -> [Double] {
        let span = max(hi - lo, 1e-9)
        let raw = span / 5
        let mag = pow(10, floor(log10(raw)))
        let step = [1.0, 2, 2.5, 5, 10].map { $0 * mag }.first { $0 >= raw } ?? 10 * mag
        var t = (lo / step).rounded(.down) * step
        var out: [Double] = []
        while t <= hi + step * 0.001 { out.append(abs(t) < step * 1e-6 ? 0 : t); t += step }
        return out
    }

    static func tickLabel(_ t: Double) -> String {
        let s = t == t.rounded() ? String(format: "%.0f", t) : String(format: "%.1f", t)
        return s.replacingOccurrences(of: "-", with: "−")
    }

    // MARK: SVG

    public func svg(width: Double = 760, height: Double = 460, accent: String = "#D0343A",
                    foreground: String = "#111111", muted: String = "#666666", background: String? = "#FFFFFF") -> String {
        func f(_ v: CGFloat) -> String { String(format: "%.2f", Double(v)) }
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
        var out = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(Int(width))\" height=\"\(Int(height))\" viewBox=\"0 0 \(Int(width)) \(Int(height))\" font-family=\"Helvetica, Arial, sans-serif\">\n"
        if let background { out += "<rect width=\"100%\" height=\"100%\" fill=\"\(background)\"/>\n" }
        for p in layout(size: CGSize(width: width, height: height)) {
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
}
