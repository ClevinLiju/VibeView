import Foundation

/// An integral step of a ¹H spectrum: the lines closer together than 25 widths, summed.
public struct NMRIntegral: Sendable, Equatable {
    /// Lowest and highest line (ppm).
    public var range: ClosedRange<Double>
    /// Nuclei under the group.
    public var count: Int
    /// The running sum from high to low δ, as a fraction of all nuclei: arctan steps of the Lorentzian lines.
    public var steps: [(x: Double, y: Double)]

    public static func == (a: NMRIntegral, b: NMRIntegral) -> Bool {
        a.range == b.range && a.count == b.count && a.steps.elementsEqual(b.steps) { $0.x == $1.x && $0.y == $1.y }
    }
}

extension NMRSpectrum {
    /// Positions to draw the curves of all `sets` of lines at: `count` even ones, and where these are coarser than the lines
    /// (a 2 Hz line is 0.005 ppm wide, the plot 16 ppm) points on and around every line, so no peak is missed or cut short.
    public static func positions(_ sets: [[NMRLine]], fwhm: Double, range: ClosedRange<Double>, count: Int = 1600) -> [Double] {
        let lo = range.lowerBound, hi = range.upperBound
        guard count > 1, hi > lo else { return [lo] }
        let step = (hi - lo) / Double(count - 1), g = max(fwhm, 1e-6) / 2
        var x = (0..<count).map { lo + Double($0) * step }
        if step > g / 4 {
            // Lines within a 20th of the half width share their points.
            let at = Set(sets.joined().filter { range.contains($0.delta) }.map { Int(($0.delta * 20 / g).rounded()) })
            for c in at {
                for k in [0, 0.25, 0.5, 1, 1.5, 2.5, 4, 7, 12] {
                    for s in k == 0 ? [1.0] : [-1.0, 1.0] {
                        let v = Double(c) * g / 20 + s * k * g
                        if v > lo, v < hi { x.append(v) }
                    }
                }
            }
            x.sort()
        }
        return x
    }

    /// Lorentzian curve (an isolated line of intensity 1 peaks at 1) at the rising positions `x`.
    public static func curve(_ lines: [NMRLine], fwhm: Double, at x: [Double]) -> [Double] {
        let g = max(fwhm, 1e-6) / 2, g2 = g * g, reach = g * 300
        var y = [Double](repeating: 0, count: x.count)
        for l in lines {
            var a = 0, b = x.count   // the first position within reach
            while a < b { let m = (a + b) / 2; if x[m] < l.delta - reach { a = m + 1 } else { b = m } }
            var i = a
            while i < x.count, x[i] <= l.delta + reach {
                let d = x[i] - l.delta
                y[i] += l.intensity * g2 / (d * d + g2)
                i += 1
            }
        }
        return y
    }

    /// Integral steps over the groups of lines. `pad`: how far a step reaches beyond its lines (ppm).
    public static func integrals(_ lines: [NMRLine], fwhm: Double, pad: Double) -> [NMRIntegral] {
        let gap = 25 * max(fwhm, 1e-6), total = lines.reduce(0) { $0 + $1.intensity }
        guard total > 0 else { return [] }
        var groups: [[NMRLine]] = []
        for l in lines.sorted(by: { $0.delta < $1.delta }) {
            if let last = groups.last?.last, l.delta - last.delta < gap { groups[groups.count - 1].append(l) } else { groups.append([l]) }
        }
        return groups.map { g in
            let lo = g[0].delta, hi = g[g.count - 1].delta, a = lo - pad, b = hi + pad
            let steps = (0...120).map { i -> (x: Double, y: Double) in
                let at = b - (b - a) * Double(i) / 120
                return (at, g.reduce(0) { $0 + $1.intensity * (0.5 + atan(($1.delta - at) / (max(fwhm, 1e-6) / 2)) / .pi) } / total)
            }
            return NMRIntegral(range: lo...hi, count: Int(g.reduce(0) { $0 + $1.intensity }.rounded()), steps: steps)
        }
    }
}
