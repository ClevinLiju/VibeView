import SwiftUI
import Charts
import MolCore
import MolIO

/// Plays an MD trajectory over the structure: transport, frame/time, whole molecules and alignment, and an RMSD /
/// radius-of-gyration chart (click it to jump).
struct MDView: View {
    @ObservedObject var editor: EditorModel
    @AppStorage(ResultDefaults.mdSpeedKey) private var speed = 15.0
    @State private var loop = true
    @State private var series: [Point] = []
    @State private var measure: Measure = .rmsd
    @State private var computing = false

    enum Measure: String, CaseIterable, Identifiable {
        case rmsd, rg
        var id: String { rawValue }
        var title: String { self == .rmsd ? "RMSD" : "Radius of gyration" }
    }
    struct Point: Identifiable { var frame: Int; var x: Double; var y: Double; var id: Int { frame } }

    private var count: Int { editor.md?.frameCount ?? 0 }
    private var current: Int { min(max(editor.mdFrame ?? 0, 0), max(count - 1, 0)) }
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
        .task(id: "\(editor.mdPlaying)-\(speed)-\(loop)") { await play() }
        .task(id: "\(count)-\(measure.rawValue)-\(editor.mdWhole)") { await compute() }
        .onDisappear { editor.mdPlaying = false }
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
            Slider(value: Binding(get: { Double(current) }, set: { go(Int($0.rounded())) }), in: 0...Double(max(count - 1, 1)), step: 1)
            Text("\(current + 1) / \(count)").monospacedDigit().font(.caption).foregroundStyle(.secondary).frame(minWidth: 64, alignment: .trailing)
            Toggle(isOn: $loop) { Image(systemName: "repeat") }.toggleStyle(.button).help("Loop")
            HStack(spacing: 4) {
                Image(systemName: "speedometer").foregroundStyle(.secondary)
                Slider(value: Binding(get: { log(max(speed, 1)) / log(60) }, set: { speed = max(1, min(60, pow(60, $0).rounded())) }), in: 0...1)
                    .frame(width: 90)
                Text("\(Int(speed)) fps").monospacedDigit().font(.caption).foregroundStyle(.secondary).frame(width: 42, alignment: .leading)
            }
            .help("Playback speed in frames per second (1–60); the default is in Settings ▸ Results")
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var chart: some View {
        if series.count > 1 {
            let cur = series.min { abs($0.frame - current) < abs($1.frame - current) }
            Chart {
                ForEach(series) { p in
                    LineMark(x: .value(hasTime ? "Time" : "Frame", p.x), y: .value(measure.title, p.y))
                        .foregroundStyle(Color.accentColor.opacity(0.8)).lineStyle(StrokeStyle(lineWidth: 1.2))
                }
                if let c = cur {
                    RuleMark(x: .value("now", c.x)).foregroundStyle(.secondary.opacity(0.6))
                    PointMark(x: .value("now", c.x), y: .value("v", c.y)).symbolSize(50).foregroundStyle(Color.orange)
                }
            }
            .chartXAxisLabel(hasTime ? "Time (ps)" : "Frame")
            .chartYAxisLabel(measure == .rmsd ? "RMSD (Å)" : "Rg (Å)")
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                            guard let plot = proxy.plotFrame else { return }
                            let x = v.location.x - geo[plot].origin.x
                            if let xv: Double = proxy.value(atX: x), let near = series.min(by: { abs($0.x - xv) < abs($1.x - xv) }) { go(near.frame) }
                        })
                }
            }
            .frame(minHeight: 90)
        } else if computing {
            ProgressView().controlSize(.small).frame(maxHeight: .infinity)
        } else {
            Spacer()
        }
    }

    private func go(_ f: Int) { guard count > 0 else { return }; editor.mdFrame = min(max(f, 0), count - 1) }

    private func play() async {
        guard editor.mdPlaying, count > 1 else { return }
        let dt = 1 / speed
        while !Task.isCancelled && editor.mdPlaying {
            var n = current + 1
            if n >= count {
                if loop { n = 0 } else { editor.mdPlaying = false; break }
            }
            editor.mdFrame = n
            try? await Task.sleep(nanoseconds: UInt64(dt * 1e9))
        }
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
