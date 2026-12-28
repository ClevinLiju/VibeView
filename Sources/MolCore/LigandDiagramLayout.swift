import Foundation
import MolSIMD

/// Places the residues of a ligand diagram around the ligand's 2D drawing: near the atoms they touch, without covering the
/// drawing or each other, and with as few crossed lines as a short search finds. Units are bond lengths, y up.
public enum LigandDiagramLayout {
    public struct Node: Sendable {
        /// Where its lines end in the drawing (an atom, or the middle of a ring or group).
        public var anchors: [Vec2]
        /// Half the width and height of its label.
        public var half: Vec2
        /// Lower ranks are placed first (hydrogen bonds before hydrophobic contacts).
        public var rank: Int
        public init(anchors: [Vec2], half: Vec2, rank: Int) { self.anchors = anchors; self.half = half; self.rank = rank }
    }

    /// Least distance from a label's edge to an atom of the drawing, and between labels.
    static let clearance = 1.15, gap = 0.25, step = 0.5

    static func cross(_ a: Vec2, _ b: Vec2, _ c: Vec2) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }

    /// Whether the open segments ab and cd cross.
    static func crosses(_ a: Vec2, _ b: Vec2, _ c: Vec2, _ d: Vec2) -> Bool {
        let e = 1e-9
        let p = cross(a, b, c), q = cross(a, b, d), r = cross(c, d, a), s = cross(c, d, b)
        return ((p > e && q < -e) || (p < -e && q > e)) && ((r > e && s < -e) || (r < -e && s > e))
    }

    static func apart(_ a: Vec2, _ ha: Vec2, _ b: Vec2, _ hb: Vec2) -> Bool {
        abs(a.x - b.x) >= ha.x + hb.x + gap || abs(a.y - b.y) >= ha.y + hb.y + gap
    }

    /// Distance from a point to a box.
    static func distance(_ p: Vec2, box c: Vec2, _ h: Vec2) -> Double {
        let dx = max(0, abs(p.x - c.x) - h.x), dy = max(0, abs(p.y - c.y) - h.y)
        return (dx * dx + dy * dy).squareRoot()
    }

    static func hits(_ a: Vec2, _ b: Vec2, box c: Vec2, _ h: Vec2) -> Bool {
        let lo = c - h, hi = c + h
        if a.x >= lo.x, a.x <= hi.x, a.y >= lo.y, a.y <= hi.y { return true }
        let p = [lo, Vec2(hi.x, lo.y), hi, Vec2(lo.x, hi.y)]
        return (0..<4).contains { crosses(a, b, p[$0], p[($0 + 1) % 4]) }
    }

    /// The centres of the labels, in the order of `nodes`.
    public static func place(_ nodes: [Node], atoms: [Vec2], bonds: [(Int, Int)]) -> [Vec2] {
        guard !nodes.isEmpty else { return [] }
        let points = atoms.isEmpty ? [Vec2.zero] : atoms
        var lo = points[0], hi = points[0]
        for p in points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        // Enough room outside the drawing for all of them.
        let area = nodes.reduce(0.0) { $0 + (2 * $1.half.x + gap) * (2 * $1.half.y + gap) }
        let margin = 4.5 + max(0, (area * 2.2 + (hi.x - lo.x + 3) * (hi.y - lo.y + 3)).squareRoot() / 2)
        var out = [Vec2?](repeating: nil, count: nodes.count)
        let order = nodes.indices.sorted { (nodes[$0].rank, -nodes[$0].anchors.count, $0) < (nodes[$1].rank, -nodes[$1].anchors.count, $1) }
        let nx = Int(((hi.x - lo.x + 2 * margin) / step).rounded(.up)), ny = Int(((hi.y - lo.y + 2 * margin) / step).rounded(.up))
        var grid: [Vec2] = []
        for j in 0...ny { for i in 0...nx { grid.append(Vec2(lo.x - margin + Double(i) * step, lo.y - margin + Double(j) * step)) } }

        func cost(_ k: Int, at c: Vec2, best: Double) -> Double? {
            let node = nodes[k]
            for (q, o) in out.enumerated() where q != k { if let o, !apart(c, node.half, o, nodes[q].half) { return nil } }
            var sum = 0.0
            for a in node.anchors { sum += simd_length(c - a) }
            sum /= Double(max(1, node.anchors.count))
            sum += max(0, sum - 4) * 1.5   // a crossed line is better than a label far away, which makes the whole drawing small
            if sum >= best { return nil }
            for p in points { let d = distance(p, box: c, node.half); if d < clearance { return nil }; if d < 1.7 { sum += (1.7 - d) * 0.8 } }
            for a in node.anchors {
                for (i, j) in bonds where simd_length_squared(points[i] - a) > 1e-4 && simd_length_squared(points[j] - a) > 1e-4 && crosses(a, c, points[i], points[j]) { sum += 4 }
                for (q, o) in out.enumerated() where q != k {
                    guard let o else { continue }
                    if hits(a, c, box: o, nodes[q].half) { sum += 6 }
                    for b in nodes[q].anchors { if crosses(a, c, b, o) { sum += 3 }; if hits(b, o, box: c, node.half) { sum += 6 } }
                }
                if sum >= best { return nil }
            }
            return sum
        }
        // Greedy, then each label again with the others in place, until nothing moves.
        for round in 0..<6 {
            var moved = false
            for k in order {
                let mean = nodes[k].anchors.reduce(Vec2.zero, +) / Double(max(1, nodes[k].anchors.count))
                let old = out[k]
                out[k] = nil
                var best = old.flatMap { cost(k, at: $0, best: .infinity) } ?? .infinity, at = old
                for c in grid where simd_length(c - mean) - 6 < best { if let v = cost(k, at: c, best: best), v < best - 1e-6 { best = v; at = c } }
                // No room on the grid: below everything else.
                out[k] = at ?? Vec2(lo.x, (out.compactMap { $0?.y }.min() ?? lo.y) - margin - 2 * nodes[k].half.y - 1)
                if out[k] != old { moved = true }
            }
            if round > 0 && !moved { break }
        }
        return out.map { $0! }
    }
}
