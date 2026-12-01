import SwiftUI
import Charts
import MolCore

struct TrajectoryView: View {
    @ObservedObject var editor: EditorModel
    let result: CalculationResult

    @State private var playing = false
    @State private var mode: PlayMode = .loop
    @State private var smooth = true
    @State private var speed = 4.0   // frames per second

    /// What happens at the last frame.
    enum PlayMode: String, CaseIterable, Identifiable {
        case once, loop, bounce
        var id: String { rawValue }
        var title: String { switch self { case .once: "Play Once"; case .loop: "Loop"; case .bounce: "Bounce" } }
        var symbol: String { switch self { case .once: "arrow.right.to.line"; case .loop: "repeat"; case .bounce: "arrow.left.and.right" } }
    }

    private var count: Int { max(result.steps.count, result.energies.count) }
    private var hasFrames: Bool { !result.steps.isEmpty }
    private var current: Int { min(max(editor.frameIndex ?? (count - 1), 0), max(count - 1, 0)) }
    private var minE: Double { result.energies.min() ?? 0 }

    private struct Pt: Identifiable { var i: Int; var rel: Double; var id: Int { i } }
    private var points: [Pt] {
        result.energies.enumerated().map { Pt(i: $0.offset, rel: ($0.element - minE) * SpectrumMath.hartreeToKcal) }
    }

    var body: some View {
        VStack(spacing: 8) {
            if hasFrames { transport }
            chart
            footer
        }
        .padding(10)
        .task(id: "\(playing)-\(speed)-\(smooth)-\(mode)") { await runPlayback() }
        .onChange(of: playing) { _, p in
            editor.isPlayingFrames = p
            // Stopping mid-interpolation: snap the view to the frame shown in the chart.
            if !p, result.steps.indices.contains(current) { editor.viewport.renderer.updatePositions(result.steps[current].positions) }
        }
        .onDisappear { playing = false; editor.isPlayingFrames = false }
    }

    private var transport: some View {
        HStack(spacing: 6) {
            Button { go(0) } label: { Image(systemName: "backward.end.fill") }.help("First frame")
            Button { go(current - 1) } label: { Image(systemName: "backward.frame.fill") }.help("Previous frame")
            Button { if !playing, current >= count - 1 { go(0) }; playing.toggle() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 16)
            }.help(playing ? "Pause" : "Play")
            Button { go(current + 1) } label: { Image(systemName: "forward.frame.fill") }.help("Next frame")
            Button { go(count - 1) } label: { Image(systemName: "forward.end.fill") }.help("Last frame")
            Slider(value: Binding(get: { Double(current) }, set: { go(Int($0.rounded())) }),
                   in: 0...Double(max(count - 1, 1)), step: 1)
            Text("\(current + 1) / \(count)").monospacedDigit().font(.caption).foregroundStyle(.secondary)
                .frame(minWidth: 56, alignment: .trailing)
            Menu {
                Picker("At the end", selection: $mode) {
                    ForEach(PlayMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.inline)
                Toggle("Smooth (interpolate between frames)", isOn: $smooth)
            } label: { Image(systemName: mode.symbol) }
                .menuStyle(.borderlessButton).fixedSize().help("Play once, loop or bounce; smooth playback")
            Menu {
                ForEach([1.0, 2.0, 4.0, 8.0, 16.0], id: \.self) { s in
                    Button { speed = s } label: { Text("\(Int(s)) frames/s") }
                }
            } label: { Image(systemName: "speedometer") }
                .menuStyle(.borderlessButton).fixedSize().help("Playback speed")
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var chart: some View {
        if result.energies.count > 1 {
            Chart {
                ForEach(points) { p in
                    LineMark(x: .value("Step", p.i), y: .value("ΔE", p.rel))
                        .foregroundStyle(Color.accentColor.opacity(0.7))
                    PointMark(x: .value("Step", p.i), y: .value("ΔE", p.rel))
                        .symbolSize(p.i == current ? 0 : 22).foregroundStyle(Color.accentColor)
                }
                if let c = convergedStep, let p = points.first(where: { $0.i == c }) {
                    PointMark(x: .value("Step", p.i), y: .value("ΔE", p.rel))
                        .symbol(.diamond).symbolSize(90).foregroundStyle(Color.green)
                        .annotation(position: .top, alignment: .center) { Text("converged").font(.caption2).foregroundStyle(.green) }
                }
                if let cur = points.first(where: { $0.i == current }) {
                    RuleMark(x: .value("Step", cur.i)).foregroundStyle(.secondary.opacity(0.6))
                    PointMark(x: .value("Step", cur.i), y: .value("ΔE", cur.rel))
                        .symbolSize(70).foregroundStyle(Color.orange)
                }
            }
            .chartXAxisLabel("Step")
            .chartYAxisLabel("Relative energy (kcal/mol)")
            .chartXScale(domain: 0...max(count - 1, 1))
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                            guard let plot = proxy.plotFrame else { return }
                            let x = v.location.x - geo[plot].origin.x
                            if let s: Double = proxy.value(atX: x) { go(Int(s.rounded())) }
                        })
                }
            }
            .frame(minHeight: 90)
        } else {
            Spacer()
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if current < result.energies.count {
                let e = result.energies[current]
                Text(String(format: "E = %.8f Ha", e)).monospacedDigit()
                Text(String(format: "ΔE = %.3f kcal/mol", (e - minE) * SpectrumMath.hartreeToKcal))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            if let info = stepInfo(current), !info.isEmpty { convergenceText(info) }
            TerminationBadge(normal: result.normalTermination)
            Spacer()
            if hasFrames {
                Button("Use This Geometry") {
                    if result.steps.indices.contains(current) {
                        editor.replaceMolecule(result.steps[current], actionName: "Use Result Geometry")
                        editor.frameIndex = nil
                    }
                }
                .controlSize(.small)
            }
        }
        .font(.caption)
    }

    private func go(_ i: Int) {
        guard hasFrames else { return }
        editor.frameIndex = min(max(i, 0), count - 1)
    }

    // MARK: Optimizer data

    private func stepInfo(_ i: Int) -> OptimizationStepInfo? {
        guard let info = result.extras?.stepInfo, info.indices.contains(i) else { return nil }
        return info[i]
    }

    /// First step the optimizer reported as converged.
    private var convergedStep: Int? { result.extras?.stepInfo?.firstIndex { $0.converged == true } }

    private func convergenceText(_ s: OptimizationStepInfo) -> some View {
        var parts: [String] = []
        if let f = s.maxForce { parts.append(String(format: "max F %.2e", f)) }
        if let f = s.rmsForce { parts.append(String(format: "rms F %.2e", f)) }
        if let d = s.maxStep { parts.append(String(format: "max step %.2e", d)) }
        if let d = s.energyChange { parts.append(String(format: "ΔE %.2e", d)) }
        if let g = s.gradientNorm { parts.append(String(format: "|g| %.2e", g)) }
        return HStack(spacing: 4) {
            if s.converged == true { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green) }
            Text(parts.joined(separator: " · ")).monospacedDigit().foregroundStyle(.secondary)
        }
        .help("Optimizer convergence for this step (forces in Hartree/Bohr, as printed by the program)")
    }

    // MARK: Playback

    /// Steps forward (or back in Bounce) at `speed` frames/s. Smooth playback interpolates atom positions between
    /// frames at display rate; the frame index (chart, labels) follows the nearest frame.
    private func runPlayback() async {
        guard playing, count > 1 else { return }
        let steps = result.steps
        let canInterpolate = smooth && steps.count == count && Set(steps.map(\.atoms.count)).count == 1
        let tick = canInterpolate ? 1.0 / 60 : 1.0 / max(speed, 0.5)
        var t = Double(current)
        var dir = 1.0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(tick * 1e9))
            if Task.isCancelled { break }
            t += dir * (canInterpolate ? speed * tick : 1)
            let last = Double(count - 1)
            if t > last || t < 0 {
                switch mode {
                case .once: go(t > last ? count - 1 : 0); playing = false; return
                case .loop: t = t > last ? 0 : last
                case .bounce: dir = -dir; t = min(max(t, 0), last)
                }
            }
            let i = Int(t.rounded(.down)), f = t - Double(i)
            if canInterpolate {
                let j = min(i + 1, count - 1)
                let nearest = f < 0.5 ? i : j
                if editor.frameIndex != nearest { go(nearest) }
                let a = steps[i].atoms, b = steps[j].atoms
                editor.viewport.renderer.updatePositions(a.indices.map { a[$0].position + (b[$0].position - a[$0].position) * f })
            } else {
                go(i)
            }
        }
    }
}
