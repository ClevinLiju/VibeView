import SwiftUI
import simd
import AppKit
import MolCore

/// Colours and sizes for drawing a `StructureDrawing`.
struct DrawingStyle: Equatable {
    var foreground: Color = .primary
    var colorByElement = true
    /// Largest bond length on screen, in points.
    var maxBondLength: CGFloat = 34
    var lineWidth: CGFloat = 1.5
    var padding: CGFloat = 16

    static func labelColor(_ z: Int, style: DrawingStyle) -> Color {
        guard style.colorByElement else { return style.foreground }
        switch z {
        case 7: return Color(red: 0.18, green: 0.31, blue: 0.97)
        case 8: return Color(red: 0.88, green: 0.12, blue: 0.12)
        case 9, 17: return Color(red: 0.12, green: 0.63, blue: 0.12)
        case 35: return Color(red: 0.65, green: 0.16, blue: 0.16)
        case 53: return Color(red: 0.42, green: 0.11, blue: 0.60)
        case 15: return Color(red: 0.88, green: 0.44, blue: 0.0)
        case 16: return Color(red: 0.72, green: 0.63, blue: 0.0)
        case 5: return Color(red: 0.84, green: 0.50, blue: 0.0)
        default: return style.foreground
        }
    }
}

/// Draws a skeletal structure, scaled to fit (bond length capped at `style.maxBondLength`).
struct StructureCanvas: View {
    let drawing: StructureDrawing
    var style = DrawingStyle()

    var body: some View {
        Canvas { ctx, size in Self.render(drawing, style: style, in: &ctx, size: size) }
    }

    /// Bond length (pt) that fits the drawing in `size`.
    static func scale(_ d: StructureDrawing, style: DrawingStyle, size: CGSize) -> CGFloat {
        let w = max(d.size.x, 0.5), h = max(d.size.y, 0.5)
        let s = min((size.width - 2 * style.padding) / w, (size.height - 2 * style.padding) / h)
        return max(4, min(style.maxBondLength, s))
    }

    /// `fixed`: draw at this scale (pt per bond) around this model point instead of fitting (the editor).
    static func render(_ d: StructureDrawing, style: DrawingStyle, in ctx: inout GraphicsContext, size: CGSize,
                       fixed: (scale: CGFloat, center: Vec2)? = nil) {
        let s = fixed?.scale ?? scale(d, style: style, size: size)
        let cx = fixed?.center.x ?? (d.minPoint.x + d.maxPoint.x) / 2, cy = fixed?.center.y ?? (d.minPoint.y + d.maxPoint.y) / 2
        func pt(_ v: Vec2) -> CGPoint {
            CGPoint(x: size.width / 2 + CGFloat(v.x - cx) * s, y: size.height / 2 - CGFloat(v.y - cy) * s)
        }
        let lw = max(0.8, style.lineWidth * s / 30)
        var solid = Path(), dashed = Path()
        for l in d.lines {
            if l.dashed { dashed.move(to: pt(l.a)); dashed.addLine(to: pt(l.b)) }
            else { solid.move(to: pt(l.a)); solid.addLine(to: pt(l.b)) }
        }
        ctx.stroke(solid, with: .color(style.foreground), style: StrokeStyle(lineWidth: lw, lineCap: .round))
        ctx.stroke(dashed, with: .color(style.foreground), style: StrokeStyle(lineWidth: lw, lineCap: .round, dash: [3 * lw, 2.5 * lw]))
        // Stereo wedges: solid triangles toward the viewer, hashed away.
        for w in d.wedges {
            let dir = w.b - w.a, len = simd_length(dir)
            guard len > 1e-6 else { continue }
            let nrm = Vec2(-dir.y, dir.x) / len * w.halfWidth
            if w.hashed {
                var hp = Path()
                for k in 1...6 {
                    let t = Double(k) / 6.5
                    let c = w.a + dir * t, h = nrm * t
                    hp.move(to: pt(c + h)); hp.addLine(to: pt(c - h))
                }
                ctx.stroke(hp, with: .color(style.foreground), style: StrokeStyle(lineWidth: lw * 0.8, lineCap: .round))
            } else {
                var tri = Path()
                tri.move(to: pt(w.a)); tri.addLine(to: pt(w.b + nrm)); tri.addLine(to: pt(w.b - nrm)); tri.closeSubpath()
                ctx.fill(tri, with: .color(style.foreground))
            }
        }

        let fs = CGFloat(d.options.fontScale) * s
        let font = Font.system(size: fs, weight: .regular, design: .default)
        let small = Font.system(size: fs * 0.7)
        for l in d.labels {
            let color = DrawingStyle.labelColor(l.atomicNumber, style: style)
            let c = pt(l.at)
            if l.pseudo {   // free text (R1, Ar) runs away from the bonds; the widths in the drawing are Helvetica's
                let (base, digits) = d.options.subscriptDigits ? PseudoLabel.splitTrailingDigits(l.symbol) : (l.symbol, "")
                let t = Text(base).font(.custom("Helvetica", size: fs)).foregroundColor(color)
                    + Text(digits).font(.custom("Helvetica", size: fs * 0.7)).baselineOffset(-fs * 0.2).foregroundColor(color)
                ctx.draw(ctx.resolve(t), at: CGPoint(x: c.x + fs * CGFloat(l.hydrogensOnLeft ? l.x1 : l.x0), y: c.y), anchor: l.hydrogensOnLeft ? .trailing : .leading)
                if l.charge != 0 {
                    ctx.draw(ctx.resolve(Text(l.chargeText).font(small).baselineOffset(fs * 0.45).foregroundColor(color)), at: CGPoint(x: c.x + fs * CGFloat(l.x1), y: c.y), anchor: .leading)
                }
                continue
            }
            let sym = ctx.resolve(Text(l.symbol).font(font).foregroundColor(color))
            let symSize = sym.measure(in: CGSize(width: 1000, height: 1000))
            ctx.draw(sym, at: c, anchor: .center)
            var tail = Text("")
            if l.hydrogens > 0 {
                tail = Text("H").font(font).foregroundColor(color)
                if l.hydrogens > 1 { tail = tail + Text("\(l.hydrogens)").font(small).baselineOffset(-fs * 0.25).foregroundColor(color) }
            }
            let charge = l.charge != 0 ? Text(l.chargeText).font(small).baselineOffset(fs * 0.45).foregroundColor(color) : Text("")
            if l.hydrogensOnLeft {
                if l.hydrogens > 0 { ctx.draw(ctx.resolve(tail), at: CGPoint(x: c.x - symSize.width / 2, y: c.y), anchor: .trailing) }
                if l.charge != 0 { ctx.draw(ctx.resolve(charge), at: CGPoint(x: c.x + symSize.width / 2, y: c.y), anchor: .leading) }
            } else {
                ctx.draw(ctx.resolve(tail + charge), at: CGPoint(x: c.x + symSize.width / 2, y: c.y), anchor: .leading)
            }
        }
        for n in d.notes {
            ctx.draw(Text(n.text).font(.system(size: max(7, fs * 0.55))).foregroundColor(.secondary), at: pt(n.at), anchor: .center)
        }
    }
}
