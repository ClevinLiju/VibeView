import Foundation
import CGtk
import CCairo
import MolCore
import MolAnalysis

/// Orbitals tab ▸ Densities: Total / ESP-mapped / Spin density surfaces from the wavefunction, Clear Surfaces,
/// the density isovalue, an ESP colour legend while the ESP surface is shown, and the opacity of all surfaces.
/// The computation lives in DensitySurfaceController.swift (EditorModel extension).
@MainActor final class DensitySurfaceSection {
    let root: Ptr
    private let editor: EditorModel
    private var totalButton: Ptr!, espButton: Ptr!, spinButton: Ptr!, clearButton: Ptr!
    private var isoScale: Ptr!, isoLabel: Ptr!
    private var opacityScale: Ptr!, opacityLabel: Ptr!
    private var legendBox: Ptr!, legend: Ptr!
    private var unitPicker: ResSegmented!
    private var status: Ptr!, spinner: Ptr!
    private var syncing = false
    private var isoWork: DispatchWorkItem?

    static let unitKey = "vibeview.esp.kcal"
    private var kcal = UserDefaults.standard.bool(forKey: DensitySurfaceSection.unitKey)
    static let hartreeToKcal = 627.5095

    // Density isovalue slider: 0.0002 … 0.05 e/Bohr³ on a log scale.
    static func isoToSlider(_ v: Double) -> Double { log(max(0.0002, min(0.05, v)) / 0.0002) / log(250) }
    static func sliderToIso(_ t: Double) -> Double {
        let v = 0.0002 * pow(250, t)
        let p = pow(10, floor(log10(v)) - 1)   // two significant digits
        return (v / p).rounded() * p
    }

    init(editor: EditorModel) {
        self.editor = editor
        root = Gtk.vbox(6)
        W(root).margins(top: 6)
        Gtk.append(root, Gtk.separator())
        let title = Gtk.label("Densities"); W(title).css("vv-res-bold")
        W(title).tooltip("Surfaces computed from the wavefunction (all occupied orbitals)")
        Gtk.append(root, title)

        let row1 = Gtk.hbox(6)
        totalButton = Gtk.button("Total Density") { [weak self] in self?.editor.showDensitySurface(.total) }
        W(totalButton).tooltip("Electron density isosurface")
        espButton = Gtk.button("ESP-Mapped Density") { [weak self] in self?.editor.showDensitySurface(.esp) }
        W(espButton).tooltip("Electron density isosurface coloured by the electrostatic potential (red negative, blue positive)")
        for b in [totalButton!, espButton!] { W(b).hexpand(); Gtk.append(row1, b) }
        Gtk.append(root, row1)
        let row2 = Gtk.hbox(6)
        spinButton = Gtk.button("Spin Density") { [weak self] in self?.editor.showDensitySurface(.spin) }
        W(spinButton).tooltip("α − β density: blue where α electrons are in excess, orange where β are")
        clearButton = Gtk.button("Clear Surfaces") { [weak self] in self?.editor.clearAllSurfaces() }
        W(clearButton).tooltip("Remove density and orbital surfaces from the 3-D view")
        for b in [spinButton!, clearButton!] { W(b).hexpand(); Gtk.append(row2, b) }
        Gtk.append(root, row2)

        let iso = Gtk.hbox(6)
        W(iso).tooltip("Density isovalue (e/Bohr³): smaller values give larger surfaces (0.002 is common, 0.0004 ≈ van der Waals)")
        let il = ResL.caption("Isovalue"); W(il).size(52, -1)
        Gtk.append(iso, il)
        isoScale = Gtk.scale(Self.isoToSlider(editor.densityIsovalue), 0, 1, step: 0.01) { [weak self] v in
            guard let self, !self.syncing else { return }
            self.editor.densityIsovalue = Self.sliderToIso(v)
            self.scheduleRecompute()
        }
        W(isoScale).hexpand()
        Gtk.append(iso, isoScale)
        isoLabel = ResL.caption("", dim: false, xalign: 1)
        W(isoLabel).size(52, -1).css("vv-res-num")
        Gtk.append(iso, isoLabel)
        Gtk.append(root, iso)

        legendBox = Gtk.vbox(2)
        let lh = Gtk.hbox(6)
        let lt = ResL.caption("Electrostatic potential"); W(lt).hexpand()
        Gtk.append(lh, lt)
        unitPicker = ResSegmented(["a.u.", "kcal/mol"], selected: kcal ? 1 : 0) { [weak self] i in
            guard let self else { return }
            self.kcal = i == 1
            UserDefaults.standard.set(self.kcal, forKey: Self.unitKey)
            W(self.legend).queueDraw()
        }
        for b in unitPicker.buttons { W(b).css("vv-res-caption") }
        Gtk.append(lh, unitPicker.root)
        Gtk.append(legendBox, lh)
        var area: Ptr!
        area = Gtk.drawingArea { [weak self] cr, w, h in
            guard let self else { return }
            self.drawLegend(ChartCanvas(cr: cr), Double(w), Double(h), widget: area)
        }
        legend = area
        W(legend).size(-1, 40).hexpand()
        Gtk.append(legendBox, legend)
        Gtk.append(root, legendBox)

        let op = Gtk.hbox(6)
        W(op).tooltip("Opacity of orbital and density surfaces")
        let ol = ResL.caption("Opacity"); W(ol).size(52, -1)
        Gtk.append(op, ol)
        opacityScale = Gtk.scale(editor.surfaceOpacity, 0.1, 1, step: 0.05) { [weak self] v in
            guard let self, !self.syncing else { return }
            self.editor.surfaceOpacity = (v * 100).rounded() / 100
        }
        W(opacityScale).hexpand()
        Gtk.append(op, opacityScale)
        opacityLabel = ResL.caption("", dim: false, xalign: 1)
        W(opacityLabel).size(52, -1).css("vv-res-num")
        Gtk.append(op, opacityLabel)
        Gtk.append(root, op)

        let st = Gtk.hbox(6)
        spinner = Gtk.spinner()
        Gtk.append(st, spinner)
        status = ResL.caption("")
        gtk_label_set_wrap(cast(status), 1)
        W(status).hexpand()
        Gtk.append(st, status)
        Gtk.append(root, st)
        sync()
    }

    func teardown() { isoWork?.cancel() }

    /// Isovalue changes recompute the shown density once the slider rests.
    private func scheduleRecompute() {
        isoWork?.cancel()
        guard editor.densitySurface != nil || editor.densityPending != nil else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.editor.refreshDensitySurface() } }
        isoWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    func sync() {
        syncing = true
        defer { syncing = false }
        let hasWF = editor.wavefunction != nil
        let why = hasWF ? nil : "Needs the wavefunction: open a .fchk, Molden or .wfn file"
        for b in [totalButton!, espButton!, spinButton!] { W(b).sensitive(hasWF) }
        if let why { for b in [totalButton!, espButton!, spinButton!] { W(b).tooltip(why) } }
        W(spinButton).visible(editor.canShowSpinDensity)
        let shown = editor.densitySurface?.kind, pending = editor.densityPending
        for (b, k) in [(totalButton!, DensitySurface.Kind.total), (espButton!, .esp), (spinButton!, .spin)] {
            W(b).css("suggested-action", (pending ?? shown) == k)
        }
        Gtk.setScale(isoScale, Self.isoToSlider(editor.densityIsovalue))
        Gtk.setLabel(isoLabel, String(format: "%.4g", editor.densityIsovalue))
        Gtk.setScale(opacityScale, editor.surfaceOpacity)
        Gtk.setLabel(opacityLabel, String(format: "%.0f %%", editor.surfaceOpacity * 100))
        W(legendBox).visible(shown == .esp && editor.densitySurface?.espRange != nil && pending == nil)
        W(legend).queueDraw()
        Gtk.setLabel(status, editor.densityStatus)
        W(status).visible(!editor.densityStatus.isEmpty)
        W(spinner).visible(pending != nil)
        Gtk.spin(spinner, pending != nil)
    }

    // MARK: ESP legend

    private func drawLegend(_ c: ChartCanvas, _ w: Double, _ h: Double, widget: Ptr) {
        guard let d = editor.densitySurface, let r = d.espRange else { return }
        let fg = ChartColors.foreground(widget)
        let m = max(abs(r.lowerBound), abs(r.upperBound))
        let x0 = 6.0, x1 = w - 6, y0 = 2.0, bh = 12.0
        // red (negative) → white → blue (positive), as ESPColorMap
        let n = max(2, Int(x1 - x0))
        for i in 0..<n {
            let t = Double(i) / Double(n - 1)
            let col = ESPColorMap.color(-m + 2 * m * t, range: r)
            c.color(ChartRGB(r: Double(col.x), g: Double(col.y), b: Double(col.z)))
            c.rect(x0 + Double(i), y0, 1.5, bh)
        }
        c.color(fg.alpha(0.35)); c.width(1); c.rect(x0 + 0.5, y0 + 0.5, x1 - x0 - 1, bh - 1, fill: false)
        let scale = kcal ? Self.hartreeToKcal : 1
        func fmt(_ v: Double) -> String {
            let x = v * scale
            if abs(x) < 1e-12 { return "0" }
            return kcal ? String(format: "%+.1f", x) : String(format: "%+.3f", x)
        }
        c.font(10); c.color(fg.alpha(0.8))
        c.text(fmt(-m), x0, y0 + bh + 3, ax: 0, ay: 0)
        c.text("0", (x0 + x1) / 2, y0 + bh + 3, ax: 0.5, ay: 0)
        c.text(fmt(m), x1, y0 + bh + 3, ax: 1, ay: 0)
        if let lo = d.espMin, let hi = d.espMax {
            c.font(9.5); c.color(fg.alpha(0.55))
            let unit = kcal ? "kcal/mol" : "a.u."
            let txt = "surface " + fmt(lo) + " … " + fmt(hi) + " " + unit
            c.text(txt.replacingOccurrences(of: "…", with: "to"), (x0 + x1) / 2, y0 + bh + 15, ax: 0.5, ay: 0)
        }
    }
}
