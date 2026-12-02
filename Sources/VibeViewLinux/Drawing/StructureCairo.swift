// Cairo rendering, copy and export of 2D skeletal drawings (MolCore StructureDrawing / Depiction).
// Linux port of VibeViewApp/Drawing/{StructureCanvas,DrawingExport}.swift.
import Foundation
import CGtk
import CCairo
import MolCore
import MolCommand

/// Colours and sizes for drawing a `StructureDrawing` (macOS `DrawingStyle`).
struct Drawing2DStyle: Equatable {
    var foreground = ChartRGB(r: 0, g: 0, b: 0)
    var colorByElement = true
    /// Largest bond length on screen, in points.
    var maxBondLength = 34.0
    var lineWidth = 1.5
    var padding = 16.0

    static func == (a: Drawing2DStyle, b: Drawing2DStyle) -> Bool {
        a.foreground.r == b.foreground.r && a.foreground.g == b.foreground.g && a.foreground.b == b.foreground.b
            && a.colorByElement == b.colorByElement && a.maxBondLength == b.maxBondLength && a.lineWidth == b.lineWidth && a.padding == b.padding
    }

    /// ChemDraw-like label colours (N blue, O red, halogens green…); carbon and the rest in the foreground.
    func labelColor(_ z: Int) -> ChartRGB {
        guard colorByElement else { return foreground }
        switch z {
        case 7: return ChartRGB(r: 0.18, g: 0.31, b: 0.97)
        case 8: return ChartRGB(r: 0.88, g: 0.12, b: 0.12)
        case 9, 17: return ChartRGB(r: 0.12, g: 0.63, b: 0.12)
        case 35: return ChartRGB(r: 0.65, g: 0.16, b: 0.16)
        case 53: return ChartRGB(r: 0.42, g: 0.11, b: 0.60)
        case 15: return ChartRGB(r: 0.88, g: 0.44, b: 0.0)
        case 16: return ChartRGB(r: 0.72, g: 0.63, b: 0.0)
        case 5: return ChartRGB(r: 0.84, g: 0.50, b: 0.0)
        default: return foreground
        }
    }
}

enum StructureCairo {
    /// Bond length (pt) that fits the drawing in `width`×`height`.
    static func scale(_ d: StructureDrawing, style: Drawing2DStyle, width: Double, height: Double) -> Double {
        let w = max(d.size.x, 0.5), h = max(d.size.y, 0.5)
        let s = min((width - 2 * style.padding) / w, (height - 2 * style.padding) / h)
        return max(4, min(style.maxBondLength, s))
    }

    /// Draw `d` centred in `width`×`height`. `fixed`: draw at this scale (pt per bond) around this model point
    /// instead of fitting (the editor).
    static func render(_ d: StructureDrawing, style: Drawing2DStyle, cr: OpaquePointer, width: Double, height: Double,
                       fixed: (scale: Double, center: Vec2)? = nil) {
        let s = fixed?.scale ?? scale(d, style: style, width: width, height: height)
        let cx = fixed?.center.x ?? (d.minPoint.x + d.maxPoint.x) / 2, cy = fixed?.center.y ?? (d.minPoint.y + d.maxPoint.y) / 2
        func pt(_ v: Vec2) -> (Double, Double) { (width / 2 + (v.x - cx) * s, height / 2 - (v.y - cy) * s) }
        let c = ChartCanvas(cr: cr)
        cairo_save(cr)
        let lw = max(0.8, style.lineWidth * s / 30)
        cairo_set_line_width(cr, lw)
        cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
        c.color(style.foreground)
        for l in d.lines where !l.dashed {
            let a = pt(l.a), b = pt(l.b)
            cairo_move_to(cr, a.0, a.1); cairo_line_to(cr, b.0, b.1)
        }
        cairo_stroke(cr)
        var dash = [3 * lw, 2.5 * lw]
        cairo_set_dash(cr, &dash, 2, 0)
        for l in d.lines where l.dashed {
            let a = pt(l.a), b = pt(l.b)
            cairo_move_to(cr, a.0, a.1); cairo_line_to(cr, b.0, b.1)
        }
        cairo_stroke(cr)
        cairo_set_dash(cr, nil, 0, 0)

        let fs = d.options.fontScale * s
        let small = fs * 0.7
        func textW(_ t: String, _ size: Double) -> Double { c.font(size); return c.textWidth(t) }
        /// Text with its left edge at x, cap-height centred on y + dy.
        func show(_ t: String, _ x: Double, _ y: Double, size: Double) {
            c.font(size)
            cairo_move_to(cr, x, y + size * 0.36)
            cairo_show_text(cr, t)
        }
        for l in d.labels {
            c.color(style.labelColor(l.atomicNumber))
            let (x, y) = pt(l.at)
            let symW = textW(l.symbol, fs)
            show(l.symbol, x - symW / 2, y, size: fs)
            // "H" + subscript count, then the charge as a superscript.
            let hW = l.hydrogens > 0 ? textW("H", fs) : 0
            let nText = l.hydrogens > 1 ? "\(l.hydrogens)" : ""
            let nW = nText.isEmpty ? 0 : textW(nText, small)
            let qText = ascii(l.chargeText)
            func tail(from x0: Double) {
                var x1 = x0
                if l.hydrogens > 0 {
                    show("H", x1, y, size: fs); x1 += hW
                    if !nText.isEmpty { show(nText, x1, y + fs * 0.25, size: small); x1 += nW }
                }
                if !qText.isEmpty && !l.hydrogensOnLeft { show(qText, x1, y - fs * 0.45, size: small) }
            }
            if l.hydrogensOnLeft {
                if l.hydrogens > 0 { tail(from: x - symW / 2 - hW - nW) }
                if !qText.isEmpty { show(qText, x + symW / 2, y - fs * 0.45, size: small) }
            } else {
                tail(from: x + symW / 2)
            }
        }
        c.color(ChartRGB(r: 0.56, g: 0.56, b: 0.58))
        let ns = max(7, fs * 0.55)
        for n in d.notes {
            let (x, y) = pt(n.at)
            show(n.text, x - textW(n.text, ns) / 2, y, size: ns)
        }
        cairo_restore(cr)
    }

    /// Cairo's toy text API has no reliable U+2212; charges use a plain hyphen.
    static func ascii(_ s: String) -> String { s.replacingOccurrences(of: "\u{2212}", with: "-") }
}

/// Copy and save 2D drawings (SVG and CDXML/molfile from MolCore; PNG and PDF rendered with Cairo). Exports are black
/// on white with ACS-like proportions (bond 30 pt).
@MainActor
enum Drawing2DExport {
    /// Points per bond in exported images.
    static let exportBondLength = 30.0

    static func exportStyle(_ s: Drawing2DStyle) -> Drawing2DStyle {
        var e = s
        e.foreground = ChartRGB(r: 0, g: 0, b: 0)
        e.maxBondLength = exportBondLength
        e.padding = 12
        return e
    }

    static func exportSize(_ d: StructureDrawing, style: Drawing2DStyle) -> (w: Double, h: Double) {
        (max(d.size.x, 0.5) * style.maxBondLength + 2 * style.padding, max(d.size.y, 0.5) * style.maxBondLength + 2 * style.padding)
    }

    /// PNG at `scale` × the point size (white background unless `background` is false).
    static func writePNG(_ d: StructureDrawing, style: Drawing2DStyle, to url: URL, scale: Double = 4, background: Bool = true) throws {
        let st = exportStyle(style)
        let (w, h) = exportSize(d, style: st)
        guard let surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, Int32((w * scale).rounded(.up)), Int32((h * scale).rounded(.up))),
              let cr = cairo_create(surface) else { throw CommandError("the drawing could not be rendered") }
        defer { cairo_destroy(cr); cairo_surface_destroy(surface) }
        cairo_scale(cr, scale, scale)
        if background { cairo_set_source_rgb(cr, 1, 1, 1); cairo_paint(cr) }
        StructureCairo.render(d, style: st, cr: cr, width: w, height: h)
        cairo_surface_flush(surface)
        guard cairo_surface_write_to_png(surface, url.path) == CAIRO_STATUS_SUCCESS else { throw CommandError("could not write \(url.lastPathComponent)") }
    }

    /// Vector PDF, one page the size of the drawing.
    static func writePDF(_ d: StructureDrawing, style: Drawing2DStyle, to url: URL) throws {
        let st = exportStyle(style)
        let (w, h) = exportSize(d, style: st)
        guard let surface = cairo_pdf_surface_create(url.path, w, h), let cr = cairo_create(surface) else {
            throw CommandError("could not create \(url.lastPathComponent)")
        }
        StructureCairo.render(d, style: st, cr: cr, width: w, height: h)
        cairo_show_page(cr)
        let status = cairo_surface_status(surface)
        cairo_destroy(cr)
        cairo_surface_finish(surface)
        cairo_surface_destroy(surface)
        guard status == CAIRO_STATUS_SUCCESS else { throw CommandError("could not write \(url.lastPathComponent)") }
    }

    static func svg(_ d: StructureDrawing, colorByElement: Bool) -> String {
        var o = StructureDrawing.SVGOptions()
        o.colorByElement = colorByElement
        return d.svg(o)
    }

    /// Write by extension: .svg, .png, .pdf, .cdxml (ChemDraw) or .mol (2D molfile).
    static func write(_ d: StructureDrawing, depiction: Depiction, style: Drawing2DStyle, to url: URL, pngScale: Double = 4) throws {
        switch url.pathExtension.lowercased() {
        case "svg": try Data(svg(d, colorByElement: style.colorByElement).utf8).write(to: url)
        case "png": try writePNG(d, style: style, to: url, scale: pngScale)
        case "pdf": try writePDF(d, style: style, to: url)
        case "cdxml": try Data(depiction.cdxml().utf8).write(to: url)
        case "mol": try Data(depiction.molfile2D().utf8).write(to: url)
        default: throw CommandError("2D drawings save as .svg, .png, .pdf, .cdxml (ChemDraw) or .mol (2D molfile)")
        }
    }

    /// Copy a PNG of the drawing (the GTK clipboard offers it as image/png).
    static func copyImage(_ d: StructureDrawing, style: Drawing2DStyle, widget: Ptr) throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-2d-clipboard.png")
        try writePNG(d, style: style, to: tmp)
        Clipboard.setPNG(widget, file: tmp)
    }
}
