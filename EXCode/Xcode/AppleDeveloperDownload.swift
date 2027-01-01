// Adapted from Swipterm's Darwin/AppleDeveloperAuth.swift, Copyright (C) 2026 nekohasekai, GPLv3 or later.
// Changed for EXCode on 2026-12-29. See ThirdParty/SwiptermKit/NOTICE.md.

import Foundation
import SwiptermDarwin

nonisolated enum AppleDeveloperDownload {
    private static let downloadURL = URL(string: "https://developer.apple.com/services-account/download")!

    private struct ReauthenticationRequired: LocalizedError {
        let errorDescription: String?
    }

    /// Returns the request that downloads `archive`. The saved session is used while Apple accepts it; otherwise
    /// `prompt` is asked for the account and the code.
    static func authorizeDownload(
        of archive: URL, in runtime: DarwinRuntime, as user: String, prompt: any AppleDeveloperPrompt
    ) async throws -> URLRequest {
        let configuration = URLSessionConfiguration.ephemeral
        let cookies = configuration.httpCookieStorage!
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let saved = try await runtime.xcodeDownloadSession(as: user)
        var reusedSession = false
        var restoreFailure: String?
        if let saved {
            do {
                try Self.restoreCookies(from: saved, to: cookies)
            } catch {
                restoreFailure = error.localizedDescription
            }
            if restoreFailure == nil, cookies.cookies?.isEmpty == false {
                do {
                    try await Self.requestDownload(of: archive, in: session)
                    reusedSession = true
                } catch is ReauthenticationRequired {
                    cookies.removeCookies(since: .distantPast)
                }
            }
        }

        do {
            if !reusedSession {
                try Task.checkCancellation()
                var login = AppleDeveloperSignIn(session: session)
                try await login.signIn(using: prompt)
                try await Self.requestDownload(of: archive, in: session)
            }

            let renewed = try Self.encodeCookies(in: cookies)
            if !reusedSession || renewed != saved {
                // Failing to remember the session only means signing in again next time.
                try? await runtime.setXcodeDownloadSession(renewed, as: user)
            }
        } catch {
            guard let restoreFailure, !(error is CancellationError) else { throw error }
            throw EngineFailure(message: "\(restoreFailure)\n\(error.localizedDescription)")
        }
        var request = URLRequest(url: archive)
        request.allHTTPHeaderFields = HTTPCookie.requestHeaderFields(with: cookies.cookies(for: archive) ?? [])
        return request
    }

    private static func requestDownload(of archive: URL, in session: URLSession) async throws {
        var components = URLComponents(url: downloadURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "path", value: archive.path)]
        guard let host = archive.host else {
            throw EngineFailure(message: "Xcode download URL has no host")
        }
        let redirect = ArchiveRedirect(host: host)
        let response = try await AppleServiceResponse(
            for: URLRequest(url: components.url!), in: session,
            operation: "Xcode download authorization for \(archive.lastPathComponent)", delegate: redirect
        )
        if redirect.isReached { return }
        let http = response.http
        let success = (200 ..< 300).contains(http.statusCode)
        let failure = response.failure(success ? "Expected a redirect to \(host)" : nil)
        if http.statusCode == 401 || (http.url?.host == AppleDeveloperSignIn.serviceURL.host && (http.statusCode == 403 || success)) {
            throw ReauthenticationRequired(errorDescription: failure.message)
        }
        throw failure
    }

    /// HTTPCookieStorage only persists cookies with an expiration date, which that of the session doesn’t have.
    private static func encodeCookies(in storage: HTTPCookieStorage) throws -> Data {
        let cookies = (storage.cookies ?? []).compactMap(\.properties).map { properties in
            Dictionary(uniqueKeysWithValues: properties.map { ($0.rawValue, $1) })
        }
        do {
            return try PropertyListSerialization.data(fromPropertyList: cookies, format: .binary, options: 0)
        } catch {
            throw (error as NSError).appleServiceFailure("Encoding the Xcode download session")
        }
    }

    private static func restoreCookies(from data: Data, to storage: HTTPCookieStorage) throws {
        let plist: Any
        do {
            plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        } catch {
            throw (error as NSError).appleServiceFailure("Decoding the saved Xcode download session")
        }
        guard let entries = plist as? [[String: Any]], !entries.isEmpty else {
            throw EngineFailure(message: "Invalid saved Xcode download session: expected a nonempty array of cookie dictionaries")
        }
        let cookies = try entries.enumerated().map { index, properties in
            let attributes = Dictionary(uniqueKeysWithValues: properties.map { (HTTPCookiePropertyKey($0), $1) })
            guard let cookie = HTTPCookie(properties: attributes) else {
                throw EngineFailure(message: "Invalid cookie at index \(index) in the saved Xcode download session")
            }
            return cookie
        }
        for cookie in cookies { storage.setCookie(cookie) }
    }
}

/// Stops at the redirect to the archive, which carries the cookie that authorizes the download.
private final nonisolated class ArchiveRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let host: String
    private(set) var isReached = false

    init(host: String) {
        self.host = host
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        isReached = request.url?.host == host
        completionHandler(isReached ? nil : request)
    }
}

