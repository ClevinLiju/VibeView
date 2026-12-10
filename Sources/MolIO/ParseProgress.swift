import Foundation

/// How far a file read has got, and a way to stop it. The app binds one with `ParseProgress.$current.withValue` around
/// a background read; the big line readers (ORCA, Gaussian, Q-Chem, NWChem, printed orbitals) call `step` in their
/// main loops. Without a bound progress `step` does nothing, so every other caller is unaffected.
public final class ParseProgress: @unchecked Sendable {
    @TaskLocal public static var current: ParseProgress?

    private let lock = NSLock()
    private var done = 0.0
    private var cancelled = false
    /// Part of the whole read that the running phase covers.
    private var span: ClosedRange<Double> = 0...1
    /// Next line index worth reporting (so the lock is taken about 200 times per loop, not once per line).
    private var nextReport = 0

    public init() {}

    /// 0…1, never going back.
    public var fraction: Double { lock.withLock { done } }
    public var isCancelled: Bool { lock.withLock { cancelled } }
    public func cancel() { lock.withLock { cancelled = true } }

    /// Runs `body` as the part `part` (0…1) of the running phase: one read that parses the text twice (ORCA output,
    /// then its printed orbitals) gives each pass its own share of the bar.
    public static func phase<T>(_ part: ClosedRange<Double>, _ body: () throws -> T) rethrows -> T {
        guard let p = current else { return try body() }
        let outer: ClosedRange<Double> = p.lock.withLock {
            let o = p.span
            let w = o.upperBound - o.lowerBound
            p.span = (o.lowerBound + w * part.lowerBound)...(o.lowerBound + w * part.upperBound)
            p.nextReport = 0
            return o
        }
        defer {
            p.lock.withLock {
                p.done = max(p.done, p.span.upperBound)
                p.span = outer
                p.nextReport = 0
            }
        }
        return try body()
    }

    /// Line `i` of `n` reached. Throws `CancellationError` once the read was cancelled.
    @inline(__always)
    public static func step(_ i: Int, of n: Int) throws {
        guard let p = current else { return }
        try p.report(i, of: n)
    }

    private func report(_ i: Int, of n: Int) throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw CancellationError() }
        guard i >= nextReport, n > 0 else { return }
        nextReport = i + max(n / 200, 1)
        let f = min(max(Double(i) / Double(n), 0), 1)
        done = max(done, span.lowerBound + (span.upperBound - span.lowerBound) * f)
    }
}
