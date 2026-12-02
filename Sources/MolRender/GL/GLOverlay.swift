import Foundation
import simd
import CCairo
import MolCore

/// A premultiplied BGRA (Cairo ARGB32, little endian) image the size of the frame.
final class OverlayImage {
    let width: Int, height: Int
    let surface: OpaquePointer
    init(width: Int, height: Int) {
        self.width = width; self.height = height
        surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32(width), Int32(height))
    }
    deinit { cairo_surface_destroy(surface) }
    func withBGRA(_ body: (UnsafeRawPointer?) -> Void) {
        cairo_surface_flush(surface)
        body(UnsafeRawPointer(cairo_image_surface_get_data(surface)))
    }
}

/// Projection used by the overlay: world point -> device pixels (top-left origin) and view depth (Å, > 0 in front).
struct OverlayProjector {
    let viewProj: Mat4
    let view: Mat4
    let width: Double, height: Double
    let ortho: Bool
    /// Device pixels per Å at depth 1 (perspective) or everywhere (orthographic).
    let pixelScale: Double

    func project(_ p: Vec3) -> (x: Double, y: Double, depth: Double)? {
        let c = viewProj.transform(SIMD4(p.x, p.y, p.z, 1))
        guard ortho || c.w > 1e-6 else { return nil }
        let n = SIMD3(c.x, c.y, c.z) / c.w
        guard n.z >= -1, n.z <= 1 else { return nil }
        let v = view.transform(SIMD4(p.x, p.y, p.z, 1))
        return ((n.x * 0.5 + 0.5) * width, (1 - (n.y * 0.5 + 0.5)) * height, -v.z)
    }
    func pixelsPerUnit(depth: Double) -> Double { ortho ? pixelScale : pixelScale / max(depth, 1e-3) }
}

/// Paints labels, measurement values, axes, scale bar, lasso/box and the hover tooltip with Cairo.
@MainActor enum OverlayPainter {
    struct ExportFraming { var fovScale: Double; var scale: Double }

    /// nil when there is nothing to draw (saves the upload).
    static func paint(renderer r: MoleculeRenderer, width: Int, height: Int, scale: Double, export: ExportFraming?) -> OverlayImage? {
        let o = r.options
        let hasLabels = o.labelMode != .none
        let st = r.interaction
        let tooltip = export == nil && r.showsHoverTooltip ? r.hoverTooltip() : nil
        let busy = hasLabels || !o.measurements.isEmpty || !o.pickNumbers.isEmpty || o.showAxes || o.showScaleBar
            || (export == nil && (st.lasso.count > 1 || st.boxStart != nil || tooltip != nil))
        guard busy, width > 0, height > 0 else { return nil }

        let img = OverlayImage(width: width, height: height)
        guard let cr = cairo_create(img.surface) else { return nil }
        defer { cairo_destroy(cr) }
        cairo_set_antialias(cr, CAIRO_ANTIALIAS_BEST)
        let cam = r.camera
        let fovScale = export?.fovScale ?? 1
        let aspect = Double(width) / Double(height)
        let view = cam.viewMatrix()
        let proj = cam.projectionMatrix(aspect: aspect, fovScale: fovScale)
        let ortho = cam.projection == .orthographic
        let ps = ortho ? Double(height) / (2 * cam.orthographicScale * fovScale)
                       : Double(height) / (2 * tan(degToRad(cam.fieldOfView) / 2) * fovScale)
        let pj = OverlayProjector(viewProj: proj * view, view: view, width: Double(width), height: Double(height), ortho: ortho, pixelScale: ps)
        let fg = o.theme.foreground, bg = o.resolvedBackground
        let pos = r.displayedPositions
        let m = r.molecule

        cairo_select_font_face(cr, "Sans", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD)

        // Atom labels: world-sized (labelSize Å), clamped to stay legible.
        if hasLabels {
            var items: [(String, Double, Double, Double, Double)] = []   // text, x, y, size, depth
            for (i, a) in m.atoms.enumerated() where RenderMetrics.isAtomVisible(i, in: m, options: o) {
                guard let s = LabelLayerBuilder.text(for: a, index: i, mode: o.labelMode), i < pos.count, let p = pj.project(pos[i]) else { continue }
                let ppu = pj.pixelsPerUnit(depth: p.depth)
                let rad = RenderMetrics.atomRadius(atomicNumber: a.atomicNumber, options: o) * 0.72 * ppu
                let size = min(max(o.labelSize * ppu, 9 * scale), 34 * scale)
                items.append((s, p.x + rad, p.y - rad, size, p.depth))
            }
            items.sort { $0.4 > $1.4 }   // far first
            for (s, x, y, size, _) in items {
                text(cr, s, x: x, y: y, size: size, color: fg, halo: bg, anchor: .bottomLeft, scale: scale)
            }
        }

        // Measurement values.
        if !o.measurements.isEmpty {
            let values = r.measurementValues()
            let mc = MeasurementLayerBuilder.color
            for (k, ms) in o.measurements.enumerated() {
                let at = ms.atoms
                guard at.allSatisfy({ $0 >= 0 && $0 < pos.count }), k < values.count, values[k].isFinite else { continue }
                let anchor: Vec3
                let label: String
                switch ms {
                case let .distance(a, b): anchor = (pos[a] + pos[b]) / 2; label = String(format: "%.3f Å", values[k])
                case let .angle(a, b, c):
                    let u = simd_normalize(pos[a] - pos[b]) + simd_normalize(pos[c] - pos[b])
                    anchor = pos[b] + (simd_length(u) > 1e-6 ? simd_normalize(u) * 0.55 : .zero)
                    label = String(format: "%.1f°", values[k])
                case let .dihedral(a, b, c, d): anchor = (pos[a] + pos[b] + pos[c] + pos[d]) / 4; label = String(format: "%.1f°", values[k])
                }
                guard let p = pj.project(anchor) else { continue }
                let size = min(max(o.labelSize * pj.pixelsPerUnit(depth: p.depth), 10 * scale), 30 * scale)
                text(cr, label, x: p.x + 4 * scale, y: p.y - 4 * scale, size: size, color: mc, halo: bg, anchor: .bottomLeft, scale: scale)
            }
        }

        // Order badges "1", "2", … on the atoms being picked (Modify Bond / Angle / Dihedral).
        if !o.pickNumbers.isEmpty {
            let pc = MeasurementLayerBuilder.pickNumberColor
            for (k, i) in o.pickNumbers.enumerated() where i >= 0 && i < pos.count && i < m.atoms.count {
                guard let p = pj.project(pos[i]) else { continue }
                let ppu = pj.pixelsPerUnit(depth: p.depth)
                let rad = RenderMetrics.atomRadius(atomicNumber: m.atoms[i].atomicNumber, options: o) * 0.72 * ppu
                let size = min(max(o.labelSize * 1.4 * ppu, 13 * scale), 36 * scale)
                text(cr, "\(k + 1)", x: p.x + rad, y: p.y - rad, size: size, color: pc, halo: bg, anchor: .bottomLeft, scale: scale)
            }
        }

        // Axis triad (bottom left).
        if o.showAxes {
            let origin = (x: 44.0 * scale, y: Double(height) - 44 * scale)
            let len = 30.0 * scale
            let inv = cam.orientation.inverse
            var axes: [(Vec3, RGBA, String)] = [(Vec3(1, 0, 0), RGBA(0.9, 0.25, 0.2), "x"), (Vec3(0, 1, 0), RGBA(0.25, 0.75, 0.3), "y"),
                                                 (Vec3(0, 0, 1), RGBA(0.25, 0.45, 0.95), "z")]
            axes.sort { inv.act($0.0).z < inv.act($1.0).z }
            for (v, c, name) in axes {
                let e = inv.act(v)
                cairo_set_line_width(cr, 2.2 * scale)
                cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
                cairo_set_source_rgba(cr, c.r, c.g, c.b, 1)
                cairo_move_to(cr, origin.x, origin.y)
                cairo_line_to(cr, origin.x + e.x * len, origin.y - e.y * len)
                cairo_stroke(cr)
                text(cr, name, x: origin.x + e.x * (len + 9 * scale), y: origin.y - e.y * (len + 9 * scale), size: 11 * scale,
                     color: c, halo: nil, anchor: .center, scale: scale)
            }
        }

        // Scale bar (bottom right).
        if o.showScaleBar {
            let wpp = ortho ? 1 / ps : cam.distance / ps        // Å per device pixel at the target depth
            let (ang, px) = ScaleBarMath.niceLength(worldPerPoint: wpp, targetPoints: 90 * scale, unit: o.scaleBarUnit)
            if px > 4, px < Double(width) {
                let x0 = Double(width) - 24 * scale - px, y0 = Double(height) - 22 * scale
                cairo_set_source_rgba(cr, fg.r, fg.g, fg.b, 1)
                cairo_set_line_width(cr, 1.5 * scale)
                cairo_move_to(cr, x0, y0 - 4 * scale); cairo_line_to(cr, x0, y0)
                cairo_line_to(cr, x0 + px, y0); cairo_line_to(cr, x0 + px, y0 - 4 * scale)
                cairo_stroke(cr)
                text(cr, ScaleBarMath.label(ang, unit: o.scaleBarUnit), x: x0 + px / 2, y: y0 - 6 * scale, size: 10.5 * scale, color: fg, halo: nil, anchor: .bottomCenter, scale: scale)
            }
        }

        if export == nil {
            let sel = o.selectionColor
            // Lasso
            if st.lasso.count > 1 {
                cairo_new_path(cr)
                cairo_move_to(cr, Double(st.lasso[0].x) * scale, Double(st.lasso[0].y) * scale)
                for q in st.lasso.dropFirst() { cairo_line_to(cr, Double(q.x) * scale, Double(q.y) * scale) }
                cairo_close_path(cr)
                cairo_set_source_rgba(cr, sel.r, sel.g, sel.b, 0.15)
                cairo_fill_preserve(cr)
                var dash: [Double] = [5 * scale, 3 * scale]
                cairo_set_dash(cr, &dash, 2, 0)
                cairo_set_line_width(cr, 1.2 * scale)
                cairo_set_source_rgba(cr, sel.r, sel.g, sel.b, 0.95)
                cairo_stroke(cr)
                cairo_set_dash(cr, nil, 0, 0)
            }
            // Rubber band
            if let a = st.boxStart, let b = st.boxEnd {
                let x = Double(min(a.x, b.x)) * scale, y = Double(min(a.y, b.y)) * scale
                let w = Double(abs(a.x - b.x)) * scale, h = Double(abs(a.y - b.y)) * scale
                cairo_rectangle(cr, x, y, w, h)
                cairo_set_source_rgba(cr, sel.r, sel.g, sel.b, 0.18)
                cairo_fill_preserve(cr)
                var dash: [Double] = [4 * scale, 3 * scale]
                cairo_set_dash(cr, &dash, 2, 0)
                cairo_set_line_width(cr, 1 * scale)
                cairo_set_source_rgba(cr, sel.r, sel.g, sel.b, 0.9)
                cairo_stroke(cr)
                cairo_set_dash(cr, nil, 0, 0)
            }
            if let t = tooltip, let loc = r.lastHoverLocation { drawTooltip(cr, t, at: loc, scale: scale, width: Double(width), height: Double(height)) }
        }
        return img
    }

    enum Anchor { case bottomLeft, center, bottomCenter, topLeft }

    static func text(_ cr: OpaquePointer, _ s: String, x: Double, y: Double, size: Double, color: RGBA, halo: RGBA?,
                     anchor: Anchor, scale: Double) {
        cairo_set_font_size(cr, size)
        var ext = cairo_text_extents_t()
        cairo_text_extents(cr, s, &ext)
        var px = x, py = y
        switch anchor {
        case .bottomLeft: break
        case .center: px -= ext.width / 2 + ext.x_bearing; py += ext.height / 2
        case .bottomCenter: px -= ext.width / 2 + ext.x_bearing
        case .topLeft: py += ext.height
        }
        if let h = halo {
            cairo_move_to(cr, px, py)
            cairo_text_path(cr, s)
            cairo_set_source_rgba(cr, h.r, h.g, h.b, 0.85)
            cairo_set_line_width(cr, max(2, size * 0.18))
            cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND)
            cairo_stroke(cr)
        }
        cairo_move_to(cr, px, py)
        cairo_set_source_rgba(cr, color.r, color.g, color.b, color.a)
        cairo_show_text(cr, s)
    }

    static func drawTooltip(_ cr: OpaquePointer, _ t: HoverTooltip, at loc: CGPoint, scale s: Double, width: Double, height: Double) {
        let lines: [(String, Bool)] = [(t.title + (t.subtitle.isEmpty ? "" : "  " + t.subtitle), true)] + t.rows.map { ("\($0.label): \($0.value)", false) }
        let fs = 12 * s, lh = 16 * s, pad = 8 * s
        var w = 0.0
        for (l, bold) in lines {
            cairo_select_font_face(cr, "Sans", CAIRO_FONT_SLANT_NORMAL, bold ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL)
            cairo_set_font_size(cr, fs)
            var e = cairo_text_extents_t(); cairo_text_extents(cr, l, &e)
            w = max(w, e.x_advance)
        }
        let bw = w + pad * 2 + 12 * s, bh = Double(lines.count) * lh + pad * 1.4
        var x = Double(loc.x) * s + 16 * s, y = Double(loc.y) * s + 16 * s
        if x + bw > width - 4 { x = Double(loc.x) * s - bw - 12 * s }
        if y + bh > height - 4 { y = Double(loc.y) * s - bh - 12 * s }
        let rr = 7 * s
        cairo_new_path(cr)
        cairo_arc(cr, x + bw - rr, y + rr, rr, -.pi / 2, 0)
        cairo_arc(cr, x + bw - rr, y + bh - rr, rr, 0, .pi / 2)
        cairo_arc(cr, x + rr, y + bh - rr, rr, .pi / 2, .pi)
        cairo_arc(cr, x + rr, y + rr, rr, .pi, 3 * .pi / 2)
        cairo_close_path(cr)
        cairo_set_source_rgba(cr, 0.13, 0.14, 0.16, 0.92)
        cairo_fill_preserve(cr)
        cairo_set_source_rgba(cr, 1, 1, 1, 0.12)
        cairo_set_line_width(cr, 1 * s)
        cairo_stroke(cr)
        // accent dot
        cairo_arc(cr, x + pad + 4 * s, y + pad + lh * 0.45, 4 * s, 0, 2 * .pi)
        cairo_set_source_rgba(cr, t.accent.r, t.accent.g, t.accent.b, 1)
        cairo_fill(cr)
        for (k, (l, bold)) in lines.enumerated() {
            cairo_select_font_face(cr, "Sans", CAIRO_FONT_SLANT_NORMAL, bold ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL)
            cairo_set_font_size(cr, fs)
            cairo_move_to(cr, x + pad + 12 * s, y + pad + lh * Double(k) + fs * 0.9)
            let a = bold ? 1.0 : 0.8
            cairo_set_source_rgba(cr, 0.96, 0.96, 0.97, a)
            cairo_show_text(cr, l)
        }
    }
}

extension MoleculeRenderer {
    /// Tooltip for the current hover target (nil when nothing is hovered).
    func hoverTooltip() -> HoverTooltip? {
        guard hovered != .none else { return nil }
        let t = HoverTooltip.make(HoverInfo.make(hovered, molecule: molecule, location: lastHoverLocation), molecule: molecule,
                                  measurements: options.measurements)
        return t.isEmpty ? nil : residueNamedTooltip(t)
    }
}
