import Foundation
import SwiftGitX

/// Clones repositories over HTTP(S), private ones with the token saved for their server. SSH isn't supported.
enum RepositoryCloner {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func remoteURL(from text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace),
              let url = URL(string: text),
              ["https", "http"].contains(url.scheme?.lowercased()),
              url.host()?.isEmpty == false,
              folderName(for: url) != nil
        else { return nil }
        return url
    }

    static func folderName(for url: URL) -> String? {
        var name = url.lastPathComponent
        if name.hasSuffix(".git") { name.removeLast(4) }
        return ["", ".", "..", "/"].contains(name) ? nil : name
    }

    /// The token saved for a server, only ever sent over an encrypted connection.
    private nonisolated static func credential(for remote: URL) -> GitRepository.Credential? {
        guard remote.scheme?.lowercased() == "https", let host = remote.host() else { return nil }
        return GitCredentials.load(for: host)
    }

    struct Branches {
        var names: [String]
        var defaultName: String?
    }

    /// Asks the server for its branches without downloading the repository.
    static func branches(of remote: URL) async throws -> Branches {
        var url = remote.appending(path: "info/refs")
        url.append(queryItems: [URLQueryItem(name: "service", value: "git-upload-pack")])
        var request = URLRequest(url: url)
        if let credential = credential(for: remote) {
            let basic = Data("\(credential.user):\(credential.token)".utf8).base64EncodedString()
            request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        }
        var (data, response) = try await URLSession.shared.data(for: request)
        // A withdrawn GitHub sign-in closes even public repositories. Without it they are open again.
        if (response as? HTTPURLResponse)?.statusCode == 401, remote.host() == GitHub.host,
           await !GitHub.shared.checkSignIn() {
            request.setValue(nil, forHTTPHeaderField: "Authorization")
            (data, response) = try await URLSession.shared.data(for: request)
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType == "application/x-git-upload-pack-advertisement"
        else { throw Failure(errorDescription: "Couldn’t read the branches. Check that it exists, and sign in under Settings › Accounts if it’s private.") }
        return parseBranches(data)
    }

    /// Reads Git's "pkt-line" format: four hex digits of length, then the payload.
    static func parseBranches(_ data: Data) -> Branches {
        var result = Branches(names: [])
        var rest = data[...]
        while rest.count >= 4, let length = Int(String(decoding: rest.prefix(4), as: UTF8.self), radix: 16) {
            guard length >= 4 else { rest = rest.dropFirst(4); continue }  // flush packet
            guard length <= rest.count else { break }
            let line = String(decoding: rest.prefix(length).dropFirst(4), as: UTF8.self)
            rest = rest.dropFirst(length)

            // The first ref line also lists capabilities after a NUL byte.
            let parts = line.split(separator: "\0", maxSplits: 1)
            if parts.count > 1,
               let head = parts[1].split(separator: " ").first(where: { $0.hasPrefix("symref=HEAD:refs/heads/") }) {
                result.defaultName = String(head.dropFirst("symref=HEAD:refs/heads/".count))
            }
            let fields = (parts.first ?? "").split(whereSeparator: \.isWhitespace)
            if fields.count == 2, fields[1].hasPrefix("refs/heads/") {
                result.names.append(String(fields[1].dropFirst("refs/heads/".count)))
            }
        }
        result.names.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return result
    }

    /// Returns the new folder. A failed or cancelled clone leaves nothing behind.
    @concurrent
    static func clone(from remote: URL, into parent: URL, branch: String) async throws -> URL {
        let scoped = parent.startAccessingSecurityScopedResource()
        defer { if scoped { parent.stopAccessingSecurityScopedResource() } }

        guard let name = folderName(for: remote) else { throw Failure(errorDescription: "That URL has no repository name.") }
        let destination = parent.appending(path: name, directoryHint: .isDirectory)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw Failure(errorDescription: "A folder named “\(name)” already exists there.")
        }
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        do {
            if let credential = credential(for: remote) {
                try await GitRepository(folder: destination).clone(from: remote, credential: credential)
                if !branch.isEmpty {
                    try await GitRepository(folder: destination).switchBranch(to: "origin/\(branch)", fromServer: true)
                }
            } else {
                let repository = try await Repository.clone(from: remote, to: destination)
                if !branch.isEmpty {
                    let target = try repository.branch.get(named: "origin/\(branch)", type: .remote)
                    try repository.switch(to: target)
                }
            }
            try Task.checkCancellation()
        } catch {
            // Safe: this folder didn't exist before the clone started.
            try? FileManager.default.removeItem(at: destination)
            if let error = error as? SwiftGitXError { throw Failure(errorDescription: error.message) }
            throw error
        }
        return destination
    }
}
