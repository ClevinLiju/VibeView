import SwiftUI
import Charts
import MolCore
import MolAnalysis
import MolIO

struct UVVisView: View {
    @ObservedObject var editor: EditorModel
    let result: CalculationResult

    @StateObject private var display = SpectrumDisplayStore.electronic()   // widths in eV
    @State private var selected: Int?

    private struct Row: Identifiable { var id: Int; var s: ExcitedState }
    private var rows: [Row] { result.excitedStates.enumerated().map { Row(id: $0.offset, s: $0.element) } }
    private var sticks: [SpecStick] {
        result.excitedStates.enumerated().map { SpecStick(x: $0.element.wavelengthNM, height: $0.element.oscillatorStrength, index: $0.offset) }
    }

    var body: some View {
        SplitRow(fixed: .trailing, key: "vibeview.panel.uvvisTable", width: 300, range: 240...520) {
            ViewThatFits(in: .vertical) {
                left(fill: true)
                ScrollView(.vertical) { left(fill: false) }
            }
            .padding(10).frame(minWidth: 320)
            .onAppear { if case .excited(let k, _) = editor.densityView { selected = k } }
            .onChange(of: editor.densityView) { _, v in if case .excited(let k, _) = v, selected != k { selected = k } }
            .onChange(of: selected) { _, k in
                // A picture on show follows the selected state.
                if case .excited(_, let p) = editor.densityView, let k { editor.showDensity(.excited(state: k, kind: p)) }
            }
        } trailing: {
            table
        }
    }

    @ViewBuilder private func left(fill: Bool) -> some View {
            VStack(spacing: 6) {
                HStack {
                    Text("Absorption").font(.headline)
                    Spacer()
                    Text("Broadened in energy; peak height = f").font(.caption).foregroundStyle(.secondary)
                }
                LineShapeControls(profile: $display.settings.profile, unit: "eV", range: 0.02...1.0, format: "%.2f")
                HStack(alignment: .top, spacing: 12) {
                    chart
                    if let k = selected, result.excitedStates.indices.contains(k) {
                        Divider()
                        ExcitedStateControls(editor: editor, result: result, state: k).frame(width: 250)
                    }
                }
            }
            .frame(minHeight: fill ? nil : 0)
    }

    private var table: some View {
            Table(rows, selection: $selected) {
                TableColumn("State") { r in Text("S\(r.id + 1)").monospacedDigit() }.width(40)
                TableColumn("eV") { r in Text(String(format: "%.3f", r.s.energyEV)).monospacedDigit() }.width(min: 44, ideal: 56)
                TableColumn("nm") { r in Text(String(format: "%.1f", r.s.wavelengthNM)).monospacedDigit() }.width(min: 44, ideal: 56)
                TableColumn("f") { r in Text(String(format: "%.4f", r.s.oscillatorStrength)).monospacedDigit() }.width(min: 50, ideal: 64)
            }
    }

    private var range: ClosedRange<Double> {
        let nms = sticks.map(\.x).filter { $0 > 0 }
        let lo = max(100, (nms.min() ?? 200) - 60)
        return lo...max(lo + 1, min(1500, (nms.max() ?? 600) + 120))
    }
    private func axes(_ maxY: Double) -> MeasuredSpectrum.ChartAxes { .init(xUnit: .nanometre, range: range, y: .linear, top: maxY) }

    private var chart: some View {
        let s = sticks
        let lo = range.lowerBound, hi = range.upperBound
        let curve = SpectrumMath.broadenInEV(
            energiesEV: result.excitedStates.map { (e: $0.energyEV, h: $0.oscillatorStrength) },
            profile: display.settings.profile, fromNM: lo, toNM: hi)
        let maxY = max(curve.map(\.y).max() ?? 0, s.map(\.height).max() ?? 0, 1e-6)
        let overlay = editor.measuredSpectra[.uvvis]
        let measured = overlay?.points(axes(maxY)) ?? []
        return VStack(spacing: 6) {
        MeasuredSpectrumBar(editor: editor, kind: .uvvis, axes: axes(maxY))
        Chart {
            ForEach(curve) { p in
                LineMark(x: .value("Wavelength", p.x), y: .value("Intensity", p.y), series: .value("Series", "computed"))
                    .foregroundStyle(Color.accentColor).lineStyle(StrokeStyle(lineWidth: 1.3))
            }
            ForEach(s) { st in
                RuleMark(x: .value("Wavelength", st.x), yStart: .value("", 0), yEnd: .value("", st.height))
                    .foregroundStyle(st.index == selected ? Color.orange : Color.secondary.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: st.index == selected ? 3 : 1.2))
            }
            MeasuredMarks(points: measured, isPeaks: overlay?.spectrum.isPeakList ?? false)
        }
        .chartXScale(domain: lo...hi)
        .chartYScale(domain: 0...(max(maxY, measured.map(\.y).max() ?? 0) * 1.1))
        .chartXAxisLabel("Wavelength (nm)")
        .chartYAxisLabel("Oscillator strength")
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { loc in
                        guard let plot = proxy.plotFrame else { return }
                        let x = loc.x - geo[plot].origin.x
                        if let v: Double = proxy.value(atX: x) { selected = SpectrumMath.nearest(s, to: v)?.index }
                    }
            }
        }
        .frame(minHeight: 120)
        }
    }
}
