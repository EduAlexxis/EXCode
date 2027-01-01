import Foundation
import Perception

/// The GitHub account: who is signed in, and what EXCode asks of GitHub. The token stays in the keychain, where Git
/// looks for it too, so fetching and pushing to github.com need no second sign-in.
@MainActor @Perceptible
final class GitHub {
    static let shared = GitHub()
    nonisolated static let host = "github.com"
    /// EXCode as GitHub knows it, an OAuth app with the device flow on. Public by design: there is no secret.
    private static let clientID = "Ov23liu5noEuRNvnK540"

    /// What GitHub hands out to sign in with: a code to type on its page, and what to ask about it with.
    struct DeviceCode: Decodable, Sendable {
        let device_code: String
        let user_code: String
        let verification_uri: URL
        let expires_in: Int
        let interval: Int
    }

    struct User: Codable, Equatable, Sendable {
        /// Missing from a sign-in saved before it was kept.
        var id: Int?
        let login: String
        let name: String?
        let avatar_url: URL?
    }

    struct Repository: Codable, Identifiable, Equatable, Sendable {
        let id: Int
        let name: String
        let full_name: String
        let clone_url: URL
        let description: String?
        let language: String?
        let pushed_at: Date?
        let fork: Bool
        let isPrivate: Bool

        enum CodingKeys: String, CodingKey {
            case id, name, full_name, clone_url, description, language, pushed_at, fork
            case isPrivate = "private"
        }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private(set) var user: User?
    private(set) var repositories: [Repository]?
    private(set) var failure: String?
    private(set) var isLoading = false

    private static let userKey = "github.user"

    private init() {
        if GitCredentials.load(for: Self.host) != nil {
            user = UserDefaults.standard.data(forKey: Self.userKey).flatMap { try? JSONDecoder().decode(User.self, from: $0) }
            // Also finds out early that a sign-in was withdrawn on GitHub.
            Task { await refreshUser() }
        }
    }

    /// The start of signing in.
    func deviceCode() async throws -> DeviceCode {
        try await Self.ask("device/code", ["scope": "repo read:user"])
    }

    /// Asks GitHub every few seconds whether the code has been approved, and signs in once it has.
    func signIn(with code: DeviceCode) async throws {
        struct Answer: Decodable {
            let access_token: String?
            let error: String?
            let error_description: String?
        }
        let deadline = Date.now.addingTimeInterval(TimeInterval(code.expires_in))
        var interval = code.interval
        while Date.now < deadline {
            try await Task.sleep(for: .seconds(interval))
            let answer: Answer
            do {
                answer = try await Self.ask("oauth/access_token", [
                    "device_code": code.device_code, "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                ])
            } catch is URLError {
                // The connection can drop while Safari is in front. The next round asks again.
                try Task.checkCancellation()
                continue
            }
            if let token = answer.access_token { return try await signIn(token: token) }
            switch answer.error {
            case "authorization_pending": continue
            case "slow_down": interval += 5
            case "access_denied": throw Failure(errorDescription: "The sign-in was cancelled on GitHub.")
            case "expired_token": throw Failure(errorDescription: "The code ran out. Get a new one.")
            default: throw Failure(errorDescription: answer.error_description ?? "GitHub refused the sign-in.")
            }
        }
        throw Failure(errorDescription: "The code ran out. Get a new one.")
    }

    /// GitHub's sign-in addresses, which are apart from the rest of its API.
    private static func ask<Value: Decodable>(_ path: String, _ fields: [String: String]) async throws -> Value {
        var request = URLRequest(url: URL(string: "https://github.com/login/\(path)")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: fields.merging(["client_id": clientID]) { a, _ in a })
        let (data, response) = try await URLSession.shared.data(for: request)
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw Failure(errorDescription: "GitHub answered with an error (\(status)).")
        }
    }

    /// Checks the token with GitHub and remembers it.
    private func signIn(token: String) async throws {
        let found: User = try await Self.request("user", token: token)
        GitCredentials.save(.init(user: found.login, token: token), for: Self.host)
        UserDefaults.standard.set(try? JSONEncoder().encode(found), forKey: Self.userKey)
        user = found
        repositories = nil
        failure = nil
    }

    /// Asks GitHub whether the saved sign-in still works, and forgets it if not. False when there is none left.
    func checkSignIn() async -> Bool {
        await refreshUser()
        return token != nil
    }

    private func refreshUser() async {
        guard let token, let found: User = try? await Self.request("user", token: token) else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(found), forKey: Self.userKey)
        user = found
    }

    func signOut() {
        GitCredentials.save(.init(user: "", token: ""), for: Self.host)
        UserDefaults.standard.removeObject(forKey: Self.userKey)
        user = nil
        repositories = nil
        failure = nil
    }

    /// The account's repositories, the ones worked on last first.
    func loadRepositories() async {
        guard let token, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            var all: [Repository] = []
            for page in 1...5 {
                let found: [Repository] = try await Self.request("user/repos?sort=pushed&per_page=100&page=\(page)", token: token)
                all += found
                if found.count < 100 { break }
            }
            repositories = all
            failure = nil
        } catch {
            if !(error is CancellationError) { failure = error.localizedDescription }
        }
    }

    func createRepository(named name: String, isPrivate: Bool) async throws -> Repository {
        guard let token else { throw Failure(errorDescription: "Sign in to GitHub first.") }
        let body = try JSONSerialization.data(withJSONObject: ["name": name, "private": isPrivate])
        let made: Repository = try await Self.request("user/repos", token: token, body: body)
        // On the list at once, ahead of GitHub's own word on it.
        repositories?.insert(made, at: 0)
        return made
    }

    private var token: String? { GitCredentials.load(for: Self.host)?.token }

    private static func request<Value: Decodable>(_ path: String, token: String, body: Data? = nil) async throws -> Value {
        guard let url = URL(string: "https://api.github.com/\(path)") else { throw Failure(errorDescription: "Bad address.") }
        var request = URLRequest(url: url)
        // GitHub lets answers be kept for a minute, which would hide a repository that was only just made.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if status == 401 {
                // A token that was deleted or withdrawn. Forgetting it is what lets the sign-in be offered again.
                if token == shared.token { shared.signOut() }
                throw Failure(errorDescription: "GitHub no longer accepts this sign-in. Sign in again.")
            }
            let said = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let details = (said["errors"] as? [[String: Any]])?.compactMap { $0["message"] as? String }.joined(separator: " ")
            let message = [said["message"] as? String, details].compactMap(\.self).joined(separator: " ")
            throw Failure(errorDescription: message.isEmpty ? "GitHub answered with an error (\(status))." : message)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Value.self, from: data)
    }
}
