import SwiftUI
import AppKit
import MolCore

/// Copy and save 2D drawings (SVG from MolCore; PDF and PNG rendered from the same canvas). Exports are black
/// on white with ACS-like proportions (bond 30 pt on screen, 14.4 pt-equivalent at print scale).
@MainActor
enum DrawingExport {
    /// Points per bond in exported images.
    static let exportBondLength: CGFloat = 30

    static func exportStyle(_ s: DrawingStyle) -> DrawingStyle {
        var e = s
        e.foreground = .black
        e.maxBondLength = exportBondLength
        e.padding = 12
        return e
    }

    static func exportSize(_ d: StructureDrawing, style: DrawingStyle) -> CGSize {
        CGSize(width: CGFloat(max(d.size.x, 0.5)) * style.maxBondLength + 2 * style.padding,
               height: CGFloat(max(d.size.y, 0.5)) * style.maxBondLength + 2 * style.padding)
    }

    private static func renderer(_ d: StructureDrawing, style: DrawingStyle, scale: CGFloat, background: Bool) -> ImageRenderer<some View> {
        let st = exportStyle(style)
        let size = exportSize(d, style: st)
        let view = StructureCanvas(drawing: d, style: st)
            .frame(width: size.width, height: size.height)
            .background(background ? Color.white : Color.clear)
            .environment(\.colorScheme, .light)
        let r = ImageRenderer(content: view)
        r.scale = scale
        return r
    }

    static func pngData(_ d: StructureDrawing, style: DrawingStyle, scale: CGFloat = 4, background: Bool = true) -> Data? {
        guard let cg = renderer(d, style: style, scale: scale, background: background).cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    static func pdfData(_ d: StructureDrawing, style: DrawingStyle) -> Data? {
        let r = renderer(d, style: style, scale: 1, background: false)
        let data = NSMutableData()
        r.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil)
            draw(ctx)
            ctx.endPDFPage()
            ctx.closePDF()
        }
        return data.length > 0 ? data as Data : nil
    }

    static func svg(_ d: StructureDrawing, colorByElement: Bool) -> String {
        var o = StructureDrawing.SVGOptions()
        o.colorByElement = colorByElement
        return d.svg(o)
    }

    static func copyImage(_ d: StructureDrawing, style: DrawingStyle) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let pdf = pdfData(d, style: style) { pb.setData(pdf, forType: .pdf) }
        if let png = pngData(d, style: style) { pb.setData(png, forType: .png) }
        pb.setString(svg(d, colorByElement: style.colorByElement), forType: NSPasteboard.PasteboardType("public.svg-image"))
    }

    static func copyText(_ s: String, kinds: [NSPasteboard.PasteboardType] = []) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
        for k in kinds { pb.setString(s, forType: k) }
    }

    static func copySVG(_ d: StructureDrawing, colorByElement: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let s = svg(d, colorByElement: colorByElement)
        pb.setString(s, forType: .string)
        pb.setString(s, forType: NSPasteboard.PasteboardType("public.svg-image"))
    }

    /// Write by extension: .svg, .png or .pdf.
    static func write(_ d: StructureDrawing, depiction: Depiction, style: DrawingStyle, to url: URL, pngScale: CGFloat = 4) throws {
        let data: Data?
        switch url.pathExtension.lowercased() {
        case "svg": data = Data(svg(d, colorByElement: style.colorByElement).utf8)
        case "png": data = pngData(d, style: style, scale: pngScale)
        case "pdf": data = pdfData(d, style: style)
        case "cdxml": data = Data(depiction.cdxml(subscriptDigits: d.options.subscriptDigits).utf8)
        case "mol": data = Data(depiction.molfile2D().utf8)
        default: throw CommandFailure("2D drawings save as .svg, .png, .pdf, .cdxml (ChemDraw) or .mol (2D molfile)")
        }
        guard let data else { throw CommandFailure("the drawing could not be rendered") }
        try data.write(to: url)
    }

    static func openInNewWindow(_ m: Molecule) {
        do {
            // A folder per window: isomers share a formula, and opening a file that's already open only brings its
            // window forward instead of showing the new structure.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VibeView-SMILES", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safe = String(m.formula.prefix(40)).replacingOccurrences(of: "/", with: "-")
            let url = dir.appendingPathComponent("\(safe.isEmpty ? "smiles" : safe).mol")
            try IOBridge.write(m, ext: "mol").write(to: url)
            DocumentOpener.open(url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
