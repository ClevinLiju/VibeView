import Foundation
import simd
import MolCore

/// Orbit camera for the OpenGL renderer: same behaviour and public API as the macOS (SceneKit) CameraController,
/// but it produces view/projection matrices instead of moving an SCNNode. Animation and inertia advance from the
/// view's frame clock (`advanceAnimation(by:)`), requested through `onNeedsFrames`.
@MainActor public final class CameraController {
    public var projection: ProjectionMode = .perspective {
        didSet {
            guard projection != oldValue else { return }
            let t = tanHalfFOV
            if projection == .orthographic { orthoScale = max(Self.minScale, distance * t) }
            else { distance = min(Self.maxDistance, max(Self.minDistance, orthoScale / t)) }
            apply()
        }
    }
    public private(set) var target: Vec3 = .zero
    public private(set) var distance: Double = 20
    public var orthographicScale: Double { orthoScale }
    public private(set) var orientation = simd_quatd(angle: 0, axis: Vec3(0, 1, 0))
    public private(set) var sceneRadius: Double = 5
    public var onChange: (() -> Void)?
    /// Called when an animation or inertia starts and needs per-frame `advanceAnimation(by:)` calls.
    public var onNeedsFrames: (() -> Void)?
    public var aspectProvider: (() -> Double)?
    /// Bounding sphere radius × margin fits the view (room around the structure for the floating controls; 0.5.2).
    public var fitMargin: Double = 1.4
    public var orbitSensitivity: Double = 0.01
    public var animationDuration: TimeInterval = 0.3
    /// Vertical field of view in degrees (SceneKit's default).
    public var fieldOfView: Double = 60
    /// Slab clipping (Å around the target); nil = default clip planes.
    public var slabNear: Double? { didSet { if slabNear != oldValue { apply() } } }
    public var slabFar: Double? { didSet { if slabFar != oldValue { apply() } } }

    private var orthoScale: Double = 7
    static let minDistance = 0.3, maxDistance = 1e4, minScale = 0.05

    public init() {
        orthoScale = distance * tanHalfFOV
    }

    private var tanHalfFOV: Double { tan(degToRad(max(1, min(170, fieldOfView))) / 2) }

    public var eye: Vec3 { target + orientation.act(Vec3(0, 0, distance)) }
    public var lookDirection: Vec3 { CameraMath.lookDirection(orientation) }
    public var upVector: Vec3 { CameraMath.upVector(orientation) }
    public var rightVector: Vec3 { CameraMath.rightVector(orientation) }

    // MARK: Clip planes and matrices

    /// Near/far distances along the view direction.
    public var clipPlanes: (near: Double, far: Double) {
        var near = max(0.02, distance - sceneRadius * 3), far = distance + sceneRadius * 4 + 10
        if projection == .orthographic { near = max(0.02, distance - sceneRadius * 4 - 10) }
        if let n = slabNear { near = max(0.01, distance - n) }
        if let f = slabFar { far = max(near + 0.01, distance + f) }
        return (near, far)
    }

    func viewMatrix() -> Mat4 {
        Mat4.view(right: rightVector, up: upVector, back: -lookDirection, eye: eye)
    }

    func projectionMatrix(aspect: Double, fovScale: Double = 1) -> Mat4 {
        let (n, f) = clipPlanes
        let a = aspect.isFinite && aspect > 1e-6 ? aspect : 1
        if projection == .orthographic {
            let hh = orthoScale * fovScale
            return Mat4.orthographic(halfWidth: hh * a, halfHeight: hh, near: n, far: f)
        }
        let fov = 2 * atan(tanHalfFOV * fovScale)
        return Mat4.perspective(fovY: fov, aspect: a, near: n, far: f)
    }

    // MARK: Moves

    /// Drag deltas in view points (dy > 0 is a drag downwards, as on macOS).
    public func orbit(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return }
        cancelMotion()
        orbitImpl(dx: dx, dy: dy)
    }
    private func orbitImpl(dx: Double, dy: Double) {
        let qy = simd_quatd(angle: -dx * orbitSensitivity, axis: Vec3(0, 1, 0))
        let qx = simd_quatd(angle: -dy * orbitSensitivity, axis: Vec3(1, 0, 0))
        orientation = simd_normalize(orientation * qy * qx)
        apply()
    }

    public func pan(dx: Double, dy: Double, viewSize: CGSize) {
        guard dx.isFinite, dy.isFinite, viewSize.height > 0 else { return }
        cancelMotion()
        panImpl(dx: dx, dy: dy, viewSize: viewSize)
    }
    private func panImpl(dx: Double, dy: Double, viewSize: CGSize) {
        let halfH = projection == .orthographic ? orthoScale : distance * tanHalfFOV
        let upp = 2 * halfH / Double(viewSize.height)
        target += -rightVector * (dx * upp) + upVector * (dy * upp)
        apply()
    }

    /// factor > 1 zooms in.
    public func zoom(by factor: Double) {
        guard factor.isFinite, factor > 1e-6 else { return }
        cancelMotion()
        if projection == .orthographic {
            orthoScale = min(Self.maxDistance, max(Self.minScale, orthoScale / factor))
        } else {
            distance = min(Self.maxDistance, max(Self.minDistance, distance / factor))
        }
        apply()
    }

    public func roll(radians: Double) {
        guard radians.isFinite, radians != 0 else { return }
        cancelMotion()
        orientation = simd_normalize(orientation * simd_quatd(angle: -radians, axis: Vec3(0, 0, 1)))
        apply()
    }

    public func fit(center: Vec3, radius: Double, animated: Bool = false) {
        cancelMotion()
        let r = max(radius, 0.1)
        let aspect = max(0.05, aspectProvider?() ?? 1)
        let from = state
        target = center
        sceneRadius = r
        distance = min(Self.maxDistance, CameraMath.fitDistance(radius: r, verticalFOVDegrees: fieldOfView, aspect: aspect, margin: fitMargin))
        if projection == .orthographic {
            orthoScale = max(Self.minScale, r * fitMargin * max(1, 1 / aspect))
        } else {
            orthoScale = max(Self.minScale, distance * tanHalfFOV)
        }
        if animated && animationDuration > 0 {
            let to = state
            state = from
            animate(to: to, duration: animationDuration)
        } else { apply() }
    }

    public func setStandardView(_ v: StandardView, animated: Bool = false) {
        var to = state
        let q = CameraMath.orientation(for: v)
        to.orientation = SIMD4(q.vector.x, q.vector.y, q.vector.z, q.vector.w)
        setState(to, animated: animated)
    }

    public func setState(_ s: CameraState, animated: Bool = false) {
        if animated && animationDuration > 0 { animate(to: s, duration: animationDuration) }
        else { cancelMotion(); state = s }
    }

    // MARK: Animation & inertia

    public var inertiaEnabled = true
    public private(set) var isAnimating = false
    public var isInertiaActive: Bool { orbitVel != .zero || panVel != .zero }
    /// True while the camera wants frames (animation or inertia).
    public var needsFrames: Bool { isAnimating || isInertiaActive }
    private var animFrom: CameraState?
    private var animTo: CameraState?
    private var animElapsed = 0.0, animLength = 0.35
    private var orbitVel = SIMD2<Double>.zero
    private var panVel = SIMD2<Double>.zero
    private var panViewSize = CGSize(width: 800, height: 600)
    static let inertiaTau = 0.3, inertiaStop = 8.0

    public func animate(to s: CameraState, duration: TimeInterval = 0.35) {
        cancelMotion()
        guard duration > 0 else { state = s; return }
        animFrom = state; animTo = s
        animElapsed = 0; animLength = duration
        isAnimating = true
        onNeedsFrames?()
    }

    public func startInertia(orbitVelocity v: SIMD2<Double>) {
        guard inertiaEnabled, v.x.isFinite, v.y.isFinite, simd_length(v) > Self.inertiaStop else { return }
        cancelMotion(); orbitVel = v; onNeedsFrames?()
    }
    public func startPanInertia(velocity v: SIMD2<Double>, viewSize: CGSize) {
        guard inertiaEnabled, v.x.isFinite, v.y.isFinite, simd_length(v) > Self.inertiaStop, viewSize.height > 0 else { return }
        cancelMotion(); panVel = v; panViewSize = viewSize; onNeedsFrames?()
    }
    public func stopInertia() { orbitVel = .zero; panVel = .zero }
    public func cancelMotion() {
        isAnimating = false; animFrom = nil; animTo = nil
        orbitVel = .zero; panVel = .zero
    }

    public func advanceAnimation(by dt: TimeInterval) {
        guard dt > 0, dt.isFinite else { return }
        if isAnimating, let a = animFrom, let b = animTo {
            animElapsed += dt
            let u = min(1, animElapsed / animLength)
            if u >= 1 { isAnimating = false; animFrom = nil; animTo = nil; state = b }
            else {
                let e = u * u * (3 - 2 * u)
                state = Self.interpolate(a, b, e)
            }
        }
        if orbitVel != .zero {
            orbitImpl(dx: orbitVel.x * dt, dy: orbitVel.y * dt)
            orbitVel *= exp(-dt / Self.inertiaTau)
            if simd_length(orbitVel) < Self.inertiaStop { orbitVel = .zero }
        }
        if panVel != .zero {
            panImpl(dx: panVel.x * dt, dy: panVel.y * dt, viewSize: panViewSize)
            panVel *= exp(-dt / Self.inertiaTau)
            if simd_length(panVel) < Self.inertiaStop { panVel = .zero }
        }
    }

    static func interpolate(_ a: CameraState, _ b: CameraState, _ e: Double) -> CameraState {
        var s = b
        let qa = simd_quatd(ix: a.orientation.x, iy: a.orientation.y, iz: a.orientation.z, r: a.orientation.w)
        var qb = simd_quatd(ix: b.orientation.x, iy: b.orientation.y, iz: b.orientation.z, r: b.orientation.w)
        if simd_dot(qa.vector, qb.vector) < 0 { qb = simd_quatd(vector: -qb.vector) }
        let q = simd_normalize(simd_slerp(qa, qb, e))
        s.orientation = SIMD4(q.vector.x, q.vector.y, q.vector.z, q.vector.w)
        s.target = a.target + (b.target - a.target) * e
        s.distance = a.distance * pow(b.distance / a.distance, e)
        s.orthographicScale = a.orthographicScale * pow(b.orthographicScale / a.orthographicScale, e)
        s.sceneRadius = a.sceneRadius + (b.sceneRadius - a.sceneRadius) * e
        s.projection = a.projection == b.projection ? b.projection : (e < 1 ? a.projection : b.projection)
        return s
    }

    public func reset() {
        cancelMotion()
        orientation = CameraMath.orientation(for: .front)
        target = .zero; distance = 20; sceneRadius = 5
        orthoScale = distance * tanHalfFOV
        apply()
    }

    // MARK: State

    public var state: CameraState {
        get {
            let v = orientation.vector
            return CameraState(target: target, distance: distance, orientation: SIMD4(v.x, v.y, v.z, v.w),
                               orthographicScale: orthoScale, sceneRadius: sceneRadius, projection: projection)
        }
        set {
            let o = newValue.orientation
            var q = simd_quatd(ix: o.x, iy: o.y, iz: o.z, r: o.w)
            if simd_length(q.vector) < 1e-9 { q = simd_quatd(angle: 0, axis: Vec3(0, 1, 0)) }
            orientation = simd_normalize(q)
            target = newValue.target
            distance = min(Self.maxDistance, max(Self.minDistance, newValue.distance))
            orthoScale = max(Self.minScale, newValue.orthographicScale)
            sceneRadius = max(0.1, newValue.sceneRadius)
            let p = newValue.projection
            if p != projection {
                let saved = (distance, orthoScale)
                projection = p
                distance = saved.0; orthoScale = saved.1
            }
            apply()
        }
    }

    private func apply() { onChange?() }
}
