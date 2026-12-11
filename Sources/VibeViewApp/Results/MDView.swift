import SwiftUI
import Charts
import MolCore
import MolIO

/// Plays an MD trajectory over the structure: transport, frame/time, whole molecules and alignment, and an RMSD /
/// radius-of-gyration chart (click it to jump).
struct MDView: View {
    @ObservedObject var editor: EditorModel
    /// The frame on show: its own object, so frame changes redraw this panel without the rest of the window.
    @ObservedObject private var frames: MDFrameState
    init(editor: EditorModel) {
        self.editor = editor
        _frames = ObservedObject(wrappedValue: editor.mdFrameState)
    }
    @AppStorage(ResultDefaults.mdSpeedKey) private var speed = 15.0
    @AppStorage(ResultDefaults.mdVSyncKey) private var vsync = true
    @AppStorage(ResultDefaults.mdMaxSpeedKey) private var maxSpeed = false
    @State private var loop = true
    @State private var series: [Point] = []
    @State private var measure: Measure = .rmsd
    @State private var computing = false

    enum Measure: String, CaseIterable, Identifiable {
        case rmsd, rg
        var id: String { rawValue }
        var title: String { self == .rmsd ? "RMSD" : "Radius of gyration" }
    }
    struct Point: Identifiable, Equatable { var frame: Int; var x: Double; var y: Double; var id: Int { frame } }

    private var count: Int { editor.md?.frameCount ?? 0 }
    private var current: Int { min(max(frames.frame ?? 0, 0), max(count - 1, 0)) }
    private var hasTime: Bool { (editor.md?.times.count ?? 0) == count && count > 1 }

    var body: some View {
        VStack(spacing: 8) {
            transport
            HStack(spacing: 14) {
                Toggle("Keep molecules whole", isOn: $editor.mdWhole)
                    .disabled(editor.md?.boxes.allSatisfy { $0 == nil } ?? true)
                    .help("Join molecules split across the periodic box (needs the box in the trajectory)")
                Toggle("Remove drift", isOn: $editor.mdAlign)
                    .help("Superpose every frame on the first (protein CA atoms, else the solute's heavy atoms)")
                Spacer()
                Picker("", selection: $measure) { ForEach(Measure.allCases) { Text($0.title).tag($0) } }
                    .labelsHidden().fixedSize()
            }
            .font(.callout)
            chart
            HStack {
                Text(editor.mdFrameLabel).monospacedDigit().font(.caption).foregroundStyle(.secondary)
                if let p = series.first(where: { $0.frame == current }) {
                    Text(String(format: measure == .rmsd ? "RMSD %.2f Å" : "Rg %.2f Å", p.y)).monospacedDigit().font(.caption)
                }
                Spacer()
                Button("Use This Frame") { editor.useMDFrame() }
                    .help("Make this frame the structure (undoable), e.g. to save it or set up a calculation")
                Button("Close Trajectory") { editor.closeTrajectory() }
            }
            .controlSize(.small)
        }
        .padding(10)
        // Playback runs in MDPlayback (display link or timer), so the panel only redraws when the frame changes.
        .task(id: "\(editor.mdPlaying)-\(speed)-\(loop)-\(vsync)-\(maxSpeed)") {
            let p = editor.mdPlayback
            p.speed = speed; p.loop = loop; p.vsync = vsync; p.maxSpeed = maxSpeed
            if editor.mdPlaying { p.start() } else { p.stop() }
        }
        .task(id: "\(count)-\(measure.rawValue)-\(editor.mdWhole)") { await compute() }
        .onDisappear { editor.mdPlaying = false; editor.mdPlayback.stop() }
    }

    private var transport: some View {
        HStack(spacing: 6) {
            Button { go(0) } label: { Image(systemName: "backward.end.fill") }.help("First frame")
            Button { go(current - 1) } label: { Image(systemName: "backward.frame.fill") }.help("Previous frame")
            Button { if !editor.mdPlaying, current >= count - 1 { go(0) }; editor.mdPlaying.toggle() } label: {
                Image(systemName: editor.mdPlaying ? "pause.fill" : "play.fill").frame(width: 16)
            }.help(editor.mdPlaying ? "Pause" : "Play")
            Button { go(current + 1) } label: { Image(systemName: "forward.frame.fill") }.help("Next frame")
            Button { go(count - 1) } label: { Image(systemName: "forward.end.fill") }.help("Last frame")
            FrameSlider(current: current, count: count) { go($0) }
            Text("\(current + 1) / \(count)").monospacedDigit().font(.caption).foregroundStyle(.secondary).frame(minWidth: 64, alignment: .trailing)
            Toggle(isOn: $loop) { Image(systemName: "repeat") }.toggleStyle(.button).help("Loop")
            HStack(spacing: 4) {
                Menu {
                    Toggle("Maximum Speed", isOn: $maxSpeed)
                    Toggle("Sync to Display (V-Sync)", isOn: $vsync)
                } label: { Image(systemName: "speedometer") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Maximum speed: a new frame every screen refresh (with V-Sync) or as fast as frames can be built. V-Sync times frames to the display for even playback.")
                Slider(value: Binding(get: { log(max(speed, 1)) / log(ResultDefaults.mdMaxRate) },
                                      set: { speed = max(1, min(ResultDefaults.mdMaxRate, pow(ResultDefaults.mdMaxRate, $0).rounded())); maxSpeed = false }), in: 0...1)
                    .frame(width: 90).opacity(maxSpeed ? 0.4 : 1)
                if maxSpeed {
                    Text("Max").monospacedDigit().font(.caption).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                } else {
                    SliderValueField(value: Binding(get: { speed }, set: { speed = $0.rounded(); maxSpeed = false }),
                                     format: "%.0f", range: 1...ResultDefaults.mdMaxRate, suffix: "fps", width: 60)
                }
            }
            .help(speedHelp)
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var chart: some View {
        if series.count > 1 {
            // The curve is laid out once per series; only the marker overlay follows the frame.
            MDSeriesChart(series: series, hasTime: hasTime, measure: measure, frames: editor.mdFrameState) { go($0) }
                .equatable()
                .frame(minHeight: 90)
        } else if computing {
            ProgressView().controlSize(.small).frame(maxHeight: .infinity)
        } else {
            Spacer()
        }
    }

    private func go(_ f: Int) { guard count > 0 else { return }; editor.mdFrame = min(max(f, 0), count - 1) }

    private var speedHelp: String {
        var t = "Playback speed in frames per second (1–\(Int(ResultDefaults.mdMaxRate))); the default is in Settings ▸ Results."
        if hasTime, let tt = editor.md?.times, let a = tt.first, let b = tt.last, count > 1, !maxSpeed {
            t += String(format: " At this speed the trajectory plays %.3g ps of simulation per second.", (b - a) / Double(count - 1) * speed)
        }
        return t
    }

    /// RMSD to frame 1 (aligned) or Rg over the fit atoms, at most ~1500 points.
    private func compute() async {
        guard let t = editor.md, t.frameCount > 1 else { series = []; return }
        computing = true
        let atoms = editor.mdFitAtoms, bonds = editor.mdWholeBonds ?? editor.molecule.bonds, whole = editor.mdWhole, which = measure
        let every = max(1, t.frameCount / 1500)
        let pts: [Point] = await Task.detached(priority: .utility) {
            var out: [Point] = []
            var ref: [Vec3] = []
            var f = 0
            while f < t.frameCount {
                if Task.isCancelled { return [] }
                var p = t.positions(f)
                if whole, let b = t.box(f) { MDFrames.makeWhole(&p, bonds: bonds, box: b) }
                let sel = atoms.map { p[$0] }
                let y: Double
                if which == .rmsd {
                    if ref.isEmpty { ref = sel }
                    y = Geometry.kabsch(moving: sel, target: ref).rmsd
                } else {
                    y = MDFrames.radiusOfGyration(sel, atoms: [])
                }
                out.append(Point(frame: f, x: t.time(f) ?? Double(f + 1), y: y))
                f += every
            }
            return out
        }.value
        series = pts
        computing = false
    }
}


/// RMSD / Rg curve of a trajectory. Equatable on its data, so playing frames doesn't lay the chart out again; the
/// current-frame marker is an overlay that watches the frame on its own.
struct MDSeriesChart: View, Equatable {
    let series: [MDView.Point]
    let hasTime: Bool
    let measure: MDView.Measure
    let frames: MDFrameState
    let go: (Int) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.series == b.series && a.hasTime == b.hasTime && a.measure == b.measure && a.frames === b.frames
    }

    var body: some View {
        Chart {
            ForEach(series) { p in
                LineMark(x: .value(hasTime ? "Time" : "Frame", p.x), y: .value(measure.title, p.y))
                    .foregroundStyle(Color.accentColor.opacity(0.8)).lineStyle(StrokeStyle(lineWidth: 1.2))
            }
        }
        .chartXAxisLabel(hasTime ? "Time (ps)" : "Frame")
        .chartYAxisLabel(measure == .rmsd ? "RMSD (Å)" : "Rg (Å)")
        .chartOverlay { proxy in
            GeometryReader { geo in
                MDChartMarker(series: series, frames: frames, proxy: proxy, plot: proxy.plotFrame.map { geo[$0] })
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        guard let plot = proxy.plotFrame else { return }
                        let x = v.location.x - geo[plot].origin.x
                        if let xv: Double = proxy.value(atX: x), let near = series.min(by: { abs($0.x - xv) < abs($1.x - xv) }) { go(near.frame) }
                    })
            }
        }
    }
}

/// The "now" line and dot on the MD chart.
private struct MDChartMarker: View {
    let series: [MDView.Point]
    @ObservedObject var frames: MDFrameState
    let proxy: ChartProxy
    let plot: CGRect?

    var body: some View {
        let f = frames.frame ?? 0
        if let plot, let c = series.min(by: { abs($0.frame - f) < abs($1.frame - f) }),
           let x = proxy.position(forX: c.x), let y = proxy.position(forY: c.y) {
            Path { p in p.move(to: CGPoint(x: plot.minX + x, y: plot.minY)); p.addLine(to: CGPoint(x: plot.minX + x, y: plot.maxY)) }
                .stroke(Color.secondary.opacity(0.6), lineWidth: 1)
            Circle().fill(Color.orange).frame(width: 8, height: 8)
                .position(x: plot.minX + x, y: plot.minY + y)
        }
    }
}
