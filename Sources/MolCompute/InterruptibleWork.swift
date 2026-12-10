import Foundation

/// Runs work that something else may make pointless while it runs, such as a SURFF relaxation of a structure the
/// user has edited since. Auto-optimise uses it so an edit stops the run instead of waiting for it.
public enum InterruptibleWork {
    /// `work`'s result, or nil if `shouldStop` turned true first. The work is then cancelled, which kills a program
    /// it started through ProgramRunner. `shouldStop` is asked every `interval` seconds; cancelling the calling task
    /// cancels the work too, and errors from the work are rethrown.
    public static func run<T: Sendable>(checkingEvery interval: TimeInterval = 0.1,
                                        stopWhen shouldStop: @escaping @Sendable () async -> Bool,
                                        _ work: @escaping @Sendable () async throws -> T) async throws -> T? {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await work() }
            group.addTask {
                while !Task.isCancelled, await !shouldStop() {
                    try? await Task.sleep(nanoseconds: UInt64(max(interval, 0.01) * 1e9))
                }
                return nil
            }
            // Whichever finishes first decides; the other is cancelled (and its outcome dropped) on the way out.
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }
}
