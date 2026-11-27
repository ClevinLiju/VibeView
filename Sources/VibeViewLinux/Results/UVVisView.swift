import Foundation
import CGtk
import MolCore
import MolAnalysis

/// UV-Vis tab: absorption spectrum broadened in energy on a wavelength axis, and the excited-state table.
/// Linux port of VibeViewApp/Results/UVVisView.swift.
@MainActor final class UVVisView: ResultsTabContent {
    let root: Ptr
    private let result: CalculationResult
    private let display = SpectrumDisplayStore.electronic()   // widths in eV
    private var selected: Int? { didSet { if selected != oldValue { table.select(selected); W(chart).queueDraw() } } }
    private var chart: Ptr!
    private var table: ResRowTable!
    private var lineShape: LineShapeControls!

    init(result: CalculationResult) {
        self.result = result
        let left = Gtk.vbox(6)
        W(left).margin(10).size(320, -1)
        let head = Gtk.hbox(8)
        let title = Gtk.label("Absorption"); W(title).css("vv-res-bold")
        let note = ResL.caption("Broadened in energy; peak height = f", xalign: 1)
        W(note).hexpand()
        Gtk.append(head, title)
        Gtk.append(head, note)
        Gtk.append(left, head)
        let tableBox = Gtk.vbox(0)
        root = Gtk.paned(false, left, tableBox, position: 600, resizeStart: true, resizeEnd: true)
        lineShape = LineShapeControls(profile: display.settings.profile, unit: "eV", range: 0.02...1.0, format: "%.2f") { [weak self] p in
            guard let self else { return }
            self.display.settings.profile = p
            W(self.chart).queueDraw()
        }
        Gtk.append(left, lineShape.root)
        chart = makeChart()
        Gtk.append(left, chart)

        let cols: [(String, Int32, Float)] = [("State", 44, 0), ("eV", 60, 1), ("nm", 60, 1), ("f", 66, 1)]
        table = ResRowTable(columns: cols)
        for (i, s) in result.excitedStates.enumerated() {
            table.add([ResL.cell("S\(i + 1)", width: cols[0].1),
                       ResL.cell(String(format: "%.3f", s.energyEV), width: cols[1].1, xalign: 1),
                       ResL.cell(String(format: "%.1f", s.wavelengthNM), width: cols[2].1, xalign: 1),
                       ResL.cell(String(format: "%.4f", s.oscillatorStrength), width: cols[3].1, xalign: 1)])
        }
        table.onSelect = { [weak self] i in self?.selected = i }
        W(table.root).size(240, -1)
        Gtk.append(tableBox, table.root)
    }

    func teardown() {}

    private func sticks() -> [SpecStick] {
        result.excitedStates.enumerated().map { SpecStick(x: $0.element.wavelengthNM, height: $0.element.oscillatorStrength, index: $0.offset) }
    }

    private struct Prepared { var sticks: [SpecStick]; var curve: [SpecPoint]; var lo: Double; var hi: Double; var maxY: Double }

    private func prepare() -> Prepared {
        let s = sticks()
        let nms = s.map(\.x).filter { $0 > 0 }
        let lo = max(100, (nms.min() ?? 200) - 60)
        let hi = min(1500, (nms.max() ?? 600) + 120)
        let curve = SpectrumMath.broadenInEV(
            energiesEV: result.excitedStates.map { (e: $0.energyEV, h: $0.oscillatorStrength) },
            profile: display.settings.profile, fromNM: lo, toNM: hi)
        let maxY = max(curve.map(\.y).max() ?? 0, s.map(\.height).max() ?? 0, 1e-6)
        return Prepared(sticks: s, curve: curve, lo: lo, hi: max(hi, lo + 1), maxY: maxY)
    }

    private func frame(_ w: Double, _ h: Double, _ p: Prepared) -> ChartFrame {
        ChartFrame(width: w, height: h, xLo: p.lo, xHi: p.hi, yLo: 0, yHi: p.maxY * 1.1)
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
            guard f.contains(x, y) else { return }
            self.selected = SpectrumMath.nearest(p.sticks, to: f.x.value(x))?.index
        }
        return area
    }

    private func draw(_ c: ChartCanvas, _ w: Double, _ h: Double, widget: Ptr) {
        let fg = ChartColors.foreground(widget), accent = ChartColors.accent(widget)
        let p = prepare()
        let f = frame(w, h, p)
        f.drawAxes(c, fg: fg, xLabel: "Wavelength (nm)", yLabel: "Oscillator strength")
        c.save()
        c.clip(f.plotX, f.plotY, f.plotW, f.plotH)
        for st in p.sticks where st.index != selected {
            c.color(fg.alpha(0.45)); c.width(1.2)
            c.line(f.x.map(st.x), f.y.map(0), f.x.map(st.x), f.y.map(st.height))
        }
        if !p.curve.isEmpty {
            c.color(accent); c.width(1.3)
            c.polyline(p.curve.map { (f.x.map($0.x), f.y.map($0.y)) })
        }
        if let st = p.sticks.first(where: { $0.index == selected }) {
            c.color(ChartColors.orange); c.width(3)
            c.line(f.x.map(st.x), f.y.map(0), f.x.map(st.x), f.y.map(st.height))
        }
        c.restore()
    }
}
