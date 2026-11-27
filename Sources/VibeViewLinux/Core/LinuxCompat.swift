import Foundation
import MolRender

// Small shims so the platform-neutral macOS sources in Shared/ compile against the Linux modules.

/// CoreFoundation's clock.
@inline(__always) func CFAbsoluteTimeGetCurrent() -> Double { Date.timeIntervalSinceReferenceDate }

// TEMPORARY until MolRender/GL provides them (the SceneKit MoleculeRenderer has both).
extension MoleculeRenderer {
    /// Return freed heap pages to the system after large temporary allocations (no-op here).
    nonisolated static func releaseFreedMemory() {}
    /// Developer frame timing hook (VIBEVIEW_PERF): runs `f` on the next main-loop turn.
    func onNextFrame(_ f: @escaping @MainActor (TimeInterval) -> Void) { MainLoop.idle { f(0) } }
}
