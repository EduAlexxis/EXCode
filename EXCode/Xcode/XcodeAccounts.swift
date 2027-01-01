// The portal commands are adapted from Swipterm's Darwin/XcodeDeveloperPortal.swift, Copyright (C) 2026 nekohasekai,
// GPLv3 or later. Changed for EXCode on 2026-12-29. See ThirdParty/SwiptermKit/NOTICE.md.

import Foundation
import SwiptermDarwin

nonisolated struct XcodeTeam: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case personal, developer, appStoreConnect }

    let id: String
    let name: String
    let role: String
    let kind: Kind

    var kindName: String {
        switch kind {
        case .personal: "Personal Team"
        case .developer: "Developer Team"
        case .appStoreConnect: "App Store Connect Team"
        }
    }
}

nonisolated struct XcodeCertificateList: Decodable, Sendable {
    struct CreationType: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
    }

    let items: [XcodeCertificate]
    let creationTypes: [CreationType]
    let warning: String?
}

nonisolated struct XcodeCertificate: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let type: String
    let typeName: String
    let name: String
    let creator: String
    let machine: String
    let issued: Date
    let expires: Date
    let installed: Bool
    let canRevoke: Bool
}

/// The accounts of the Xcode inside macOS, and what Apple's developer portal says about them.
nonisolated enum XcodeAccounts {
    /// Servers that describe a Mac to Apple, which signing in Xcode needs.
    private static let anisetteServers = [
        "ani.iloader.app", "ani3.stikstore.app", "mac-ani.jkcoxson.com", "new.ani.sidestore.io",
    ]

    /// The first of them that answers.
    static func reachableAnisetteServer() async -> String {
        for host in anisetteServers {
            var request = URLRequest(url: URL(string: "https://\(host)")!)
            request.timeoutInterval = 6
            if let (_, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 { return host }
        }
        return anisetteServers[0]
    }

    static func name(of username: String) -> String {
        (UserDefaults.standard.dictionary(forKey: "accountNames")?[username] as? String) ?? "Apple Account"
    }

    static func setName(_ name: String?, of username: String) {
        var names = UserDefaults.standard.dictionary(forKey: "accountNames") ?? [:]
        names[username] = name.flatMap { $0.isEmpty ? nil : $0 }
        UserDefaults.standard.set(names, forKey: "accountNames")
    }

    struct Count: Decodable, Sendable { let count: Int }
    struct Done: Decodable, Sendable {}

    /// Runs the helper program, which asks Xcode's own frameworks.
    @concurrent
    static func run<Response: Decodable & Sendable>(
        _ command: String, account: String, _ arguments: [String] = [], in runtime: DarwinRuntime
    ) async throws -> Response {
        let user = "dev"
        // Named in the log when a step fails, since the error alone often doesn't say which.
        var stage = "finding the account"
        do {
            guard let home = try await runtime.fileSystem.account(named: user)?.home,
                  let resource = Bundle.main.url(forResource: "XcodeAccounts", withExtension: "deflate")
            else { throw EngineFailure(message: "The account helper is missing.") }
            stage = "asking macOS for its folders"
            let temporary = try await runtime.run("/usr/bin/getconf", arguments: ["DARWIN_USER_TEMP_DIR"], as: user)
                .trimmingCharacters(in: .newlines)
            let developer = try await runtime.run("/usr/bin/xcode-select", arguments: ["-p"], as: user)
            let environment = [
                "HOME": home, "USER": user, "LOGNAME": user, "TMPDIR": temporary, "LANG": "en_US.UTF-8",
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "DEVELOPER_DIR": developer.trimmingCharacters(in: .newlines),
            ]
            stage = "copying the helper into macOS"
            let program = try (Data(contentsOf: resource) as NSData).decompressed(using: .zlib) as Data
            let path = (temporary as NSString).appendingPathComponent("XcodeAccounts-\(UUID().uuidString)")
            let url = try await runtime.fileSystem.hostURL(for: path, writable: true, followingLast: false)
            try await runtime.fileSystem.writeFile(path, contents: program, permissions: 0o700)
            defer { try? FileManager.default.removeItem(at: url) }
            stage = "running the helper"
            let output = try await runtime.run(path, arguments: [command, account] + arguments, as: user, environment: environment)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try decoder.decode(Response.self, from: Data(output.utf8))
        } catch {
            AppLog.write("Account helper '\(command)' failed while \(stage): \(AppLog.describe(error))")
            throw error
        }
    }
}
