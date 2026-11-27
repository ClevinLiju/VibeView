import Foundation
import CGtk
import MolCore
import MolAnalysis

/// Vibrations tab: IR / Raman spectrum (broadened curve + sticks, %T or absorbance, click to pick a mode),
/// amplitude / arrows / stop controls and the normal-mode table. Linux port of VibeViewApp/Results/VibrationsView.swift.
@MainActor final class VibrationsView: ResultsTabContent {
    let root: Ptr
    private let editor: EditorModel
    private let result: CalculationResult
    private var observer: Int?

    enum Kind: Int { case ir, raman }
    private var kind: Kind = .ir
    private let display = SpectrumDisplayStore.vibrational()
    private var scale = 1.0

    private var chart: Ptr!
    private var table: ResRowTable!
    private var tChoice: ResSegmented?
    private var stopButton: Ptr!
    private var ampScale: Ptr!
    private var arrowsCheck: Ptr!
    private var lineShape: LineShapeControls!
    private var syncing = false

    private var hasRaman: Bool { result.normalModes.contains { $0.ramanActivity != nil } }

    init(editor: EditorModel, result: CalculationResult) {
        self.editor = editor
        self.result = result
        let left = Gtk.vbox(6)
        W(left).margin(10).size(320, -1)
        let tableBox = Gtk.vbox(0)
        root = Gtk.paned(false, left, tableBox, position: 560, resizeStart: true, resizeEnd: true)
        Gtk.append(left, controls())
        chart = makeChart()
        Gtk.append(left, chart)
        Gtk.append(left, playbackControls())
        table = makeTable()
        W(table.root).size(280, -1)
        Gtk.append(tableBox, table.root)
        observer = editor.observe([.vibration]) { [weak self] _ in self?.sync() }
        sync()
    }

    func teardown() {
        if let o = observer { editor.removeObserver(o) }
        observer = nil
        editor.activeModeIndex = nil
    }

    private var showsTransmittance: Bool { kind == .ir && display.settings.transmittance }

    // MARK: Controls

    private func controls() -> Ptr {
        let v = Gtk.vbox(4)
        let row = Gtk.hbox(10)
        if hasRaman {
            let k = ResSegmented(["IR", "Raman"], selected: 0) { [weak self] i in
                guard let self else { return }
                self.kind = i == 1 ? .raman : .ir
                if let t = self.tChoice { W(t.root).visible(self.kind == .ir) }
                W(self.chart).queueDraw()
            }
            Gtk.append(row, k.root)
        } else {
            let l = Gtk.label("IR spectrum"); W(l).css("vv-res-bold")
            Gtk.append(row, l)
        }
        let t = ResSegmented(["%T", "Absorbance"], selected: display.settings.transmittance ? 0 : 1) { [weak self] i in
            guard let self else { return }
            self.display.settings.transmittance = i == 0
            W(self.chart).queueDraw()
        }
        W(t.root).tooltip("Transmittance T = 100·10^(−k·I), k chosen so the strongest band reaches 15 %T; or the absorbance-like intensity")
        tChoice = t
        Gtk.append(row, t.root)
        Gtk.append(row, ResL.caption("Scale"))
        let e = Gtk.entry(String(format: "%.3f", scale))
        gtk_editable_set_width_chars(cast(e), 6)
        W(e).css("vv-res-num").tooltip("Frequency scale factor (0.2–2)")
        let commit: () -> Void = { [weak self] in
            guard let self else { return }
            if let v = resParseNumber(Gtk.text(e)), v > 0.2, v < 2 { self.scale = v; W(self.chart).queueDraw() }
            Gtk.setText(e, String(format: "%.3f", self.scale))
        }
        Signal.void(e, "activate", commit)
        Gtk.append(row, e)
        Gtk.append(v, row)
        lineShape = LineShapeControls(profile: display.settings.profile, unit: "cm⁻¹", range: 1...100, format: "%.0f") { [weak self] p in
            guard let self else { return }
            self.display.settings.profile = p
            W(self.chart).queueDraw()
        }
        Gtk.append(v, lineShape.root)
        return v
    }

    private func playbackControls() -> Ptr {
        let row = Gtk.hbox(10)
        Gtk.append(row, ResL.caption("Amplitude"))
        ampScale = Gtk.scale(editor.vibrationAmplitude, 0.1, 2, step: 0.01) { [weak self] v in
            guard let self, !self.syncing else { return }
            self.editor.vibrationAmplitude = v
        }
        W(ampScale).hexpand(false).size(140, -1)
        Gtk.append(row, ampScale)
        arrowsCheck = Gtk.check("Arrows", active: editor.showDisplacementArrows) { [weak self] on in
            guard let self, !self.syncing else { return }
            self.editor.showDisplacementArrows = on
        }
        W(arrowsCheck).css("vv-res-caption")
        Gtk.append(row, arrowsCheck)
        let spacer = Gtk.hbox(0); W(spacer).hexpand()
        Gtk.append(row, spacer)
        stopButton = Gtk.button("Stop", icon: "media-playback-stop-symbolic") { [weak self] in self?.editor.activeModeIndex = nil }
        Gtk.append(row, stopButton)
        return row
    }

    // MARK: Spectrum

    private func sticks() -> [SpecStick] {
        result.normalModes.enumerated().compactMap { i, m in
            let h = kind == .ir ? m.irIntensity : (m.ramanActivity ?? 0)
            guard h > 0 else { return nil }
            return SpecStick(x: abs(m.frequency) * scale, height: h, index: i)
        }
    }

    private struct Prepared { var sticks: [SpecStick]; var curve: [SpecPoint]; var base: Double; var tips: [Double]; var yMax: Double }

    private func prepare() -> Prepared {
        let s = sticks()
        let raw = SpectrumMath.broaden(s, profile: display.settings.profile, from: 0, to: 4000)
        let maxY = max(raw.map(\.y).max() ?? 0, s.map(\.height).max() ?? 0, 1e-9)
        if showsTransmittance {
            let t = TransmittanceScale(maxIntensity: maxY, minimumPercent: 15)
            return Prepared(sticks: s, curve: raw.map { SpecPoint(x: $0.x, y: t.percent($0.y)) }, base: 100,
                            tips: s.map { t.percent($0.height) }, yMax: 105)
        }
        return Prepared(sticks: s, curve: raw, base: 0, tips: s.map(\.height), yMax: maxY * 1.08)
    }

    private func frame(_ w: Double, _ h: Double, _ p: Prepared) -> ChartFrame {
        ChartFrame(width: w, height: h, xLo: 4000, xHi: 0, yLo: 0, yHi: p.yMax)
    }

    private func makeChart() -> Ptr {
        var area: Ptr!
        area = Gtk.drawingArea { [weak self] cr, w, h in
            guard let self else { return }
            self.draw(ChartCanvas(cr: cr), Double(w), Double(h), widget: area)
        }
        W(area).vexpand().hexpand().size(-1, 120)
        ResInput.onClick(area) { [weak self] _, x, y in
            guard let self else { return }
            let p = self.prepare()
            let f = self.frame(Double(W(area).width), Double(W(area).height), p)
            guard f.contains(x, y), let hit = SpectrumMath.nearest(p.sticks, to: f.x.value(x)) else { return }
            self.editor.activeModeIndex = hit.index
        }
        return area
    }

    private func draw(_ c: ChartCanvas, _ w: Double, _ h: Double, widget: Ptr) {
        let fg = ChartColors.foreground(widget), accent = ChartColors.accent(widget)
        let p = prepare()
        let f = frame(w, h, p)
        let yLabel = showsTransmittance ? "Transmittance (%)" : (kind == .ir ? "IR intensity (km/mol)" : "Raman activity (Å⁴/amu)")
        f.drawAxes(c, fg: fg, xLabel: "Wavenumber (cm⁻¹)", yLabel: yLabel, xStep: 500)
        c.save()
        c.clip(f.plotX, f.plotY, f.plotW, f.plotH)
        let active = editor.activeModeIndex
        for (k, st) in p.sticks.enumerated() where st.index != active {
            c.color(fg.alpha(0.45)); c.width(1.2)
            c.line(f.x.map(st.x), f.y.map(p.base), f.x.map(st.x), f.y.map(p.tips[k]))
        }
        if !p.curve.isEmpty {
            c.color(accent); c.width(1.3)
            c.polyline(p.curve.map { (f.x.map($0.x), f.y.map($0.y)) })
        }
        if let k = p.sticks.firstIndex(where: { $0.index == active }) {
            let st = p.sticks[k]
            c.color(ChartColors.orange); c.width(3)
            c.line(f.x.map(st.x), f.y.map(p.base), f.x.map(st.x), f.y.map(p.tips[k]))
        }
        c.restore()
    }

    // MARK: Table

    private static let cols: [(String, Int32, Float)] = [("#", 28, 1), ("ν (cm⁻¹)", 74, 1), ("Sym.", 50, 0), ("IR", 60, 1), ("Raman", 60, 1)]

    private func makeTable() -> ResRowTable {
        let t = ResRowTable(columns: Self.cols)
        for (i, m) in result.normalModes.enumerated() {
            let f = m.frequency < 0 ? String(format: "%.1fi", -m.frequency) : String(format: "%.1f", m.frequency)
            let c = Self.cols
            t.add([ResL.cell("\(i + 1)", width: c[0].1, xalign: 1),
                   ResL.cell(f, width: c[1].1, xalign: 1, classes: m.frequency < 0 ? ["vv-res-red"] : []),
                   ResL.cell(m.symmetry ?? "–", width: c[2].1, classes: ["vv-res-dim"]),
                   ResL.cell(String(format: "%.2f", m.irIntensity), width: c[3].1, xalign: 1),
                   ResL.cell(m.ramanActivity.map { String(format: "%.2f", $0) } ?? "–", width: c[4].1, xalign: 1)])
        }
        t.onSelect = { [weak self] i in self?.editor.activeModeIndex = i }
        return t
    }

    private func sync() {
        syncing = true
        table.select(editor.activeModeIndex)
        Gtk.setScale(ampScale, editor.vibrationAmplitude)
        Gtk.setCheck(arrowsCheck, editor.showDisplacementArrows)
        syncing = false
        W(stopButton).sensitive(editor.activeModeIndex != nil)
        W(chart).queueDraw()
    }
}
