import Foundation

/// A failure that already carries its message.
nonisolated struct EngineFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

nonisolated extension HTTPURLResponse {
    func requireSuccess() throws {
        guard (200 ..< 300).contains(statusCode) else {
            throw EngineFailure(message: "\(url?.host() ?? "The server"): HTTP \(statusCode)")
        }
    }
}
