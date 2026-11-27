import Foundation
import simd
import MolCore

/// Pointer state of the live view (drag mode, rubber band, lasso, selection move, release velocity).
@MainActor final class InteractionState {
    enum DragMode { case none, orbit, pan, box, lasso, move, rotateSelection }
    var downPoint: CGPoint?
    var lastPoint: CGPoint?
    var dragMode: DragMode = .none
    var button = 1
    var boxStart: CGPoint?, boxEnd: CGPoint?
    var lasso: [CGPoint] = []
    var moveStart: [Vec3]?
    var samples: [(t: Double, dx: Double, dy: Double)] = []
    var lastHover: (point: CGPoint, revision: Int)?
    static let clickSlop: CGFloat = 3

    func record(dx: Double, dy: Double) {
        samples.append((ProcessInfo.processInfo.systemUptime, dx, dy))
        if samples.count > 12 { samples.removeFirst(samples.count - 12) }
    }
    /// Release velocity (points/s) from drags in the last ~80 ms; zero if the pointer paused.
    func releaseVelocity() -> SIMD2<Double> {
        let t = ProcessInfo.processInfo.systemUptime
        let recent = samples.filter { t - $0.t <= 0.08 }
        defer { samples.removeAll() }
        guard let first = recent.first, let last = recent.last, last.t > first.t, t - last.t < 0.05 else { return .zero }
        let span = max(last.t - first.t, 1.0 / 60)
        return SIMD2(recent.reduce(0) { $0 + $1.dx }, recent.reduce(0) { $0 + $1.dy }) / span
    }
}

/// Mouse, touchpad and keyboard handling for the live view (same gestures as the macOS viewer):
/// - left drag: orbit (Pick tool: lasso; Shift tool: move selection, Alt = rotate it); shift-drag: rubber band;
///   shift+alt-drag: lasso; alt-drag / right / middle drag: pan
/// - click: pick (shift = add, Ctrl = toggle, double click = fragment); wheel: zoom; ctrl+wheel or pinch: zoom;
///   two-finger touchpad scroll: orbit (shift: pan)
/// - keys: F fit, 1/3/7 front/right/top (Ctrl = opposite), O ortho/perspective
extension MoleculeRenderer {
    /// Show a tooltip for the hovered atom/bond inside the overlay.
    public var showsHoverTooltip: Bool {
        get { hoverTooltipEnabled }
        set { hoverTooltipEnabled = newValue; requestDisplay() }
    }

    public func pointerDown(at p: CGPoint, button: Int, modifiers: PointerModifiers) {
        camera.cancelMotion()
        interaction.samples.removeAll()
        interaction.downPoint = p
        interaction.lastPoint = p
        interaction.button = button
        interaction.dragMode = button == 1 ? .none : .pan
    }

    public func pointerDragged(to p: CGPoint, modifiers m: PointerModifiers) {
        let st = interaction
        guard let d = st.downPoint, let last = st.lastPoint else { return }
        let dx = Double(p.x - last.x), dy = Double(p.y - last.y)
        st.lastPoint = p
        if st.dragMode == .none {
            guard hypot(p.x - d.x, p.y - d.y) > InteractionState.clickSlop else { st.lastPoint = last; return }
            switch dragTool {
            case .rotate:
                if m.contains(.shift) && m.contains(.option) { st.dragMode = .lasso; st.lasso = [d] }
                else if m.contains(.shift) { st.dragMode = .box; st.boxStart = d; st.boxEnd = d }
                else if m.contains(.option) { st.dragMode = .pan }
                else { st.dragMode = .orbit }
            case .boxSelect: st.dragMode = .box; st.boxStart = d; st.boxEnd = d
            case .lasso: st.dragMode = .lasso; st.lasso = [d]
            case .moveSelection:
                if beginMove() { st.dragMode = m.contains(.option) ? .rotateSelection : .move }
                else { st.dragMode = .orbit }
            }
        }
        if st.dragMode == .orbit || st.dragMode == .pan { st.record(dx: dx, dy: dy) }
        switch st.dragMode {
        case .orbit: camera.orbit(dx: dx, dy: dy)
        case .pan: camera.pan(dx: dx, dy: dy, viewSize: viewSize)
        case .box: st.boxEnd = p; requestDisplay()
        case .lasso: LassoMath.appendSample(&st.lasso, p); requestDisplay()
        case .move: dragMove(dx: dx, dy: -dy, rotate: false)
        case .rotateSelection: dragMove(dx: dx, dy: -dy, rotate: true)
        case .none: break
        }
    }

    public func pointerUp(at p: CGPoint, modifiers m: PointerModifiers, clickCount: Int) {
        let st = interaction
        defer { st.dragMode = .none; st.downPoint = nil; st.lastPoint = nil }
        switch st.dragMode {
        case .none: if st.button == 1 { click(at: p, modifiers: m, clickCount: clickCount) }
        case .box:
            if let s = st.boxStart {
                let rect = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(s.x - p.x), height: abs(s.y - p.y))
                let inside = atomsInViewRect(rect)
                onBoxSelect?(inside, m)
                if autoSelect {
                    var sel = selection
                    if m.contains(.command) { sel.subtract(inside) } else { sel.formUnion(inside) }
                    if sel != selection { selection = sel }
                }
            }
            st.boxStart = nil; st.boxEnd = nil; requestDisplay()
        case .lasso:
            LassoMath.appendSample(&st.lasso, p)
            let hit = LassoMath.atomsInPolygon(projected: projectedPickable(), polygon: st.lasso)
            onLassoSelect?(hit, m)
            if autoSelect {
                let mode = SelectionCombine.from(shift: m.contains(.shift), command: m.contains(.command),
                                                 option: m.contains(.option) && !m.contains(.shift))
                let sel = mode.apply(hit, to: selection)
                if sel != selection { selection = sel }
            }
            st.lasso = []; requestDisplay()
        case .move, .rotateSelection: endMove()
        case .orbit: camera.startInertia(orbitVelocity: st.releaseVelocity())
        case .pan: camera.startPanInertia(velocity: st.releaseVelocity(), viewSize: viewSize)
        }
    }

    public func pointerMoved(to p: CGPoint) {
        guard interaction.downPoint == nil else { return }
        if let l = interaction.lastHover, l.revision == hoverRevision, abs(l.point.x - p.x) < 0.5, abs(l.point.y - p.y) < 0.5 { return }
        interaction.lastHover = (p, hoverRevision)
        lastHoverLocation = p
        let t = pick(at: p)
        if t != hovered { hovered = t } else if t != .none { requestDisplay() }
    }

    public func pointerExited() {
        interaction.lastHover = nil
        lastHoverLocation = nil
        if hovered != .none { hovered = .none } else { requestDisplay() }
    }

    /// Mouse wheel (`precise` = touchpad / smooth scrolling deltas in points).
    public func scroll(dx: Double, dy: Double, precise: Bool, modifiers m: PointerModifiers) {
        if precise {
            if m.contains(.shift) { camera.pan(dx: -dx, dy: -dy, viewSize: viewSize) }
            else if m.contains(.command) { camera.zoom(by: exp(-dy * 0.01)) }
            else { camera.orbit(dx: -dx, dy: -dy) }
        } else {
            camera.zoom(by: exp(-dy * 0.1))
        }
    }

    /// Pinch: `factor` > 1 zooms in.
    public func magnify(by factor: Double) { camera.zoom(by: factor) }
    public func rotateGesture(radians: Double) { camera.roll(radians: radians) }

    /// Viewer keys; returns true when handled.
    @discardableResult
    public func key(_ ch: String, modifiers m: PointerModifiers) -> Bool {
        let opp = m.contains(.command)
        switch ch.lowercased() {
        case "f": fitToView(); return true
        case "1": camera.setStandardView(opp ? .back : .front, animated: true); return true
        case "3": camera.setStandardView(opp ? .left : .right, animated: true); return true
        case "7": camera.setStandardView(opp ? .bottom : .top, animated: true); return true
        case "o": options.projection = options.projection == .perspective ? .orthographic : .perspective; return true
        default: return false
        }
    }

    // MARK: Click and selection

    func click(at p: CGPoint, modifiers: PointerModifiers, clickCount: Int) {
        let target = pick(at: p)
        onPick?(PickEvent(target: target, modifiers: modifiers, clickCount: clickCount, location: p))
        guard autoSelect else { return }
        let shift = modifiers.contains(.shift), cmd = modifiers.contains(.command)
        var sel = selection
        let mol = molecule
        switch target {
        case .atom(let i):
            if clickCount >= 2 {
                if centerOnDoubleClick { centerOn(atom: i) }
                let frag = Set(mol.fragment(containing: i))
                if cmd { sel.formSymmetricDifference(frag.isSubset(of: sel) ? frag : frag.subtracting(sel)) }
                else if shift { sel.formUnion(frag) }
                else { sel = frag }
            } else if cmd {
                if sel.contains(i) { sel.remove(i) } else { sel.insert(i) }
            } else if shift { sel.insert(i) }
            else { sel = [i] }
        case .bond(let k):
            guard k < mol.bonds.count else { break }
            let pair: Set<Int> = [mol.bonds[k].a, mol.bonds[k].b]
            if cmd { if pair.isSubset(of: sel) { sel.subtract(pair) } else { sel.formUnion(pair) } }
            else if shift { sel.formUnion(pair) }
            else { sel = pair }
        case .none:
            if !shift && !cmd { sel = [] }
        }
        if sel != selection { selection = sel }
    }

    /// Simulated interactions (checks / automation).
    public func performClick(at point: CGPoint, modifiers: PointerModifiers = [], clickCount: Int = 1) {
        click(at: point, modifiers: modifiers, clickCount: clickCount)
    }
    public func performBoxSelect(from: CGPoint, to: CGPoint, modifiers: PointerModifiers = [.shift]) {
        pointerDown(at: from, button: 1, modifiers: modifiers)
        let saved = dragTool
        dragTool = .boxSelect
        pointerDragged(to: to, modifiers: modifiers)
        pointerUp(at: to, modifiers: modifiers, clickCount: 1)
        dragTool = saved
    }
    public func atomsInViewPolygon(_ polygon: [CGPoint]) -> Set<Int> {
        LassoMath.atomsInPolygon(projected: projectedPickable(), polygon: polygon)
    }
    /// Simulated lasso (view points): selects like a lasso drag with the given modifiers.
    public func performLassoSelect(_ points: [CGPoint], modifiers: PointerModifiers = []) {
        guard let f = points.first else { return }
        let st = interaction
        st.dragMode = .lasso; st.lasso = [f]
        for p in points.dropFirst() { LassoMath.appendSample(&st.lasso, p) }
        st.button = 1; st.downPoint = f; st.lastPoint = points.last
        pointerUp(at: points.last ?? f, modifiers: modifiers, clickCount: 1)
    }
    /// Simulated move-selection drag: translate by (dx, dy) points (rotate = true: rotate about the centroid).
    public func performSelectionDrag(dx: Double, dy: Double, rotate: Bool = false) {
        guard beginMove() else { return }
        dragMove(dx: dx, dy: dy, rotate: rotate)
        endMove()
    }
    public func performHover(at point: CGPoint?) { if let p = point { pointerMoved(to: p) } else { pointerExited() } }

    // MARK: Moving the selection

    func beginMove() -> Bool {
        let sel = selection.filter { $0 < molecule.atoms.count }
        guard !sel.isEmpty else { return false }
        interaction.moveStart = molecule.atoms.map(\.position)
        return true
    }
    func dragMove(dx: Double, dy: Double, rotate: Bool) {
        guard interaction.moveStart != nil else { return }
        var pos = molecule.atoms.map(\.position)
        let sel = selection
        if rotate {
            let r = SelectionMoveMath.dragRotation(dx: dx, dy: dy, right: camera.rightVector, up: camera.upVector)
            pos = SelectionMoveMath.rotate(pos, selection: sel, axis: r.axis, angle: r.angle)
        } else {
            let c = SelectionMoveMath.centroid(pos, selection: sel) ?? camera.target
            let depth = max(0.1, simd_dot(c - camera.eye, camera.lookDirection))
            let wpp = SelectionMoveMath.worldPerPoint(depth: depth, verticalFOVDegrees: camera.fieldOfView,
                                                      viewHeight: Double(viewSize.height), projection: camera.projection,
                                                      orthographicScale: camera.orthographicScale)
            pos = SelectionMoveMath.translate(pos, selection: sel, by: SelectionMoveMath.viewPlaneDelta(dx: dx, dy: dy, right: camera.rightVector, up: camera.upVector, worldPerPoint: wpp))
        }
        updatePositions(pos)
    }
    func endMove() {
        guard let before = interaction.moveStart else { return }
        interaction.moveStart = nil
        let after = molecule.atoms.map(\.position)
        if after != before { onSelectionMoved?(before, after) }
    }
}
