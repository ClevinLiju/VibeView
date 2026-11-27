import Foundation
import simd
import MolCore

/// Plays a normal mode on the GPU: the atom/bond instances carry per-atom displacement vectors and the shaders add
/// `amplitude · sin(phase) · d`. Overlays (labels, measurements, halos) follow on the CPU each frame.
/// `tick(time:)` poses explicitly (exports): the phase is held there until `resume()` or the next `play`.
@MainActor public final class VibrationAnimator {
    unowned let renderer: MoleculeRenderer
    public var amplitude: Double = 0.5 { didSet { if amplitude != oldValue { renderer.rebuildOverlays() } } }
    public var cyclesPerSecond: Double = 1.0
    public private(set) var mode: NormalMode?
    public private(set) var isPlaying = false
    public var isPaused = false
    /// True while the GPU path is active (always, when playing).
    public var isGPUActive: Bool { isPlaying }
    private var phase = 0.0
    private var heldPhase: Double?

    init(renderer: MoleculeRenderer) { self.renderer = renderer }

    var isAnimating: Bool { isPlaying && !isPaused && heldPhase == nil }

    /// Displacement vectors on the GPU instances (nil when not playing).
    var gpuDisplacements: [Vec3]? {
        guard isPlaying, let m = mode, m.displacements.count == renderer.molecule.atoms.count else { return nil }
        return m.displacements
    }
    /// Current scalar factor applied to the displacements.
    var gpuScale: Double { isPlaying ? amplitude * sin(heldPhase ?? phase) : 0 }
    /// Per-atom offsets as drawn right now.
    var currentDisplacement: [Vec3]? {
        guard let d = gpuDisplacements else { return nil }
        let f = gpuScale
        return d.map { $0 * f }
    }

    public func play(_ mode: NormalMode) {
        guard mode.displacements.count == renderer.molecule.atoms.count else { return }
        self.mode = mode
        isPlaying = true; isPaused = false; heldPhase = nil; phase = 0
        renderer.rebuildGeometry()
        renderer.rebuildOverlays()
        renderer.onNeedsFrames?()
    }
    public func pause() { isPaused = true }
    public func resume() { isPaused = false; heldPhase = nil; renderer.onNeedsFrames?() }
    public func stop() {
        guard isPlaying else { return }
        isPlaying = false; mode = nil; heldPhase = nil
        renderer.rebuildGeometry()
        renderer.rebuildOverlays()
    }

    /// Pose at absolute time `time` seconds (holds the phase).
    public func tick(time: TimeInterval) {
        heldPhase = 2 * .pi * cyclesPerSecond * time
        renderer.linesDirty = true; renderer.highlightsDirty = true
        renderer.requestDisplay()
    }

    func advance(by dt: Double) {
        phase += 2 * .pi * cyclesPerSecond * dt
        if phase > 2 * .pi * 1000 { phase = phase.truncatingRemainder(dividingBy: 2 * .pi) }
        let needsOverlay = renderer.options.labelMode != .none || !renderer.options.measurements.isEmpty
            || !renderer.selection.isEmpty || renderer.hovered != .none || renderer.options.showHydrogenBonds
        if needsOverlay {
            renderer.linesDirty = true
            if !renderer.options.measurements.isEmpty, let cb = renderer.onMeasurementValues { cb(renderer.measurementValues()) }
        }
    }

    func layersRebuilt() {}
    func positionsChangedExternally() {}
}

/// Steps or plays a list of frames (optimization, scan, trajectory), interpolating poses between frames.
@MainActor public final class TrajectoryPlayer {
    unowned let renderer: MoleculeRenderer
    public private(set) var frames: [Molecule] = []
    public private(set) var currentFrame = 0
    public var framesPerSecond: Double = 10
    public var loops = true
    public private(set) var isPlaying = false
    public var onFrameChange: ((Int) -> Void)?
    public var interpolates = true
    public private(set) var playhead: Double = 0

    init(renderer: MoleculeRenderer) { self.renderer = renderer }

    public func load(_ frames: [Molecule]) {
        pause()
        self.frames = frames
        currentFrame = 0
        if !frames.isEmpty { show(frame: 0) }
    }

    public func show(frame: Int) {
        guard !frames.isEmpty else { return }
        let i = max(0, min(frames.count - 1, frame))
        currentFrame = i
        playhead = Double(i)
        let f = frames[i]
        let cur = renderer.molecule
        let same = f.atoms.count == cur.atoms.count && f.bonds == cur.bonds
            && zip(f.atoms, cur.atoms).allSatisfy { $0.atomicNumber == $1.atomicNumber }
        if same { renderer.updatePositions(f.atoms.map(\.position)) } else { renderer.setMolecule(f, fitCamera: false) }
        onFrameChange?(i)
    }

    public func step(_ delta: Int) { show(frame: currentFrame + delta) }

    public func show(position: Double) {
        guard !frames.isEmpty, position.isFinite else { return }
        let p = max(0, min(Double(frames.count - 1), position))
        let i = Int(p.rounded(.down)), j = min(frames.count - 1, i + 1), t = p - Double(i)
        let a = frames[i], b = frames[j]
        let cur = renderer.molecule
        let compatible = a.atoms.count == b.atoms.count && a.atoms.count == cur.atoms.count && a.bonds == cur.bonds
            && zip(a.atoms, cur.atoms).allSatisfy { $0.atomicNumber == $1.atomicNumber }
        guard compatible, t > 1e-9 else {
            let k = Int(p.rounded()); if k != currentFrame || !compatible { show(frame: k) }; playhead = p; return
        }
        renderer.updatePositions(zip(a.atoms, b.atoms).map { $0.position + ($1.position - $0.position) * t })
        playhead = p
        if i != currentFrame { currentFrame = i; onFrameChange?(i) }
    }

    public func advance(by dt: TimeInterval) {
        guard frames.count > 1 else { return }
        var p = playhead + dt * framesPerSecond
        let last = Double(frames.count - 1)
        if p > last {
            if loops { p = p.truncatingRemainder(dividingBy: last + 1); if p > last { p = 0 } }
            else { p = last; isPlaying = false }
        }
        if interpolates { show(position: p) } else { let k = Int(p); if k != currentFrame { show(frame: k) }; playhead = p }
    }

    public func advance() { advance(by: 1 / max(framesPerSecond, 0.1)) }

    public func play() {
        guard frames.count > 1 else { return }
        isPlaying = true
        renderer.onNeedsFrames?()
    }
    public func pause() { isPlaying = false }
}
