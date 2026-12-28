import Foundation

extension URLSession {
    /// `data(for:)` under the name the shared lookup code uses (the Windows branch wraps the completion API here).
    func portableData(for request: URLRequest) async throws -> (Data, URLResponse) {
        try OnlineAccess.check()
        return try await data(for: request)
    }
}
