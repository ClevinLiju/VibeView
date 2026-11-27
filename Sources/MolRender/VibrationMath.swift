import Foundation
import MolCore

// Platform-neutral vibration math (shared by the SceneKit and OpenGL renderers).

public enum VibrationMath {
    /// base + amplitude * sin(phase) * displacement. Returns `base` unchanged on a count mismatch.
    public static func displaced(base: [Vec3], mode: NormalMode, amplitude: Double, phase: Double) -> [Vec3] {
        guard base.count == mode.displacements.count else { return base }
        let f = amplitude * sin(phase)
        return zip(base, mode.displacements).map { $0 + f * $1 }
    }
}
