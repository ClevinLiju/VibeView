import Foundation
import CGtk
import CCairo
import MolCore
import MolAnalysis

/// Density of states of the orbital energies (Orbitals tab ▸ DOS): broadened levels in eV, occupied part shaded
/// apart from the virtual part, HOMO / LUMO markers, α up and β down for unrestricted results, a rug of the levels.
/// Wheel zooms around the pointer, dragging pans, double-click goes back to the default window. CSV export.
@MainActor final class DensityOfStatesWidget {
    let root: Ptr
    private var area: Ptr!
    private let orbitals: [OrbitalInfo]
    private let exportName: () -> (folder: URL?, base: String)
    private var fwhmScale: Ptr!, fwhmLabel: Ptr!
    private var shapePicker: ResSegmented!

    static let fwhmKey = "vibeview.dos.fwhm", shapeKey = "vibeview.dos.shape"
    private(set) var fwhm: Double = { let v = UserDefaults.standard.double(forKey: DensityOfStatesWidget.fwhmKey); return v > 0 ? v : 0.3 }()
    private(set) var shape: LineShape = LineShape(rawValue: UserDefaults.standard.string(forKey: DensityOfStatesWidget.shapeKey) ?? "") ?? .gaussian

    private var window: ClosedRange<Double>?
    private var home: ClosedRange<Double>?
    private var full: ClosedRange<Double>?
    private var mouseX: Double?
    private var drag: (x0: Double, w0: ClosedRange<Double>)?
    private var cache: (key: String, channels: [DensityOfStates.Channel])?

    init(orbitals: [OrbitalInfo], exportName: @escaping () -> (folder: URL?, base: String)) {
        self.orbitals = orbitals
        self.exportName = exportName
        root = Gtk.vbox(4)
        let head = Gtk.hbox(6)
        let t = Gtk.label("Density of states"); W(t).css("vv-res-header")
        Gtk.append(head, t)
        let sp = Gtk.hbox(0); W(sp).hexpand()
        Gtk.append(head, sp)
        shapePicker = ResSegmented(["Gaussian", "Lorentzian"], selected: shape == .lorentzian ? 1 : 0) { [weak self] i in
            guard let self else { return }
            self.shape = i == 1 ? .lorentzian : .gaussian
            UserDefaults.standard.set(self.shape.rawValue, forKey: Self.shapeKey)
            self.redraw()
        }
        for b in shapePicker.buttons { W(b).css("vv-res-caption") }
        Gtk.append(head, shapePicker.root)
        Gtk.append(head, ResL.caption("FWHM"))
        fwhmScale = Gtk.scale(Self.fwhmToSlider(fwhm), 0, 1, step: 0.01) { [weak self] v in
            guard let self else { return }
            self.fwhm = Self.sliderToFWHM(v)
            UserDefaults.standard.set(self.fwhm, forKey: Self.fwhmKey)
            self.syncLabel()
            self.redraw()
        }
        W(fwhmScale).size(110, -1).tooltip("Broadening of each level (full width at half maximum)")
        Gtk.append(head, fwhmScale)
        fwhmLabel = ResL.caption("", dim: false, xalign: 1)
        W(fwhmLabel).size(56, -1).css("vv-res-num")
        Gtk.append(head, fwhmLabel)
        let csv = Gtk.button("CSV…", flat: true) { [weak self] in self?.exportCSV() }
        W(csv).css("vv-res-caption").tooltip("Export the density of states (total, occupied, virtual per spin) as CSV")
        Gtk.append(head, csv)
        Gtk.append(root, head)

        var a: Ptr!
        a = Gtk.drawingArea { [weak self] cr, w, h in
            guard let self else { return }
            self.draw(ChartCanvas(cr: cr), Double(w), Double(h), widget: a)
        }
        area = a
        W(a).vexpand().hexpand()
        Gtk.append(root, a)
        let ev = orbitals.map { $0.energy * PhysConst.hartreeToEV }
        if let lo = ev.min(), let hi = ev.max() { full = lo...hi }
        resetView()
        installInput(a)
        syncLabel()
    }

    // FWHM slider: 0.05 … 2 eV on a log scale.
    static func fwhmToSlider(_ v: Double) -> Double { log(max(0.05, min(2, v)) / 0.05) / log(40) }
    static func sliderToFWHM(_ t: Double) -> Double { ((0.05 * pow(40, t)) * 100).rounded() / 100 }

    private func syncLabel() { Gtk.setLabel(fwhmLabel, String(format: "%.2f eV", fwhm)) }
    private func redraw() { W(area).queueDraw() }

    /// Spin channels shown (unrestricted: α and β).
    private var unrestricted: Bool { orbitals.contains { $0.spin == .beta } }
    private var frontier: (homo: Double?, lumo: Double?) {
        (orbitals.filter(\.occupied).map(\.energy).max().map { $0 * PhysConst.hartreeToEV },
         orbitals.filter { !$0.occupied }.map(\.energy).min().map { $0 * PhysConst.hartreeToEV })
    }

    /// Default window: from 20 eV below the HOMO to 10 eV above the LUMO (within the levels).
    func resetView() {
        guard let f = full else { window = nil; redraw(); return }
        let (h, l) = frontier
        let pad = max(1, 3 * fwhm)
        var lo = f.lowerBound - pad, hi = f.upperBound + pad
        if let h { lo = max(lo, h - 20) }
        if let l { hi = min(hi, l + 10) } else if let h { hi = min(hi, h + 10) }
        if hi - lo < 2 { lo -= 1; hi += 1 }
        home = lo...hi
        window = home
        redraw()
    }

    private func clamp(_ w: ClosedRange<Double>) -> ClosedRange<Double> {
        guard let f = full else { return w }
        let a0 = f.lowerBound - 10, b0 = f.upperBound + 10
        let span = max(0.5, min(b0 - a0, w.upperBound - w.lowerBound))
        var a = (w.lowerBound + w.upperBound) / 2 - span / 2, b = a + span
        if a < a0 { b += a0 - a; a = a0 }
        if b > b0 { a -= b - b0; b = b0 }
        return a...b
    }

    private func channels(_ win: ClosedRange<Double>, points: Int) -> [DensityOfStates.Channel] {
        let key = "\(win.lowerBound)|\(win.upperBound)|\(fwhm)|\(shape.rawValue)|\(points)"
        if let c = cache, c.key == key { return c.channels }
        let ch = DensityOfStates.channels(orbitals, fwhmEV: fwhm, shape: shape, rangeEV: win, pointCount: points)
        cache = (key, ch)
        return ch
    }

    // MARK: Input

    private func frame(_ w: Double, _ h: Double, _ win: ClosedRange<Double>, yLo: Double, yHi: Double) -> ChartFrame {
        ChartFrame(width: w, height: h, xLo: win.lowerBound, xHi: win.upperBound, yLo: yLo, yHi: yHi)
    }

    private func xToE(_ x: Double) -> Double? {
        guard let win = window else { return nil }
        let f = frame(Double(W(area).width), Double(W(area).height), win, yLo: 0, yHi: 1)
        return f.x.value(x)
    }

    private func installInput(_ a: Ptr) {
        ResInput.onDrag(a, begin: { [weak self] x, _ in
            guard let self, let w = self.window else { return }
            self.drag = (x, w)
        }, update: { [weak self] dx, _ in
            guard let self, let d = self.drag else { return }
            let f = self.frame(Double(W(a).width), Double(W(a).height), d.w0, yLo: 0, yHi: 1)
            let de = -dx / max(1, f.plotW) * (d.w0.upperBound - d.w0.lowerBound)
            self.window = self.clamp((d.w0.lowerBound + de)...(d.w0.upperBound + de))
            self.redraw()
        }, end: { [weak self] in self?.drag = nil })
        ResInput.onClick(a) { [weak self] n, _, _ in if n == 2 { self?.resetView() } }
        ResInput.onScroll(a) { [weak self] _, dy in
            guard let self, let base = self.window else { return false }
            let f = exp(max(-0.5, min(0.5, dy * 0.15)))
            let at = min(max(self.mouseX.flatMap { self.xToE($0) } ?? (base.lowerBound + base.upperBound) / 2, base.lowerBound), base.upperBound)
            self.window = self.clamp((at - (at - base.lowerBound) * f)...(at + (base.upperBound - at) * f))
            self.redraw()
            return true
        }
        ResInput.onMotion(a, { [weak self] x, _ in self?.mouseX = x; self?.redraw() }, leave: { [weak self] in self?.mouseX = nil; self?.redraw() })
    }

    // MARK: Export

    private func exportCSV() {
        guard let f = full else { return }
        let lo = f.lowerBound - 5 * fwhm, hi = f.upperBound + 5 * fwhm
        let n = max(200, min(40_000, Int((hi - lo) / (fwhm / 10)) + 1))
        let text = DensityOfStates.csv(DensityOfStates.channels(orbitals, fwhmEV: fwhm, shape: shape, rangeEV: lo...hi, pointCount: n))
        let (folder, base) = exportName()
        let win = gtk_widget_get_root(cast(root)).map { Ptr($0) }
        Dialogs.save(window: win, title: "Export Density of States", folder: folder, name: base + "-dos.csv") { url in
            guard var url else { return }
            if url.pathExtension.isEmpty { url.appendPathExtension("csv") }
            do { try text.write(to: url, atomically: true, encoding: .utf8) }
            catch { Dialogs.alert(window: win, "Could not export the density of states", detail: error.localizedDescription) }
        }
    }

    // MARK: Drawing

    private func draw(_ c: ChartCanvas, _ w: Double, _ h: Double, widget: Ptr) {
        let fg = ChartColors.foreground(widget), accent = ChartColors.accent(widget)
        let dark = ChartColors.isDark(widget)
        let virt = dark ? ChartRGB(r: 0.98, g: 0.45, b: 0.42) : ChartRGB(r: 0.80, g: 0.20, b: 0.18)
        guard let win = window, !orbitals.isEmpty else {
            c.font(12); c.color(fg.alpha(0.5)); c.text("No orbital energies", w / 2, h / 2, ax: 0.5); return
        }
        let probe = frame(w, h, win, yLo: 0, yHi: 1)
        let ch = channels(win, points: max(200, min(4000, Int(probe.plotW * 1.5))))
        let mirrored = unrestricted && ch.count == 2
        let peak = max(1e-6, ch.flatMap { $0.total.points.map(\.y) }.max() ?? 1)
        let yHi = peak * 1.12, yLo = mirrored ? -yHi : 0
        let f = frame(w, h, win, yLo: yLo, yHi: yHi)
        f.drawAxes(c, fg: fg, xLabel: "Energy (eV)", yLabel: "DOS (states/eV)")
        c.save(); c.clip(f.plotX, f.plotY, f.plotW, f.plotH)
        let y0 = f.y.map(0)
        if mirrored { c.color(fg.alpha(0.35)); c.width(1); c.line(f.plotX, y0, f.plotX + f.plotW, y0) }
        for (k, chan) in ch.enumerated() {
            let sgn: Double = mirrored && k == 1 ? -1 : 1
            let tot = chan.total.points, occ = chan.occupied.points
            func fill(_ upper: (Int) -> Double, _ lower: (Int) -> Double, _ col: ChartRGB) {
                guard !tot.isEmpty else { return }
                cairo_move_to(c.cr, f.x.map(tot[0].x), f.y.map(sgn * lower(0)))
                for i in tot.indices { cairo_line_to(c.cr, f.x.map(tot[i].x), f.y.map(sgn * upper(i))) }
                for i in tot.indices.reversed() { cairo_line_to(c.cr, f.x.map(tot[i].x), f.y.map(sgn * lower(i))) }
                cairo_close_path(c.cr)
                c.color(col); cairo_fill(c.cr)
            }
            let occY: (Int) -> Double = { occ.indices.contains($0) ? occ[$0].y : 0 }
            fill(occY, { _ in 0 }, accent.alpha(0.35))                       // occupied
            fill({ tot[$0].y }, occY, virt.alpha(0.22))                        // virtual, stacked on top
            c.color(fg.alpha(0.85)); c.width(1.4)
            c.polyline(tot.map { (f.x.map($0.x), f.y.map(sgn * $0.y)) })
            // rug: one tick per level, at the baseline
            c.width(1)
            for o in orbitals where unrestricted ? ((o.spin == .beta) == (chan.spin == .beta)) : true {
                let e = o.energy * PhysConst.hartreeToEV
                guard win.contains(e) else { continue }
                let x = f.x.map(e).rounded(.down) + 0.5
                c.color((o.occupied ? accent : virt).alpha(0.9))
                if mirrored { c.line(x, y0, x, y0 - sgn * 6) } else { c.line(x, f.plotY + f.plotH, x, f.plotY + f.plotH - 6) }
            }
            if mirrored {
                c.font(11, bold: true); c.color(fg.alpha(0.6))
                c.text(k == 0 ? "α" : "β", f.plotX + 8, k == 0 ? f.plotY + 10 : f.plotY + f.plotH - 10, ax: 0, ay: 0.5)
            }
        }
        // HOMO / LUMO markers
        let (homo, lumo) = frontier
        c.font(10, bold: true)
        for (e, name, col) in [(homo, "HOMO", accent), (lumo, "LUMO", virt)] {
            guard let e, win.contains(e) else { continue }
            let x = f.x.map(e).rounded(.down) + 0.5
            c.color(col.alpha(0.9)); c.width(1); c.dash([4, 3])
            c.line(x, f.plotY, x, f.plotY + f.plotH); c.dash([])
            let right = name == "LUMO"
            c.text(name, right ? x + 4 : x - 4, f.plotY + 10, ax: right ? 0 : 1, ay: 0.5)
            c.font(9.5); c.color(fg.alpha(0.6))
            c.text(String(format: "%.2f", e), right ? x + 4 : x - 4, f.plotY + 23, ax: right ? 0 : 1, ay: 0.5)
            c.font(10, bold: true)
        }
        // pointer readout
        if let mx = mouseX, drag == nil, mx >= f.plotX, mx <= f.plotX + f.plotW {
            let e = f.x.value(mx)
            c.color(fg.alpha(0.3)); c.width(1); c.line(mx.rounded(.down) + 0.5, f.plotY, mx.rounded(.down) + 0.5, f.plotY + f.plotH)
            var parts = [String(format: "%.2f eV", e)]
            for chan in ch {
                let pts = chan.total.points
                guard pts.count > 1 else { continue }
                let i = max(0, min(pts.count - 1, Int(((e - pts[0].x) / (pts[1].x - pts[0].x)).rounded())))
                let tag = chan.spin == .alpha ? "α " : chan.spin == .beta ? "β " : ""
                parts.append(tag + String(format: "%.3g", pts[i].y))
            }
            let txt = parts.joined(separator: "   ")
            c.font(10.5)
            let tw = c.textWidth(txt)
            let bx = min(max(f.plotX + 4, mx + 8), f.plotX + f.plotW - tw - 10)
            c.color(dark ? ChartRGB(r: 0.16, g: 0.16, b: 0.18, a: 0.9) : ChartRGB(r: 1, g: 1, b: 1, a: 0.9))
            c.rect(bx - 4, f.plotY + f.plotH - 24, tw + 8, 18)
            c.color(fg.alpha(0.85)); c.text(txt, bx, f.plotY + f.plotH - 15, ax: 0, ay: 0.5)
        }
        c.restore()
        // legend (top left; HOMO / LUMO labels sit at the top of their markers)
        c.font(10)
        var lx = f.plotX + (mirrored ? 26 : 8)
        for (name, col) in [("occupied", accent.alpha(0.6)), ("virtual", virt.alpha(0.5))] {
            c.color(col); c.rect(lx, f.plotY + 5, 10, 10)
            lx += 14
            c.color(fg.alpha(0.7)); c.text(name, lx, f.plotY + 10, ax: 0, ay: 0.5)
            lx += c.textWidth(name) + 10
        }
    }
}
