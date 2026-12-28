import SwiftUI
import MolCore
import MolAnalysis
import MolIO

struct UVVisView: View {
    @ObservedObject var editor: EditorModel
    let result: CalculationResult

    @StateObject private var display = SpectrumDisplayStore.electronic()   // widths in eV
    @State private var selected: Int?
    enum Kind: String, CaseIterable { case uvvis = "UV-Vis", ecd = "ECD" }
    @State private var kind: Kind = .uvvis
    /// Rotatory strengths in the velocity gauge.
    @State private var velocity = false
    @State private var mirror = false
    /// Added to every excitation energy, eV.
    @State private var shift = 0.0
    @State private var window: ClosedRange<Double>?
    @ObservedObject private var averaging = ConformerAveraging.shared

    private struct Row: Identifiable { var id: Int; var s: ExcitedState }
    private var rows: [Row] { SpectrumBuilder.shifted(result.excitedStates, by: shift).enumerated().map { Row(id: $0.offset, s: $0.element) } }
    private var gauges: [Bool] { [false, true].filter { v in result.excitedStates.contains { abs($0.strength(velocity: v) ?? 0) >= 0.01 } } }
    private var usesVelocity: Bool { gauges.contains(velocity) ? velocity : gauges.first ?? false }
    private func has(_ r: CalculationResult) -> Bool {
        kind == .uvvis ? !r.excitedStates.isEmpty : r.excitedStates.contains { $0.strength(velocity: usesVelocity) != nil }
    }

    private func spectrum(_ r: CalculationResult, _ range: ClosedRange<Double>) -> (curve: [SpecPoint], sticks: [PlotStick]) {
        let st = SpectrumBuilder.shifted(r.excitedStates, by: shift), p = display.settings.profile
        if kind == .ecd {
            let s = SpectrumBuilder.ecd(states: st, rotatoryStrengths: st.map { (mirror ? -1 : 1) * ($0.strength(velocity: usesVelocity) ?? 0) }, profile: p,
                                        range: range, pointCount: 1200)
            return (s.points.map { SpecPoint(x: $0.x, y: $0.y) }, s.sticks.map { PlotStick(x: $0.x, height: $0.height, index: $0.sourceIndex, label: $0.label ?? "") })
        }
        return (SpectrumMath.broadenInEV(energiesEV: st.map { (e: $0.energyEV, h: $0.oscillatorStrength) }, profile: p, fromNM: range.lowerBound, toNM: range.upperBound, count: 1200),
                st.enumerated().map { PlotStick(x: $0.element.wavelengthNM, height: $0.element.oscillatorStrength, index: $0.offset, label: "S\($0.offset + 1)") })
    }

    private func plot(_ outcome: ConformerAveraging.Outcome) -> (data: SpectrumPlotData, axes: MeasuredSpectrum.ChartAxes) {
        var results = [result]
        if case .mean(_, let e) = outcome { results = e.compactMap(\.result) }
        let nms = results.flatMap { SpectrumBuilder.shifted($0.excitedStates, by: shift) }.map(\.wavelengthNM).filter { $0 > 0 }
        let lo = max(100, (nms.min() ?? 200) - 60), range = lo...max(lo + 1, min(1500, (nms.max() ?? 600) + 120))
        var d = SpectrumPlotData(xName: "Wavelength (nm)", yName: kind == .ecd ? "Δε (L mol⁻¹ cm⁻¹)" : "Oscillator strength", full: range)
        if case .mean(let m, let editors) = outcome {
            let all = editors.map { (name: $0.tableName, own: $0 === editor, s: spectrum($0.result ?? result, range)) }
            d.behind = all.map { .init(name: $0.name, points: $0.s.curve) }
            d.curve = ConformerAveraging.mean(all.map(\.s.curve), m.weights)
            d.sticks = zip(all, m.weights).enumerated().flatMap { k, a in
                a.0.s.sticks.map { var s = $0; s.height *= a.1; s.conformer = a.0.own ? nil : k; return s }
            }
            d.legend = ConformerAveraging.legend(m)
        } else { (d.curve, d.sticks) = spectrum(result, range) }
        let top = max(d.curve.map { abs($0.y) }.max() ?? 0, d.sticks.filter { range.contains($0.x) }.map { abs($0.height) }.max() ?? 0, 1e-6)
        let axes = MeasuredSpectrum.ChartAxes(xUnit: .nanometre, range: range, y: kind == .ecd ? .deltaEpsilon(1) : .linear, top: top)
        if let o = editor.measuredSpectra[measuredKind] { d.measured = o.points(axes) ?? []; d.measuredIsPeaks = o.spectrum.isPeakList }
        return (d, axes)
    }
    private var measuredKind: MeasuredSpectrum.Kind { kind == .ecd ? .ecd : .uvvis }

    var body: some View {
        SplitRow(fixed: .trailing, key: "vibeview.panel.uvvisTable", width: 300, range: 240...520) {
            ViewThatFits(in: .vertical) {
                left(fill: true)
                ScrollView(.vertical) { left(fill: false) }
            }
            .padding(10).frame(minWidth: 320)
            .onAppear {
                if case .excited(let k, _) = editor.densityView { selected = k }
                if AppEnv.value("SPECTRUM") == "ecd", !gauges.isEmpty { kind = .ecd }
            }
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
        let outcome = averaging.outcome(editor, has)
        let (data, axes) = plot(outcome)
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                if gauges.isEmpty { Text("Absorption").font(.headline) } else {
                    Picker("", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .help("Absorption, or electronic circular dichroism: Δε = ε(left) − ε(right)")
                }
                if kind == .ecd {
                    if gauges.count > 1 {
                        Picker("", selection: $velocity) { Text("Length").tag(false); Text("Velocity").tag(true) }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                            .help("Gauge of the rotatory strengths. Velocity doesn't depend on the origin; both agree in a complete basis set")
                    }
                    Toggle("Mirror image", isOn: $mirror).toggleStyle(.checkbox).font(.caption)
                        .help("The spectrum of the other enantiomer: every sign turned round. The structure stays as it is")
                }
                HStack(spacing: 4) {
                    Text("Shift").font(.caption).foregroundStyle(.secondary)
                    SliderValueField(value: $shift, format: "%.2f", range: -5...5, suffix: "eV", width: 64)
                }
                .help("Added to every excitation energy to correct a systematic error of the method; negative moves the bands to the red")
                Spacer(minLength: 0)
                SpectrumPlotTools(editor: editor, data: data, window: $window, kind: kind == .ecd ? "ecd" : "uvvis")
            }
            LineShapeControls(profile: $display.settings.profile, unit: "eV", range: 0.02...1.0, format: "%.2f")
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 6) {
                    HStack(spacing: 10) {
                        MeasuredSpectrumBar(editor: editor, kind: measuredKind, axes: axes)
                        ConformerAverageButton(editor: editor, has: has)
                    }
                    AverageRefusal(outcome: outcome)
                    SpectrumPlot(data: data, window: $window, selected: selected) { if $0.conformer == nil { selected = $0.index } }
                        .frame(minHeight: 120)
                }
                if let k = selected, result.excitedStates.indices.contains(k) {
                    Divider()
                    ExcitedStateControls(editor: editor, result: result, state: k).frame(width: 250)
                }
            }
        }
        .frame(minHeight: fill ? nil : 0)
        .onChange(of: kind) { _, _ in window = nil }
        .onChange(of: shift) { _, _ in window = nil }
    }

    private var table: some View {
            Table(rows, selection: $selected) {
                TableColumn("State") { r in Text("S\(r.id + 1)").monospacedDigit() }.width(40)
                TableColumn("eV") { r in Text(String(format: "%.3f", r.s.energyEV)).monospacedDigit() }.width(min: 44, ideal: 56)
                TableColumn("nm") { r in Text(String(format: "%.1f", r.s.wavelengthNM)).monospacedDigit() }.width(min: 44, ideal: 56)
                TableColumn(kind == .ecd ? "R" : "f") { r in
                    // R: rotatory strength, 10⁻⁴⁰ erg·esu·cm/G, as in the file.
                    Text(kind == .ecd ? r.s.strength(velocity: usesVelocity).map { String(format: "%.2f", $0) } ?? "–" : String(format: "%.4f", r.s.oscillatorStrength)).monospacedDigit()
                }.width(min: 50, ideal: 64)
            }
    }
}

extension ExcitedState {
    func strength(velocity: Bool) -> Double? { velocity ? rotatoryVelocity : rotatoryLength }
}

extension CalculationResult {
    /// Some rotational strength is more than the numerical noise achiral molecules print.
    var hasVCD: Bool { normalModes.contains { abs($0.rotationalStrength ?? 0) >= 0.01 } }
}
