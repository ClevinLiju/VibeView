import Foundation
import simd
import MolCore

// Platform-neutral camera math and state (shared by the SceneKit and OpenGL renderers).

public enum StandardView: String, Sendable, CaseIterable { case front, back, left, right, top, bottom, alongX, alongY, alongZ }

/// Pure camera math (no SceneKit objects), testable from checks.
public enum CameraMath {
    /// Distance from the sphere center so that a sphere of `radius * margin` fits inside both the vertical
    /// FOV and the horizontal FOV implied by `aspect` (width / height).
    public static func fitDistance(radius: Double, verticalFOVDegrees: Double, aspect: Double, margin: Double = 1.12) -> Double {
        let v = degToRad(max(1, min(170, verticalFOVDegrees))) / 2
        let a = aspect.isFinite && aspect > 1e-6 ? aspect : 1
        let h = atan(tan(v) * a)
        return radius * margin / sin(min(v, h))
    }
    /// Camera orientation (camera looks along its local -z, up is +y) for a standard view.
    /// front: eye on +z; right: eye on +x; top: eye on +y (screen up = -z). alongX/Y/Z view down the
    /// axis from its positive side (identical to right/top/front).
    public static func orientation(for v: StandardView) -> simd_quatd {
        func q(_ deg: Double, _ axis: Vec3) -> simd_quatd { simd_quatd(angle: degToRad(deg), axis: axis) }
        switch v {
        case .front, .alongZ: return simd_quatd(angle: 0, axis: Vec3(0, 1, 0))
        case .back: return q(180, Vec3(0, 1, 0))
        case .right, .alongX: return q(90, Vec3(0, 1, 0))
        case .left: return q(-90, Vec3(0, 1, 0))
        case .top, .alongY: return q(-90, Vec3(1, 0, 0))
        case .bottom: return q(90, Vec3(1, 0, 0))
        }
    }
    public static func lookDirection(_ q: simd_quatd) -> Vec3 { q.act(Vec3(0, 0, -1)) }
    public static func upVector(_ q: simd_quatd) -> Vec3 { q.act(Vec3(0, 1, 0)) }
    public static func rightVector(_ q: simd_quatd) -> Vec3 { q.act(Vec3(1, 0, 0)) }
}

/// Serializable camera pose.
public struct CameraState: Codable, Equatable, Sendable {
    public var target: Vec3
    public var distance: Double
    /// Quaternion as (ix, iy, iz, r).
    public var orientation: SIMD4<Double>
    public var orthographicScale: Double
    public var sceneRadius: Double
    public var projection: ProjectionMode
}
