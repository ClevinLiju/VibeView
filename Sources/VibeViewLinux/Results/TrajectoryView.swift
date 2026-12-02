import Foundation
import CGtk
import CCairo
import MolCore

/// Trajectory tab: transport controls, energy-vs-step chart (click / drag to scrub), "Use This Geometry".
/// Linux port of VibeViewApp/Results/TrajectoryView.swift.
@MainActor final class TrajectoryView: ResultsTabContent {
    let root: Ptr
    private let editor: EditorModel
    private let result: CalculationResult
    private var observer: Int?

    private var playing = false
    private var mode: PlayMode = .loop
    private var smooth = true
    private var speed = 4.0
    private var generation = 0
    /// Playback position in frames (fractional while interpolating) and direction (Bounce).
    private var playT = 0.0
    private var playDir = 1.0
    private let convergenceLabel = Gtk.label("")

    /// What happens at the last frame.
    enum PlayMode: Int, CaseIterable {
        case once, loop, bounce
        var title: String { switch self { case .once: "Play Once"; case .loop: "Loop"; case .bounce: "Bounce" } }
    }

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
        // Optimizer convergence for the shown step, on its own line (it can be long).
        W(convergenceLabel).css("vv-res-caption").css("vv-res-num").css("vv-res-dim")
        gtk_label_set_xalign(cast(convergenceLabel), 0)
        gtk_label_set_wrap(cast(convergenceLabel), 1)
        W(convergenceLabel).tooltip("Optimizer convergence for this step (forces in Hartree/Bohr, as printed by the program)")
        Gtk.append(root, convergenceLabel)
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
        // At the end: play once, loop or bounce; smooth playback interpolates between frames.
        let modeDD = Gtk.dropdown(PlayMode.allCases.map(\.title), selected: mode.rawValue) { [weak self] i in
            guard let self, let m = PlayMode(rawValue: i) else { return }
            self.mode = m
            if self.playing { self.startTimer() }
        }
        W(modeDD).tooltip("At the last frame: stop, start again, or play backwards")
        Gtk.append(row, modeDD)
        let smoothB = Gtk.check("Smooth", active: smooth) { [weak self] on in
            guard let self else { return }
            self.smooth = on
            if self.playing { self.startTimer() }
        }
        W(smoothB).tooltip("Interpolate atom positions between frames")
        Gtk.append(row, smoothB)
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
        if p { startTimer() } else {
            generation += 1
            // Stopping mid-interpolation: snap the view to the frame shown in the chart.
            if result.steps.indices.contains(current) { editor.viewport.renderer.updatePositions(result.steps[current].positions) }
        }
    }

    /// Steps forward (or back in Bounce) at `speed` frames/s. Smooth playback interpolates atom positions between
    /// frames at display rate; the frame index (chart, labels) follows the nearest frame.
    private func startTimer() {
        generation += 1
        let gen = generation
        guard count > 1 else { return }
        let steps = result.steps
        let canInterpolate = smooth && steps.count == count && Set(steps.map(\.atoms.count)).count == 1
        let tick = canInterpolate ? 1.0 / 60 : 1.0 / max(speed, 0.5)
        playT = Double(current)
        MainLoop.every(tick) { [weak self] in
            guard let self, self.playing, self.generation == gen else { return false }
            self.playT += self.playDir * (canInterpolate ? self.speed * tick : 1)
            let last = Double(self.count - 1)
            if self.playT > last || self.playT < 0 {
                switch self.mode {
                case .once:
                    self.go(self.playT > last ? self.count - 1 : 0)
                    self.setPlaying(false)
                    return false
                case .loop: self.playT = self.playT > last ? 0 : last
                case .bounce: self.playDir = -self.playDir; self.playT = min(max(self.playT, 0), last)
                }
            }
            let i = Int(self.playT.rounded(.down)), f = self.playT - Double(i)
            if canInterpolate {
                let j = min(i + 1, self.count - 1)
                let nearest = f < 0.5 ? i : j
                if self.editor.frameIndex != nearest { self.go(nearest) }
                let a = steps[i].atoms, b = steps[j].atoms
                self.editor.viewport.renderer.updatePositions(a.indices.map { a[$0].position + (b[$0].position - a[$0].position) * f })
            } else {
                self.go(i)
            }
            return true
        }
    }

    // MARK: Optimizer data

    private func stepInfo(_ i: Int) -> OptimizationStepInfo? {
        guard let info = result.extras?.stepInfo, info.indices.contains(i) else { return nil }
        return info[i]
    }

    /// First step the optimizer reported as converged.
    private var convergedStep: Int? { result.extras?.stepInfo?.firstIndex { $0.converged == true } }

    private func convergenceText(_ s: OptimizationStepInfo) -> String {
        var parts: [String] = []
        if let f = s.maxForce { parts.append(String(format: "max F %.2e", f)) }
        if let f = s.rmsForce { parts.append(String(format: "rms F %.2e", f)) }
        if let d = s.maxStep { parts.append(String(format: "max step %.2e", d)) }
        if let d = s.energyChange { parts.append(String(format: "ΔE %.2e", d)) }
        if let g = s.gradientNorm { parts.append(String(format: "|g| %.2e", g)) }
        return (s.converged == true ? "\u{2714} " : "") + parts.joined(separator: " · ")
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
        c.restore()
        // Converged marker: a green diamond with a label.
        if let cs = convergedStep, let p = pts.first(where: { $0.0 == cs }) {
            let x = f.x.map(Double(p.0)), y = f.y.map(p.1), r = 6.0
            let green = ChartRGB(r: 0.18, g: 0.66, b: 0.32)
            c.color(green)
            cairo_move_to(c.cr, x, y - r); cairo_line_to(c.cr, x + r, y); cairo_line_to(c.cr, x, y + r); cairo_line_to(c.cr, x - r, y)
            cairo_close_path(c.cr); cairo_fill(c.cr)
            c.font(10)
            c.text("converged", min(max(x, f.plotX + 28), f.plotX + f.plotW - 28), max(y - r - 8, f.plotY + 6), ax: 0.5)
        }
        if let p = pts.first(where: { $0.0 == cur }) {
            c.color(ChartColors.orange)
            c.circle(f.x.map(Double(p.0)), f.y.map(p.1), 4.5)
        }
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
        let info = stepInfo(cur).map(convergenceText) ?? ""
        Gtk.setLabel(convergenceLabel, info)
        W(convergenceLabel).visible(!info.isEmpty)
        if let a = chart { W(a).queueDraw() }
        if !editor.isPlayingFrames && playing { setPlaying(false) }
    }
}
