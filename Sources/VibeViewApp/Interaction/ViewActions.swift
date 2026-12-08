import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolRender
import MolAnalysis

/// View-related actions shared by the menu bar, toolbar and command palette.
extension EditorModel {
    var renderer: MoleculeRenderer { viewport.renderer }

    func setStyle(_ s: RenderStyle) {
        styleIsAuto = false
        renderOptions.style = s
        // Cartoon only suits proteins, so it isn't remembered as the default for new windows.
        if s != .cartoon { UserDefaults.standard.set(s.rawValue, forKey: ViewKeys.style) }
    }
    /// Style: Auto: cartoon for proteins, the default style for everything else.
    func setAutoStyle() {
        styleIsAuto = true
        applyAutoStyle()
    }

    /// The style Auto picks for the current structure.
    var autoStyle: RenderStyle {
        if molecule.atoms.count >= 60, ProteinAnalysis.looksLikeProtein(molecule) { return .cartoon }
        let d = EditorModel.defaultRenderOptions().style
        return d == .cartoon ? .ballAndStick : d
    }

    func applyAutoStyle() {
        guard styleIsAuto else { return }
        let want = autoStyle
        if renderOptions.style != want { renderOptions.style = want }
    }

    func setLabels(_ l: LabelMode) {
        // Picking another label kind ends display-only labels such as NMR shifts.
        if l != .custom { labelOverrides = nil }
        renderOptions.labelMode = l
    }
    func setMaterial(_ m: MaterialPreset) {
        renderOptions.material = m
        UserDefaults.standard.set(m.rawValue, forKey: ViewKeys.material)
    }
    func toggleHydrogens() { renderOptions.showHydrogens.toggle() }
    func toggleProjection() { renderOptions.projection = renderOptions.projection == .perspective ? .orthographic : .perspective }
    func toggleAmbientOcclusion() {
        renderOptions.ambientOcclusion.toggle()
        UserDefaults.standard.set(renderOptions.ambientOcclusion, forKey: ViewKeys.ambientOcclusion)
    }
    /// Remember the ⋯ Display sliders for new windows.
    func saveLook() { LookSettings(from: renderOptions).store() }
    /// ⋯ Display ▸ Reset look: sizes and effect strengths back to their defaults (switches for AO and fog keep their
    /// own settings).
    func resetLook() {
        LookSettings.default.apply(to: &renderOptions)
        saveLook()
    }
    func toggleDepthCue() {
        renderOptions.depthCueing.toggle()
        UserDefaults.standard.set(renderOptions.depthCueing, forKey: ViewKeys.depthCue)
    }
    func toggleChargeColors() {
        if case .charge = renderOptions.colorScheme { renderOptions.colorScheme = .element } else { renderOptions.colorScheme = .charge(range: nil) }
    }
    func fitView() { renderer.fitToView(animated: true) }
    func standardView(_ v: StandardView) { renderer.camera.setStandardView(v, animated: true) }

    func invertSelection() { selection = Set(molecule.atoms.indices).subtracting(selection) }
    func removeHydrogens() {
        let sel = selection.isEmpty ? nil : selection
        apply("Remove Hydrogens") { BuildOps.removeHydrogens(&$0, atoms: sel) }
        selection = []
    }

    /// Export the current view as a PNG/TIFF (2× the window size, optional transparent background).
    func exportImage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .tiff]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? (molecule.title.isEmpty ? "Molecule" : molecule.title)) + ".png"
        let transparent = NSButton(checkboxWithTitle: "Transparent background", target: nil, action: nil)
        let raytrace = NSButton(checkboxWithTitle: "Ray-traced", target: nil, action: nil)
        raytrace.toolTip = "Exact spheres and cylinders with soft shadows and ambient occlusion. Takes seconds to minutes; progress shows in the status bar. Labels and measurements aren't drawn."
        raytrace.state = UserDefaults.standard.bool(forKey: "vibeview.export.raytrace") ? .on : .off
        let quality = NSPopUpButton()
        for q in RayTraceQuality.allCases { quality.addItem(withTitle: q.title); quality.lastItem?.tag = q.rawValue }
        quality.selectItem(withTag: UserDefaults.standard.object(forKey: "vibeview.export.raytraceSamples") as? Int ?? RayTraceQuality.good.rawValue)
        let size = renderer.view.bounds.size
        let scale = NSPopUpButton()
        for k in [1, 2, 3, 4] { scale.addItem(withTitle: "\(k)× (\(Int(size.width) * k) × \(Int(size.height) * k))"); scale.lastItem?.tag = k }
        scale.selectItem(withTag: 2)
        let row = NSStackView(views: [raytrace, quality])
        row.spacing = 8
        let sizeRow = NSStackView(views: [NSTextField(labelWithString: "Size:"), scale])
        sizeRow.spacing = 8
        let box = NSStackView(views: [sizeRow, transparent, row])
        box.orientation = .vertical; box.alignment = .leading; box.spacing = 8
        box.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        panel.accessoryView = box
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var o = ImageExportOptions()
        let k = Double(max(1, scale.selectedTag()))
        o = ImageExportOptions.pixels(width: max(400, Int(Double(size.width) * k)), height: max(300, Int(Double(size.height) * k)), dpi: 72 * k)
        o.transparentBackground = transparent.state == .on
        o.format = url.pathExtension.lowercased() == "tiff" || url.pathExtension.lowercased() == "tif" ? .tiff : .png
        UserDefaults.standard.set(raytrace.state == .on, forKey: "vibeview.export.raytrace")
        UserDefaults.standard.set(quality.selectedTag(), forKey: "vibeview.export.raytraceSamples")
        if raytrace.state == .on {
            rayTraceExport(to: url, options: o, samples: max(1, quality.selectedTag()))
            return
        }
        do {
            try renderer.exportImage(to: url, options: o)
            statusMessage = "Exported \(url.lastPathComponent)"
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Copy the view to the pasteboard as an image.
    func copyImage() {
        var o = ImageExportOptions()
        let size = renderer.view.bounds.size
        o.widthPoints = Double(size.width); o.heightPoints = Double(size.height); o.dpi = 144
        guard let cg = try? renderer.renderImage(o) else { return }
        let img = NSImage(cgImage: cg, size: size)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([img])
        statusMessage = "Image copied"
    }
}

extension LookSettings {
    static var stored: LookSettings {
        guard let data = UserDefaults.standard.data(forKey: ViewKeys.look),
              let l = try? JSONDecoder().decode(LookSettings.self, from: data) else { return .default }
        return l
    }
    func store() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: ViewKeys.look) }
    }
}
