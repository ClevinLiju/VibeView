import AppKit
import QuartzCore

/// Plays an MD trajectory by changing `editor.mdFrame`, outside SwiftUI so only the frame itself redraws.
///
/// - V-Sync: a display link calls `step` once per screen refresh (60 Hz, 120 Hz ProMotion…); the frame shown is the
///   one due at the refresh's target time, so playback is evenly paced and frames are skipped when the requested rate
///   is above the refresh rate or a large system can't keep up.
/// - Otherwise a monotonic-clock timer does the same without waiting for the display.
/// - Maximum speed: one new frame per refresh (V-Sync) or as fast as frames can be built.
@MainActor
final class MDPlayback: NSObject {
    weak var editor: EditorModel?
    var speed = 15.0, loop = true, vsync = true, maxSpeed = false

    private var link: CADisplayLink?
    private var timer: Task<Void, Never>?
    /// The frame shown at `time` (seconds, display-link or clock time); later frames follow from elapsed × speed.
    private var anchor: (time: Double, frame: Int)?
    private var lastShown: Int?
    /// Holds off App Nap while playing, which would otherwise slow the timers of a window in the background.
    private var activity: NSObjectProtocol?

    init(editor: EditorModel) { self.editor = editor }

    var isRunning: Bool { link != nil || timer != nil }

    func start() {
        stop()
        guard let e = editor, (e.md?.frameCount ?? 0) > 1 else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Playing an MD trajectory")
        e.viewport.renderer.cartoonUpdateInterval = 1.0 / 20   // atoms every frame, the cartoon at up to 20 Hz
        e.viewport.renderer.beginStreaming()
        if vsync, let view = e.viewport.renderer.view as NSView? {
            let l = view.displayLink(target: self, selector: #selector(step(_:)))
            // Every refresh, at the screen's full rate: left to choose, the system lowers the rate when frames don't
            // change on every refresh or take long to build. Refreshes without a new frame cost next to nothing.
            let screenMax = Float(view.window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 60)
            l.preferredFrameRateRange = CAFrameRateRange(minimum: screenMax, maximum: screenMax, preferred: screenMax)
            l.add(to: .main, forMode: .common)   // keeps running while a slider or menu is tracking
            link = l
        } else {
            timer = Task { [weak self] in await self?.runTimer() }
        }
    }

    func stop() {
        link?.invalidate(); link = nil
        timer?.cancel(); timer = nil
        anchor = nil; lastShown = nil
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        editor?.viewport.renderer.cartoonUpdateInterval = 0
        editor?.viewport.renderer.endStreaming()
    }

    private var count: Int { editor?.md?.frameCount ?? 0 }
    private var current: Int { min(max(editor?.mdFrame ?? 0, 0), max(count - 1, 0)) }

    /// Shows frame `n`, wrapping or stopping at the end. Returns false once playback has stopped.
    @discardableResult private func show(_ n: Int, at time: Double) -> Bool {
        guard let e = editor, count > 1 else { return false }
        var f = n
        if f >= count {
            if loop { f %= count; anchor = (time, f) } else {
                e.mdFrame = count - 1; e.mdPlaying = false; stop(); return false
            }
        }
        if f != current {
            e.mdFrame = f
            if MDRateProbe.enabled { MDRateProbe.count() }
        }
        lastShown = f
        return true
    }

    @objc private func step(_ l: CADisplayLink) {
        guard let e = editor, e.mdPlaying else { stop(); return }
        let t = l.targetTimestamp
        if let s = lastShown, s != current { anchor = nil }   // the slider moved while playing
        if maxSpeed { show(current + 1, at: t); return }
        guard let a = anchor else { anchor = (t, current); lastShown = current; return }
        show(a.frame + Int(((t - a.time) * speed).rounded(.down)), at: t)
    }

    private func runTimer() async {
        let clock = ContinuousClock()
        let origin = clock.now
        func now() -> Double {
            let d = origin.duration(to: clock.now)
            return Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
        }
        while !Task.isCancelled, let e = editor, e.mdPlaying {
            let t = now()
            if let s = lastShown, s != current { anchor = nil }
            if maxSpeed {
                guard show(current + 1, at: t) else { return }
                await Task.yield()   // let the frame draw and events through
                continue
            }
            guard let a = anchor else { anchor = (t, current); lastShown = current; continue }
            let due = a.frame + Int(((t - a.time) * speed).rounded(.down))
            guard show(due, at: t) else { return }
            // Sleep until the next frame is due (counted from the anchor, which a wrap to frame 1 resets).
            let a2 = anchor ?? a
            let shown = lastShown ?? a2.frame
            let next = a2.time + Double(shown - a2.frame + 1) / speed - now()
            try? await Task.sleep(for: .seconds(max(0.0005, next)), tolerance: .zero)
        }
        timer = nil
    }
}

/// `VIBEVIEW_MDRATE=1`: frames actually shown per second, to stderr (performance checks).
@MainActor
enum MDRateProbe {
    static let enabled = ProcessInfo.processInfo.environment["VIBEVIEW_MDRATE"] != nil
    private static var n = 0
    private static var t = Date()
    static func count() {
        n += 1
        let d = Date().timeIntervalSince(t)
        if d >= 1 {
            let visible = NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) && !($0 is NSPanel) }
            FileHandle.standardError.write(Data(String(format: "MDRATE %.1f%@\n", Double(n) / d, visible ? "" : " (window hidden)").utf8))
            n = 0; t = Date()
        }
    }
}
