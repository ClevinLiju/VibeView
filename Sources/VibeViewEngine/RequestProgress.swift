import Foundation
import MolAnalysis

/// Progress of a long request (orbital grids, densities, surfaces), reported to the front end as
/// `request.progress` events `{id, fraction}` keyed by the request id, so the front end can show a progress bar
/// and offer Cancel (the generic `cancel` method). Cancelling the request also cancels the `GridProgress`.
enum RequestProgress {
    /// The id of the request the current task is answering (set by `Engine.handleLine`).
    @TaskLocal static var requestId: Int?
}

extension Engine {
    /// Runs `body` with a fresh `GridProgress`. While it runs, changes of `fraction` are sent as `request.progress`
    /// events (at most ~6 per second). The progress is cancelled when the request is.
    func withProgress<T>(_ body: (GridProgress) async throws -> T) async throws -> T {
        let p = GridProgress()
        guard let poller = progressPoller({ p.fraction }) else { return try await body(p) }
        defer { poller.cancel() }
        return try await withTaskCancellationHandler {
            try await body(p)
        } onCancel: {
            p.cancel()
        }
    }

    /// Sends `request.progress` events for the current request with the fraction `source` gives (polled about six
    /// times a second) until the returned task is cancelled; nil outside a request.
    func progressPoller(_ source: @escaping @Sendable () -> Double?) -> Task<Void, Never>? {
        guard let id = RequestProgress.requestId else { return nil }
        return Task.detached { [weak self] in
            var last = -1.0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                if Task.isCancelled { break }
                guard let f = source(), abs(f - last) >= 0.005 else { continue }
                last = f
                self?.notify("request.progress", ["id": .number(Double(id)), "fraction": .number((f * 1000).rounded() / 1000)])
            }
        }
    }
}
