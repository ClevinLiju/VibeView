import Foundation
import MolSIMD

// Skeletal structure drawing built from a `Depiction`: the lines and atom labels of a ChemDraw-style picture,
// independent of the output (SwiftUI Canvas in the app, SVG here). Units are bond lengths, y up.

public struct StructureDrawing: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public var a: Vec2
        public var b: Vec2
        public var dashed = false
        /// Atoms the line belongs to (for colouring a bond by its atoms).
        public var atoms: (Int, Int) { (atomA, atomB) }
        public var atomA: Int
        public var atomB: Int
        public static func == (l: Line, r: Line) -> Bool { l.a == r.a && l.b == r.b && l.dashed == r.dashed && l.atomA == r.atomA && l.atomB == r.atomB }
    }

    /// An atom label: the element symbol is centred on the atom; hydrogens go to its right or left.
    public struct Label: Sendable, Equatable {
        public var atom: Int
        public var at: Vec2
        public var symbol: String
        public var atomicNumber: Int
        public var hydrogens: Int
        public var hydrogensOnLeft: Bool
        public var charge: Int
        /// Mass number written before the symbol, at the top left (deuterium and tritium have symbols of their own).
        public var isotope: Int? = nil
        /// Free-text label (`Atom.pseudoLabel`): `symbol` starts (or ends) on the atom and runs away from the bonds.
        public var pseudo = false
        /// Horizontal extent of a free-text label from the atom, in em.
        public var x0 = 0.0, x1 = 0.0
        /// "H", "H2", "H3"… (empty without hydrogens).
        public var hydrogenText: String { hydrogens == 0 ? "" : hydrogens == 1 ? "H" : "H\(hydrogens)" }
        /// "+", "−", "2+", "3−"… (empty when neutral).
        public var chargeText: String {
            charge == 0 ? "" : (abs(charge) == 1 ? "" : "\(abs(charge))") + (charge > 0 ? "+" : "\u{2212}")
        }
    }

    /// A stereo bond: narrow at `a` (the stereocentre), wide at `b`.
    public struct Wedge: Sendable, Equatable {
        public var a: Vec2
        public var b: Vec2
        public var hashed: Bool
        public var atomA: Int
        public var atomB: Int
        /// The four corners/ends: narrow point, then the wide end's two corners.
        public var halfWidth: Double { 0.13 }
    }

    /// Small annotations such as atom numbers.
    public struct Note: Sendable, Equatable {
        public var at: Vec2
        public var text: String
    }

    public struct Options: Sendable, Equatable {
        /// Draw atom numbers (1-based, source molecule numbering).
        public var atomNumbers = false
        /// Show the carbon label on terminal methyl groups ("CH3") instead of a bare line end.
        public var labelMethyls = false
        /// Label font size relative to the bond length (ACS 1996: 10 pt on a 14.4 pt bond ≈ 0.69).
        public var fontScale = 0.62
        /// Draw the trailing digits of free-text labels as subscripts (R1 → R₁).
        public var subscriptDigits = false
        /// R/S and E/Z to write at the centres and double bonds (atoms of the source molecule).
        public var stereo: CIP.Labels? = nil
        public init(atomNumbers: Bool = false, labelMethyls: Bool = false, subscriptDigits: Bool = false, stereo: CIP.Labels? = nil) {
            self.atomNumbers = atomNumbers; self.labelMethyls = labelMethyls; self.subscriptDigits = subscriptDigits; self.stereo = stereo
        }
    }

    public var lines: [Line] = []
    public var wedges: [Wedge] = []
    public var labels: [Label] = []
    public var notes: [Note] = []
    public var options = Options()
    /// Bounds in bond lengths, including labels.
    public var minPoint = Vec2.zero
    public var maxPoint = Vec2.zero

    public var size: Vec2 { maxPoint - minPoint }

    public init(_ d: Depiction, options: Options = Options()) {
        self.options = options
        let m = d.molecule
        let n = m.atoms.count
        let adj = m.adjacency()
        let p = d.points

        // Labels.
        var labeled = [Bool](repeating: false, count: n)
        var boxes: [Int: (Double, Double)] = [:]          // free-text labels: horizontal extent in bond lengths
        for i in 0..<n {
            let z = m.atoms[i].atomicNumber
            let deg = adj[i].count
            let pseudo = m.atoms[i].pseudoLabel
            let show = pseudo != nil || z != 6 || m.atoms[i].isotope != nil || deg == 0 || d.formalCharge[i] != 0 || (options.labelMethyls && deg == 1)
            guard show else { continue }
            labeled[i] = true
            if let text = pseudo {
                let left = Self.extendsLeft(i, points: p, adj: adj)
                let (x0, x1) = Self.labelExtent(text, left: left, subscriptDigits: options.subscriptDigits)
                boxes[i] = (x0 * options.fontScale, x1 * options.fontScale)
                labels.append(Label(atom: i, at: p[i], symbol: text, atomicNumber: z, hydrogens: 0, hydrogensOnLeft: left,
                                    charge: d.formalCharge[i], pseudo: true, x0: x0, x1: x1))
                continue
            }
            var mean = Vec2.zero
            for j in adj[i] { mean += p[j] - p[i] }
            // Hydrogens go left when the bonds come from the right (HO–, H2N–), right otherwise.
            let left = deg > 0 && mean.x > 0.25 * Double(deg)
            let isotope = m.atoms[i].isotope, ownSymbol = z == 1 && (isotope == 2 || isotope == 3)
            labels.append(Label(atom: i, at: p[i], symbol: z == 0 ? "X" : ownSymbol ? m.atoms[i].isotopeSymbol : Elements.element(z).symbol, atomicNumber: z,
                                hydrogens: d.hydrogenCount[i], hydrogensOnLeft: left, charge: d.formalCharge[i], isotope: ownSymbol ? nil : isotope))
        }

        // Bonds.
        let rings = m.smallestSetOfSmallestRings()
        let clearance = 0.36 * options.fontScale / 0.62
        /// Bond length hidden by the label of atom `i` toward `u`; free text is cut at the edge of its real box.
        func hidden(_ i: Int, _ u: Vec2, _ l: Double) -> Double {
            guard let (x0, x1) = boxes[i] else { return min(clearance, l * 0.4) }
            let pad = 0.1
            let tx = abs(u.x) < 1e-6 ? .infinity : ((u.x > 0 ? x1 : -x0) + pad) / abs(u.x)
            let ty = abs(u.y) < 1e-6 ? .infinity : (0.36 * options.fontScale + pad) / abs(u.y)
            return min(tx, ty, l * 0.7)
        }
        func trimmed(_ i: Int, _ j: Int) -> (Vec2, Vec2) {
            var a = p[i], b = p[j]
            let d = b - a, l = simd_length(d)
            guard l > 1e-6 else { return (a, b) }
            let u = d / l
            if labeled[i] { a += u * hidden(i, u, l) }
            if labeled[j] { b -= u * hidden(j, -u, l) }
            return (a, b)
        }
        for (k, bond) in m.bonds.enumerated() {
            let i = bond.a, j = bond.b
            let (a, b) = trimmed(i, j)
            let order = d.displayOrders[k]
            let dir = b - a
            let len = simd_length(dir)
            guard len > 1e-6 else { continue }
            let u = dir / len
            let normal = Vec2(-u.y, u.x)
            if let w = d.wedges[k], order == .single {
                let fromI = w.from == i
                wedges.append(Wedge(a: fromI ? a : b, b: fromI ? b : a, hashed: w.kind == .hashed,
                                    atomA: fromI ? i : j, atomB: fromI ? j : i))
                continue
            }
            switch order {
            case .single:
                lines.append(Line(a: a, b: b, atomA: i, atomB: j))
            case .triple:
                lines.append(Line(a: a, b: b, atomA: i, atomB: j))
                lines.append(Line(a: a + normal * 0.15, b: b + normal * 0.15, atomA: i, atomB: j))
                lines.append(Line(a: a - normal * 0.15, b: b - normal * 0.15, atomA: i, atomB: j))
            case .double, .aromatic:
                let dashed = order == .aromatic
                // Ring bond: the second line goes inside the (smallest) ring, shortened at carbon ends.
                if let ring = rings.filter({ r in Self.ringHasBond(r, i, j) }).min(by: { $0.count < $1.count }) {
                    var c = Vec2.zero
                    for x in ring { c += p[x] }
                    c /= Double(ring.count)
                    let side: Double = simd_dot(c - (p[i] + p[j]) / 2, normal) > 0 ? 1 : -1
                    lines.append(Line(a: a, b: b, atomA: i, atomB: j))
                    let off = normal * side * 0.18
                    let sa = labeled[i] ? 0 : 0.14, sb = labeled[j] ? 0 : 0.14
                    lines.append(Line(a: a + off + u * (len * sa), b: b + off - u * (len * sb), dashed: dashed, atomA: i, atomB: j))
                } else {
                    let otherI = adj[i].filter { $0 != j }, otherJ = adj[j].filter { $0 != i }
                    if otherI.isEmpty || otherJ.isEmpty || (labeled[i] && labeled[j]) {
                        // Terminal (C=O, C=CH2) or between labels: centred pair.
                        lines.append(Line(a: a + normal * 0.09, b: b + normal * 0.09, atomA: i, atomB: j))
                        lines.append(Line(a: a - normal * 0.09, b: b - normal * 0.09, dashed: dashed, atomA: i, atomB: j))
                    } else {
                        // Chain alkene: the second line on the side with more substituents.
                        var score = 0.0
                        for x in otherI + otherJ { score += simd_dot(p[x] - p[i], normal) > 0 ? 1 : -1 }
                        let side: Double = score >= 0 ? 1 : -1
                        lines.append(Line(a: a, b: b, atomA: i, atomB: j))
                        let off = normal * side * 0.18
                        let sa = labeled[i] ? 0 : 0.14, sb = labeled[j] ? 0 : 0.14
                        lines.append(Line(a: a + off + u * (len * sa), b: b + off - u * (len * sb), dashed: dashed, atomA: i, atomB: j))
                    }
                }
            }
        }

        let centers = Dictionary((options.stereo?.centers ?? []).map { ($0.atom, $0.label?.rawValue) }) { a, _ in a }
        if options.atomNumbers || !centers.isEmpty {
            for i in 0..<n {
                let label = centers[d.sourceIndex[i]] ?? nil
                let words = [options.atomNumbers ? "\(d.sourceIndex[i] + 1)" : nil, label.map { "(\($0))" }].compactMap { $0 }
                if words.isEmpty { continue }
                let dirs = Depiction.freeDirections(at: p[i], neighbours: adj[i].map { p[$0] }, count: 1)
                notes.append(Note(at: p[i] + (dirs.first ?? Vec2(0.3, 0.3)) * (labeled[i] ? 0.55 : 0.32), text: words.joined(separator: " ")))
            }
        }
        for db in options.stereo?.doubleBonds ?? [] {
            guard let label = db.label, let i = d.sourceIndex.firstIndex(of: db.a), let j = d.sourceIndex.firstIndex(of: db.b) else { continue }
            let mid = (p[i] + p[j]) / 2, axis = p[j] - p[i], l = simd_length(axis)
            guard l > 1e-6 else { continue }
            // On the side of the bond with more room.
            let sides = [Vec2(-axis.y, axis.x) / l * 0.38, Vec2(axis.y, -axis.x) / l * 0.38].map { mid + $0 }
            func room(_ q: Vec2) -> Double { p.indices.filter { $0 != i && $0 != j }.map { simd_length(p[$0] - q) }.min() ?? 1 }
            notes.append(Note(at: room(sides[0]) >= room(sides[1]) ? sides[0] : sides[1], text: "(\(label.rawValue))"))
        }

        // Bounds: atoms plus a margin for labels.
        if n > 0 {
            var lo = p[0], hi = p[0]
            for q in p { lo = simd_min(lo, q); hi = simd_max(hi, q) }
            let f = options.fontScale
            for l in labels {
                let extra = Double(l.hydrogenText.count + l.chargeText.count) * 0.55 * f
                if l.pseudo {
                    lo = simd_min(lo, l.at + Vec2(l.x0 * f, -0.6 * f))
                    hi = simd_max(hi, l.at + Vec2(l.x1 * f + Double(l.chargeText.count) * 0.45 * f, 0.55 * f))
                    continue
                }
                let w = 0.35 * f * Double(l.symbol.count)
                lo = simd_min(lo, l.at - Vec2(w + 0.4 * f * Double(l.isotope.map { String($0).count } ?? 0) + (l.hydrogensOnLeft ? extra : 0), 0.45 * f))
                hi = simd_max(hi, l.at + Vec2(w + (l.hydrogensOnLeft ? 0 : extra), 0.55 * f))
            }
            for t in notes { lo = simd_min(lo, t.at - Vec2(0.2, 0.2)); hi = simd_max(hi, t.at + Vec2(0.2, 0.2)) }
            minPoint = lo; maxPoint = hi
        }
    }

    /// Free-text labels run to the left when the bonds come from the right (the rule for HO–, H2N–).
    static func extendsLeft(_ i: Int, points p: [Vec2], adj: [[Int]]) -> Bool {
        var x = 0.0
        for j in adj[i] { x += p[j].x - p[i].x }
        return !adj[i].isEmpty && x > 0.25 * Double(adj[i].count)
    }

    /// Extent (em) of a free-text label left and right of its atom: its first character (last, when it runs to the
    /// left) is centred on the atom.
    static func labelExtent(_ text: String, left: Bool, subscriptDigits: Bool) -> (Double, Double) {
        let (base, digits) = subscriptDigits ? PseudoLabel.splitTrailingDigits(text) : (text, "")
        let w = TextMetrics.width(base) + 0.7 * TextMetrics.width(digits)
        if left {
            let last = digits.isEmpty ? TextMetrics.width(text.suffix(1)) : 0.7 * TextMetrics.width(digits.suffix(1))
            return (last / 2 - w, last / 2)
        }
        let first = TextMetrics.width(text.prefix(1))
        return (-first / 2, w - first / 2)
    }

    static func ringHasBond(_ r: [Int], _ i: Int, _ j: Int) -> Bool {
        for k in r.indices {
            let a = r[k], b = r[(k + 1) % r.count]
            if (a == i && b == j) || (a == j && b == i) { return true }
        }
        return false
    }

    // MARK: SVG

    public struct SVGOptions: Sendable {
        /// Bond length in px (ACS 1996: 14.4 pt; 30 px reads well on screen).
        public var bondLength = 30.0
        public var padding = 12.0
        public var lineWidth = 1.6
        /// Colour labels by element (nil: everything in `foreground`).
        public var colorByElement = true
        public var foreground = "#000000"
        public var background: String? = "#FFFFFF"
        public var fontFamily = "Arial, Helvetica, sans-serif"
        public init() {}
    }

    /// Hex colour for an element label (ChemDraw-like: N blue, O red, S yellow-brown, halogens green…).
    public static func labelColorHex(_ z: Int) -> String {
        switch z {
        case 7: "#2F50F8"; case 8: "#E01F1F"; case 9, 17: "#1FA01F"; case 35: "#A52A2A"; case 53: "#6A1B9A"
        case 15: "#E07000"; case 16: "#B8A000"; case 5: "#D67F00"; case 1: "#555555"
        default: "#000000"
        }
    }

    public func svg(_ o: SVGOptions = SVGOptions()) -> String {
        let s = o.bondLength
        let w = size.x * s + 2 * o.padding, h = size.y * s + 2 * o.padding
        func X(_ v: Vec2) -> Double { (v.x - minPoint.x) * s + o.padding }
        func Y(_ v: Vec2) -> Double { (maxPoint.y - v.y) * s + o.padding }
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        let fs = options.fontScale * s
        var out = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(f(w))" height="\(f(h))" viewBox="0 0 \(f(w)) \(f(h))">

        """
        if let bg = o.background { out += "<rect width=\"100%\" height=\"100%\" fill=\"\(bg)\"/>\n" }
        out += "<g stroke=\"\(o.foreground)\" stroke-width=\"\(f(o.lineWidth))\" stroke-linecap=\"round\">\n"
        for l in lines {
            out += "<line x1=\"\(f(X(l.a)))\" y1=\"\(f(Y(l.a)))\" x2=\"\(f(X(l.b)))\" y2=\"\(f(Y(l.b)))\"\(l.dashed ? " stroke-dasharray=\"3,3\"" : "")/>\n"
        }
        for w in wedges {
            let dir = w.b - w.a, len = simd_length(dir)
            guard len > 1e-6 else { continue }
            let nrm = Vec2(-dir.y, dir.x) / len * w.halfWidth
            if w.hashed {
                for k in 1...6 {
                    let t = Double(k) / 6.5
                    let c = w.a + dir * t, h = nrm * t
                    out += "<line x1=\"\(f(X(c + h)))\" y1=\"\(f(Y(c + h)))\" x2=\"\(f(X(c - h)))\" y2=\"\(f(Y(c - h)))\" stroke-width=\"\(f(o.lineWidth * 0.8))\"/>\n"
                }
            } else {
                let p1 = w.b + nrm, p2 = w.b - nrm
                out += "<polygon points=\"\(f(X(w.a))),\(f(Y(w.a))) \(f(X(p1))),\(f(Y(p1))) \(f(X(p2))),\(f(Y(p2)))\" fill=\"\(o.foreground)\" stroke=\"none\"/>\n"
            }
        }
        out += "</g>\n<g font-family=\"\(o.fontFamily)\" font-size=\"\(f(fs))\">\n"
        for l in labels {
            let color = o.colorByElement ? Self.labelColorHex(l.atomicNumber) : o.foreground
            let x = X(l.at), y = Y(l.at) + fs * 0.36
            if l.pseudo {
                func esc(_ s: String) -> String {
                    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                }
                let (base, digits) = options.subscriptDigits ? PseudoLabel.splitTrailingDigits(l.symbol) : (l.symbol, "")
                let sub = digits.isEmpty ? "" : "<tspan dy=\"\(f(fs * 0.2))\" font-size=\"\(f(fs * 0.7))\">\(digits)</tspan>"
                out += "<text x=\"\(f(x + fs * (l.hydrogensOnLeft ? l.x1 : l.x0)))\" y=\"\(f(y))\" text-anchor=\"\(l.hydrogensOnLeft ? "end" : "start")\" fill=\"\(color)\">\(esc(base))\(sub)</text>\n"
                if l.charge != 0 {
                    out += "<text x=\"\(f(x + fs * l.x1))\" y=\"\(f(y - fs * 0.45))\" font-size=\"\(f(fs * 0.7))\" fill=\"\(color)\">\(l.chargeText)</text>\n"
                }
                continue
            }
            let half = fs * 0.34 * Double(max(1, l.symbol.count))
            out += "<text x=\"\(f(x))\" y=\"\(f(y))\" text-anchor=\"middle\" fill=\"\(color)\">\(l.symbol)</text>\n"
            let mass = l.isotope.map(String.init) ?? "", massWidth = Double(mass.count) * fs * 0.4
            if !mass.isEmpty {
                out += "<text x=\"\(f(x - half))\" y=\"\(f(y - fs * 0.4))\" text-anchor=\"end\" font-size=\"\(f(fs * 0.7))\" fill=\"\(color)\">\(mass)</text>\n"
            }
            var tail = ""
            if l.hydrogens > 0 {
                tail += "H" + (l.hydrogens > 1 ? "<tspan dy=\"\(f(fs * 0.3))\" font-size=\"\(f(fs * 0.7))\">\(l.hydrogens)</tspan><tspan dy=\"\(f(-fs * 0.3))\"></tspan>" : "")
            }
            if !tail.isEmpty {
                if l.hydrogensOnLeft {
                    out += "<text x=\"\(f(x - half - massWidth))\" y=\"\(f(y))\" text-anchor=\"end\" fill=\"\(color)\">\(tail)</text>\n"
                } else {
                    out += "<text x=\"\(f(x + half))\" y=\"\(f(y))\" text-anchor=\"start\" fill=\"\(color)\">\(tail)</text>\n"
                }
            }
            if l.charge != 0 {
                let hw = l.hydrogensOnLeft || l.hydrogens == 0 ? 0 : fs * (0.62 + (l.hydrogens > 1 ? 0.4 : 0))
                out += "<text x=\"\(f(x + half + hw))\" y=\"\(f(y - fs * 0.45))\" font-size=\"\(f(fs * 0.7))\" fill=\"\(color)\">\(l.chargeText)</text>\n"
            }
        }
        for t in notes {
            out += "<text x=\"\(f(X(t.at)))\" y=\"\(f(Y(t.at) + fs * 0.2))\" text-anchor=\"middle\" font-size=\"\(f(fs * 0.55))\" fill=\"#8E8E93\">\(t.text)</text>\n"
        }
        out += "</g>\n</svg>\n"
        return out
    }
}
