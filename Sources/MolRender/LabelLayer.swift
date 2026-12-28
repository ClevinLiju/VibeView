import SceneKit
import AppKit
import simd
import MolCore

public enum LabelLayerBuilder {
    /// Label string for one atom (`index` is 0-based; shown 1-based). nil = no label.
    public static func text(for atom: Atom, index: Int, mode: LabelMode) -> String? {
        switch mode {
        case .none: return nil
        case .element: return atom.pseudoLabel ?? ElementPalette.symbol(atom.atomicNumber)
        case .index: return "\(index + 1)"
        case .elementIndex: return "\(atom.pseudoLabel ?? ElementPalette.symbol(atom.atomicNumber))\(index + 1)"
        case .charge: return String(format: "%+.3f", atom.charge)
        case .custom:
            guard let l = atom.label, !l.isEmpty else { return atom.pseudoLabel }
            return l
        }
    }

    public static func build(molecule: Molecule, options: RenderOptions) -> SCNNode {
        let layer = SCNNode(); layer.name = NodeName.labels
        guard options.labelMode != .none else { return layer }
        var planes: [String: SCNPlane] = [:]
        let color = options.theme.foreground
        let h = max(0.05, options.labelSize)
        for (i, a) in molecule.atoms.enumerated() where RenderMetrics.isAtomVisible(i, in: molecule, options: options) {
            guard let s = text(for: a, index: i, mode: options.labelMode) else { continue }
            let r = RenderMetrics.atomRadius(atomicNumber: a.atomicNumber, options: options)
            let n = labelNode(text: s, color: color, background: options.resolvedBackground, height: h, anchorOffset: r * 0.72, planes: &planes)
            n.name = "label:\(i)"
            n.simdPosition = SIMD3<Float>(Float(a.position.x), Float(a.position.y), Float(a.position.z))
            layer.addChildNode(n)
        }
        return layer
    }

    /// Outline that keeps a label readable over atoms and bonds: the background's own colour, so it doesn't show as a
    /// glow around the text, or black/white when the text itself hardly stands out from the background.
    public static func outlineColor(text: RGBA, background: RGBA) -> RGBA {
        func luminance(_ c: RGBA) -> Double {
            func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
        }
        let t = luminance(text), b = luminance(background)
        if (max(t, b) + 0.05) / (min(t, b) + 0.05) >= 2 { return RGBA(background.r, background.g, background.b) }
        return t > 0.18 ? RGBA(0, 0, 0) : RGBA(1, 1, 1)
    }

    /// Billboard node (camera-facing) holding a text plane offset up-right of its origin by `anchorOffset`.
    static func labelNode(text: String, color: RGBA, background: RGBA, height h: Double, anchorOffset: Double,
                          planes: inout [String: SCNPlane]) -> SCNNode {
        let key = "\(text)|\(color.r),\(color.g),\(color.b),\(color.a)|\(h)"
        let plane: SCNPlane
        if let p = planes[key] { plane = p } else {
            let (img, aspect) = LabelImageCache.image(text: text, color: color, outline: outlineColor(text: color, background: background))
            plane = SCNPlane(width: CGFloat(h * aspect), height: CGFloat(h))
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = img
            m.diffuse.mipFilter = .linear   // labels are usually shown smaller than their image
            m.isDoubleSided = true
            m.readsFromDepthBuffer = false
            m.writesToDepthBuffer = false
            plane.firstMaterial = m
            planes[key] = plane
        }
        let holder = SCNNode()
        let bb = SCNBillboardConstraint(); bb.freeAxes = .all
        holder.constraints = [bb]
        let child = SCNNode(geometry: plane)
        child.position = SCNVector3(anchorOffset + Double(plane.width) / 2, anchorOffset + h / 2, 0)
        child.renderingOrder = 100
        holder.addChildNode(child)
        return holder
    }
}

/// Renders text to a transparent image (cached per string + color).
final class LabelImageCache: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (NSImage, Double)] = [:]

    static func image(text: String, color: RGBA, outline: RGBA) -> (NSImage, Double) {
        let key = "\(text)|\(color.r),\(color.g),\(color.b),\(color.a)|\(outline.r),\(outline.g),\(outline.b)"
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key] { return c }
        let size: CGFloat = 96
        // The system font sets large text tightly; labels are shown small, so open the spacing a little.
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .kern: size * 0.02]
        let str = NSAttributedString(string: text, attributes: base.merging([.foregroundColor: color.nsColor]) { $1 })
        // Stroke width in % of the font size, centred on the glyph edge: half of it shows outside the text.
        let edge = NSAttributedString(string: text, attributes: base.merging([
            .strokeColor: outline.withAlpha(0.85).nsColor, .strokeWidth: 12]) { $1 })
        let sz = str.size()
        let pad: CGFloat = 12
        let w = Int(ceil(sz.width + 2 * pad)), hgt = Int(ceil(sz.height + 2 * pad))
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: w, height: hgt, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        ctx.setLineJoin(.round)
        edge.draw(at: NSPoint(x: pad, y: pad))
        str.draw(at: NSPoint(x: pad, y: pad))
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(cgImage: ctx.makeImage()!, size: NSSize(width: w, height: hgt))
        let out = (img, Double(w) / Double(hgt))
        // Measurement labels change with every edit ("1.4321 Å"): bound the cache rather than keep every value drawn.
        if cache.count >= 800 { cache.removeAll(keepingCapacity: true) }
        cache[key] = out
        return out
    }
}
