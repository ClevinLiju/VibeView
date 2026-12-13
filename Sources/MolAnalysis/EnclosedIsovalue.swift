import Foundation
import MolCore

extension VolumeGrid {
    /// The orbital isovalue |ψ| whose ±lobes enclose `fraction` of the orbital's electron (Σψ² over the grid), so that
    /// compact and diffuse orbitals are drawn at a comparable size ("80 % of the density inside"). One pass over the grid with logarithmic bins
    /// of |ψ| (no sort), accurate to about 0.5 % in the isovalue. Nil when the grid is empty or zero.
    public func isovalueEnclosing(fraction: Double) -> Double? {
        let f = min(max(fraction, 0.01), 0.999)
        var top: Float = 0
        for v in values { top = max(top, abs(v)) }
        guard top > 0, top.isFinite else { return nil }
        // Bins cover |ψ| from top down to top·1e-9 at ~0.4 % per bin.
        let bins = 5200
        let logTop = log(Double(top)), span = log(1e9)
        var weight = [Double](repeating: 0, count: bins + 1)
        var total = 0.0
        for v in values {
            let a = Double(abs(v))
            guard a > 0, a.isFinite else { continue }
            let w = a * a
            total += w
            let k = Int((logTop - log(a)) / span * Double(bins))
            weight[min(max(k, 0), bins)] += w
        }
        guard total > 0 else { return nil }
        // Walk down from the largest values until the enclosed share reaches f.
        let goal = f * total
        var acc = 0.0
        for k in 0...bins {
            acc += weight[k]
            if acc >= goal { return exp(logTop - Double(k + 1) / Double(bins) * span) }
        }
        return exp(logTop - span)
    }
}
