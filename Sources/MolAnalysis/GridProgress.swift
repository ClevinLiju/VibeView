import Foundation

/// Progress of a long grid computation (orbital, density, surface), safe to update from worker threads and read
/// from the UI. `fraction` is nil until the work has said how much there is.
public final class GridProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var done = 0.0, total = 0.0
    private var stageBase = 0.0, stageSpan = 1.0
    private var cancelled = false
    public init() {}

    /// Work units of the current stage: `stage(…)` maps them into a part of the bar.
    public func begin(_ units: Int) { lock.lock(); total = Double(max(1, units)); done = 0; lock.unlock() }
    public func step(_ units: Int = 1) { lock.lock(); done += Double(units); lock.unlock() }
    /// For work in parts: the next part covers fractions `from`…`to` of the whole bar.
    public func stage(from: Double, to: Double, units: Int) {
        lock.lock(); stageBase = from; stageSpan = to - from; total = Double(max(1, units)); done = 0; lock.unlock()
    }
    public var fraction: Double? {
        lock.lock(); defer { lock.unlock() }
        guard total > 0 else { return nil }
        return min(1, stageBase + stageSpan * done / total)
    }
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}
