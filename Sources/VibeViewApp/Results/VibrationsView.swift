import SwiftUI
import MolCore
import MolAnalysis
import MolIO

struct VibrationsView: View {
    @ObservedObject var editor: EditorModel
    let result: CalculationResult

    enum Kind: String, CaseIterable, Identifiable { case ir = "IR", raman = "Raman", vcd = "VCD"; var id: String { rawValue } }

    @State private var kind: Kind = .ir
    @StateObject private var display = SpectrumDisplayStore.vibrational()
    @State private var scale = 1.0
    @State private var scaleText = "1.000"
    @State private var window: ClosedRange<Double>?
    /// VCD of the other enantiomer.
    @State private var mirror = false
    @ObservedObject private var averaging = ConformerAveraging.shared

    private struct Row: Identifiable {
        var id: Int; var mode: NormalMode
        var freqText: String { mode.frequency < 0 ? String(format: "%.1fi", -mode.frequency) : String(format: "%.1f", mode.frequency) }
    }
    private var rows: [Row] { result.normalModes.enumerated().map { Row(id: $0.offset, mode: $0.element) } }
    private var hasRaman: Bool { result.normalModes.contains { $0.ramanActivity != nil } }

    private var hasVCD: Bool { result.hasVCD }
    private var kinds: [Kind] { [.ir] + (hasRaman ? [.raman] : []) + (hasVCD ? [.vcd] : []) }
    /// Whether a result has the kind of spectrum on show.
    private func has(_ r: CalculationResult) -> Bool {
        switch kind {
        case .ir: !r.normalModes.isEmpty
        case .raman: r.normalModes.contains { $0.ramanActivity != nil }
        case .vcd: r.hasVCD
        }
    }

    private func spectrum(_ r: CalculationResult) -> (curve: [SpecPoint], sticks: [PlotStick]) {
        if kind == .vcd {
            let s = SpectrumBuilder.vcd(modes: r.normalModes, scale: scale, profile: display.settings.profile, range: 0...4000, pointCount: 2400, enantiomer: mirror)
            return (s.points.map { SpecPoint(x: $0.x, y: $0.y) }, s.sticks.map { PlotStick(x: $0.x, height: $0.height, index: $0.sourceIndex, label: $0.label ?? "") })
        }
        let sticks = r.normalModes.enumerated().compactMap { i, m -> SpecStick? in
            let h = kind == .ir ? m.irIntensity : (m.ramanActivity ?? 0)
            guard h > 0 else { return nil }
            return SpecStick(x: abs(m.frequency) * scale, height: h, index: i)
        }
        return (SpectrumMath.broaden(sticks, profile: display.settings.profile, from: 0, to: 4000, count: 2400),
                sticks.map { PlotStick(x: $0.x, height: $0.height, index: $0.index, label: "mode \($0.index + 1)") })
    }

    /// The plot (of this file, or the mean of the open conformers) and the axes a measured spectrum is fitted to.
    private func plot(_ outcome: ConformerAveraging.Outcome) -> (data: SpectrumPlotData, axes: MeasuredSpectrum.ChartAxes) {
        let percentT = showsTransmittance
        var d = SpectrumPlotData(xName: "Wavenumber (cm⁻¹)", yName: "", full: 0...4000, reversed: true)
        switch kind {
        case .ir: d.yName = percentT ? "Transmittance (%)" : "IR intensity (km/mol)"
        case .raman: d.yName = "Raman activity (Å⁴/amu)"
        case .vcd: d.yName = "Δε (10⁻³ L mol⁻¹ cm⁻¹)"
        }
        if case .mean(let m, let editors) = outcome {
            let all = editors.map { (name: $0.tableName, own: $0 === editor, s: spectrum($0.result ?? result)) }
            d.behind = all.map { .init(name: $0.name, points: $0.s.curve) }
            d.curve = ConformerAveraging.mean(all.map(\.s.curve), m.weights)
            d.sticks = zip(all, m.weights).enumerated().flatMap { k, a in
                a.0.s.sticks.map { var s = $0; s.height *= a.1; s.conformer = a.0.own ? nil : k; return s }
            }
            d.legend = ConformerAveraging.legend(m)
        } else { (d.curve, d.sticks) = spectrum(result) }

        let top = max(d.curve.map { abs($0.y) }.max() ?? 0, d.sticks.map { abs($0.height) }.max() ?? 0, 1e-9)
        if percentT {
            // Beer–Lambert, scaled so the strongest band (curve or stick) reaches 15 %T; one scale for the mean and its conformers.
            let t = TransmittanceScale(maxIntensity: top, minimumPercent: 15)
            func turn(_ p: [SpecPoint]) -> [SpecPoint] { p.map { SpecPoint(x: $0.x, y: t.percent($0.y)) } }
            d.curve = turn(d.curve)
            for k in d.behind.indices { d.behind[k].points = turn(d.behind[k].points) }
            for k in d.sticks.indices { d.sticks[k].height = t.percent(d.sticks[k].height) }
            d.base = 100; d.yRange = 0...105
        }
        let axes = MeasuredSpectrum.ChartAxes(xUnit: .wavenumber, range: 0...4000, y: percentT ? .percentT : kind == .vcd ? .deltaEpsilon(1000) : .linear,
                                              top: percentT ? -log10(0.15) : top)
        if let o = editor.measuredSpectra[measuredKind] { d.measured = o.points(axes) ?? []; d.measuredIsPeaks = o.spectrum.isPeakList }
        return (d, axes)
    }

    var body: some View {
        let outcome = averaging.outcome(editor, has)
        let (data, axes) = plot(outcome)
        SplitRow(fixed: .trailing, key: "vibeview.panel.vibrationTable", width: 380, range: 280...640) {
            VStack(spacing: 6) {
                spectrumControls(data)
                HStack(spacing: 10) {
                    MeasuredSpectrumBar(editor: editor, kind: measuredKind, axes: axes)
                    ConformerAverageButton(editor: editor, has: has)
                }
                AverageRefusal(outcome: outcome)
                SpectrumPlot(data: data, window: $window, selected: editor.activeModeIndex) { if $0.conformer == nil { editor.activeModeIndex = $0.index } }
                    .frame(minHeight: 120)
                playbackControls
            }
            .padding(10).frame(minWidth: 320)
        } trailing: {
            modeTable
        }
        .onAppear { if let k = AppEnv.value("SPECTRUM").flatMap({ Kind(rawValue: $0.uppercased()) }), kinds.contains(k) { kind = k } }
        .onDisappear { editor.activeModeIndex = nil }
    }

    /// IR in %Transmittance (the default) rather than absorbance; Raman is always intensity.
    private var showsTransmittance: Bool { kind == .ir && display.settings.transmittance }

    private func spectrumControls(_ data: SpectrumPlotData) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if kinds.count > 1 {
                    Picker("", selection: $kind) { ForEach(kinds) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                } else {
                    Text("IR spectrum").font(.headline)
                }
                if kind == .ir {
                    Picker("", selection: $display.settings.transmittance) {
                        Text("%T").tag(true)
                        Text("Absorbance").tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .help("Transmittance T = 100·10^(−k·I), k chosen so the strongest band reaches 15 %T; or the absorbance-like intensity")
                }
                if kind == .vcd {
                    Toggle("Mirror image", isOn: $mirror).toggleStyle(.checkbox).font(.caption)
                        .help("The spectrum of the other enantiomer: every sign turned round. The structure stays as it is")
                }
                Text("Scale").font(.caption).foregroundStyle(.secondary)
                TextField("", text: $scaleText)
                    .frame(width: 56).textFieldStyle(.roundedBorder).monospacedDigit()
                    .onSubmit { if let v = Double(scaleText), v > 0.2, v < 2 { scale = v } else { scaleText = String(format: "%.3f", scale) } }
                Spacer(minLength: 0)
                SpectrumPlotTools(editor: editor, data: data, window: $window, kind: kind.rawValue.lowercased())
            }
            LineShapeControls(profile: $display.settings.profile, unit: "cm⁻¹", range: 1...100, format: "%.0f")
        }
    }

    private var measuredKind: MeasuredSpectrum.Kind { switch kind { case .ir: .ir; case .raman: .raman; case .vcd: .vcd } }

    private var playbackControls: some View {
        HStack(spacing: 10) {
            Text("Amplitude").font(.caption).foregroundStyle(.secondary)
            Slider(value: $editor.vibrationAmplitude, in: 0.1...2).frame(maxWidth: 140)
            SliderValueField(value: $editor.vibrationAmplitude, format: "%.2f", range: 0.05...5, width: 48)
            Toggle("Arrows", isOn: $editor.showDisplacementArrows).toggleStyle(.checkbox).font(.caption)
            Spacer()
            Button { editor.activeModeIndex = nil } label: { Label("Stop", systemImage: "stop.fill") }
                .controlSize(.small).disabled(editor.activeModeIndex == nil)
        }
    }

    private var modeTable: some View {
        Table(rows, selection: Binding<Int?>(get: { editor.activeModeIndex }, set: { editor.activeModeIndex = $0 })) {
            TableColumn("#") { r in Text("\(r.id + 1)").monospacedDigit() }.width(28)
            TableColumn("ν (cm⁻¹)") { r in
                Text(r.freqText).monospacedDigit().foregroundStyle(r.mode.frequency < 0 ? StatusColour.bad : Color.primary)
            }.width(min: 60, ideal: 74)
            TableColumn("Sym.") { r in Text(r.mode.symmetry ?? "–").foregroundStyle(.secondary) }.width(min: 36, ideal: 50)
            TableColumn("IR") { r in Text(String(format: "%.2f", r.mode.irIntensity)).monospacedDigit() }.width(min: 44, ideal: 56)
            // VCD on show: the rotational strength (10⁻⁴⁴ esu² cm²) in this column.
            TableColumn(kind == .vcd ? "R (VCD)" : "Raman") { r in
                Text((kind == .vcd ? r.mode.rotationalStrength : r.mode.ramanActivity).map { String(format: "%.2f", $0) } ?? "–").monospacedDigit()
            }.width(min: 44, ideal: 56)
        }
    }
}
