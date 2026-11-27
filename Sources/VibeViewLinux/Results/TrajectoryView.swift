import Foundation
import CGtk
import MolCore

/// Trajectory tab: transport controls, energy-vs-step chart (click / drag to scrub), "Use This Geometry".
/// Linux port of VibeViewApp/Results/TrajectoryView.swift.
@MainActor final class TrajectoryView: ResultsTabContent {
    let root: Ptr
    private let editor: EditorModel
    private let result: CalculationResult
    private var observer: Int?

    private var playing = false
    private var loop = true
    private var speed = 4.0
    private var generation = 0

    private var slider: Ptr?
    private var counter: Ptr?
    private var playButton: Ptr?
    private var chart: Ptr?
    private let energyLabel = Gtk.label("")
    private let deltaLabel = Gtk.label("")
    private var syncing = false
    private var dragStartX = 0.0

    private var count: Int { max(result.steps.count, result.energies.count) }
    private var hasFrames: Bool { !result.steps.isEmpty }
    private var current: Int { min(max(editor.frameIndex ?? (count - 1), 0), max(count - 1, 0)) }
    private var minE: Double { result.energies.min() ?? 0 }

    init(editor: EditorModel, result: CalculationResult) {
        self.editor = editor
        self.result = result
        root = Gtk.vbox(8)
        W(root).margin(10)
        if hasFrames { Gtk.append(root, transport()) }
        if result.energies.count > 1 {
            let a = makeChart()
            chart = a
            Gtk.append(root, a)
        } else {
            let spacer = Gtk.vbox(0); W(spacer).vexpand()
            Gtk.append(root, spacer)
        }
        Gtk.append(root, footer())
        observer = editor.observe([.frame]) { [weak self] _ in self?.sync() }
        sync()
    }

    func teardown() {
        if let o = observer { editor.removeObserver(o) }
        observer = nil
        playing = false
        generation += 1
        editor.isPlayingFrames = false
    }

    // MARK: Transport

    private func transport() -> Ptr {
        let row = Gtk.hbox(4)
        func icon(_ name: String, _ tip: String, _ f: @escaping () -> Void) -> Ptr {
            let b = Gtk.button("", icon: name, flat: true, f)
            W(b).tooltip(tip)
            Gtk.append(row, b)
            return b
        }
        _ = icon("media-skip-backward-symbolic", "First frame") { [weak self] in self?.go(0) }
        _ = icon("media-seek-backward-symbolic", "Previous frame") { [weak self] in guard let self else { return }; self.go(self.current - 1) }
        playButton = icon("media-playback-start-symbolic", "Play") { [weak self] in self?.togglePlay() }
        _ = icon("media-seek-forward-symbolic", "Next frame") { [weak self] in guard let self else { return }; self.go(self.current + 1) }
        _ = icon("media-skip-forward-symbolic", "Last frame") { [weak self] in guard let self else { return }; self.go(self.count - 1) }
        let s = Gtk.scale(Double(current), 0, Double(max(count - 1, 1)), step: 1) { [weak self] v in
            guard let self, !self.syncing else { return }
            self.go(Int(v.rounded()))
        }
        gtk_range_set_increments(cast(s), 1, 10)
        gtk_range_set_round_digits(cast(s), 0)
        slider = s
        Gtk.append(row, s)
        let c = ResL.caption("", xalign: 1)
        W(c).size(64, -1).css("vv-res-num")
        counter = c
        Gtk.append(row, c)
        let loopB = Gtk.toggle("", icon: "media-playlist-repeat-symbolic", active: loop) { [weak self] on in self?.loop = on }
        W(loopB).tooltip("Loop")
        gtk_button_set_has_frame(cast(loopB), 0)
        Gtk.append(row, loopB)
        let speeds = [1.0, 2.0, 4.0, 8.0, 16.0]
        let dd = Gtk.dropdown(speeds.map { "\(Int($0)) frames/s" }, selected: speeds.firstIndex(of: speed) ?? 2) { [weak self] i in
            guard let self, speeds.indices.contains(i) else { return }
            self.speed = speeds[i]
            if self.playing { self.startTimer() }
        }
        W(dd).tooltip("Playback speed")
        Gtk.append(row, dd)
        return row
    }

    private func togglePlay() {
        if !playing, current >= count - 1 { go(0) }
        setPlaying(!playing)
    }

    private func setPlaying(_ p: Bool) {
        playing = p
        editor.isPlayingFrames = p
        if let b = playButton {
            gtk_button_set_icon_name(cast(b), p ? "media-playback-pause-symbolic" : "media-playback-start-symbolic")
            W(b).tooltip(p ? "Pause" : "Play")
        }
        if p { startTimer() } else { generation += 1 }
    }

    private func startTimer() {
        generation += 1
        let gen = generation
        MainLoop.every(1 / max(speed, 0.5)) { [weak self] in
            guard let self, self.playing, self.generation == gen else { return false }
            let next = self.current + 1
            if next >= self.count {
                if self.loop { self.go(0) } else { self.setPlaying(false); return false }
            } else { self.go(next) }
            return true
        }
    }

    private func go(_ i: Int) {
        guard hasFrames else { return }
        editor.frameIndex = min(max(i, 0), count - 1)
    }

    // MARK: Chart

    private func points() -> [(Int, Double)] {
        let m = minE
        return result.energies.enumerated().map { ($0.offset, ($0.element - m) * SpectrumMath.hartreeToKcal) }
    }

    private func frame(_ w: Double, _ h: Double) -> ChartFrame {
        let pts = points()
        let maxY = max(pts.map(\.1).max() ?? 1, 1e-6)
        return ChartFrame(width: w, height: h, xLo: 0, xHi: Double(max(count - 1, 1)), yLo: 0, yHi: maxY * 1.08)
    }

    private func makeChart() -> Ptr {
        var area: Ptr!
        area = Gtk.drawingArea { [weak self] cr, w, h in
            guard let self else { return }
            self.draw(ChartCanvas(cr: cr), Double(w), Double(h), widget: area)
        }
        W(area).vexpand().hexpand().size(-1, 90)
        ResInput.onDrag(area, begin: { [weak self] x, _ in
            guard let self else { return }
            self.dragStartX = x
            self.scrub(x, area)
        }, update: { [weak self] dx, _ in
            guard let self else { return }
            self.scrub(self.dragStartX + dx, area)
        })
        return area
    }

    private func scrub(_ x: Double, _ area: Ptr) {
        let f = frame(Double(W(area).width), Double(W(area).height))
        go(Int(f.x.value(x).rounded()))
    }

    private func draw(_ c: ChartCanvas, _ w: Double, _ h: Double, widget: Ptr) {
        let fg = ChartColors.foreground(widget), accent = ChartColors.accent(widget)
        let f = frame(w, h)
        f.drawAxes(c, fg: fg, xLabel: "Step", yLabel: "Relative energy (kcal/mol)")
        let pts = points()
        let cur = current
        c.save()
        c.clip(f.plotX, f.plotY, f.plotW, f.plotH)
        if let p = pts.first(where: { $0.0 == cur }) {
            c.color(fg.alpha(0.4)); c.width(1)
            c.line(f.x.map(Double(p.0)), f.plotY, f.x.map(Double(p.0)), f.plotY + f.plotH)
        }
        c.color(accent.alpha(0.7)); c.width(1.5)
        c.polyline(pts.map { (f.x.map(Double($0.0)), f.y.map($0.1)) })
        c.color(accent)
        let r = pts.count > 200 ? 1.2 : 2.4
        for p in pts where p.0 != cur { c.circle(f.x.map(Double(p.0)), f.y.map(p.1), r) }
        if let p = pts.first(where: { $0.0 == cur }) {
            c.color(ChartColors.orange)
            c.circle(f.x.map(Double(p.0)), f.y.map(p.1), 4.5)
        }
        c.restore()
    }

    // MARK: Footer

    private func footer() -> Ptr {
        let row = Gtk.hbox(12)
        for l in [energyLabel, deltaLabel] { W(l).css("vv-res-caption").css("vv-res-num") }
        W(deltaLabel).css("vv-res-dim")
        Gtk.append(row, energyLabel)
        Gtk.append(row, deltaLabel)
        Gtk.append(row, ResL.terminationBadge(result.normalTermination))
        let spacer = Gtk.hbox(0); W(spacer).hexpand()
        Gtk.append(row, spacer)
        if hasFrames {
            let b = Gtk.button("Use This Geometry") { [weak self] in
                guard let self else { return }
                let i = self.current
                if self.result.steps.indices.contains(i) {
                    self.editor.replaceMolecule(self.result.steps[i], actionName: "Use Result Geometry")
                    self.editor.frameIndex = nil
                }
            }
            W(b).css("vv-res-caption")
            Gtk.append(row, b)
        }
        return row
    }

    private func sync() {
        let cur = current
        syncing = true
        if let s = slider { Gtk.setScale(s, Double(cur)) }
        syncing = false
        if let c = counter { Gtk.setLabel(c, "\(cur + 1) / \(count)") }
        if cur < result.energies.count {
            let e = result.energies[cur]
            Gtk.setLabel(energyLabel, String(format: "E = %.8f Ha", e))
            Gtk.setLabel(deltaLabel, String(format: "ΔE = %.3f kcal/mol", (e - minE) * SpectrumMath.hartreeToKcal))
        } else {
            Gtk.setLabel(energyLabel, ""); Gtk.setLabel(deltaLabel, "")
        }
        if let a = chart { W(a).queueDraw() }
        if !editor.isPlayingFrames && playing { setPlaying(false) }
    }
}
