import Foundation
import Network

/// A browser sign-in ends with the page sending Safari to a server on `localhost`. A server inside macOS can't be reached
/// from Safari, so EXCode answers on the same port, asks the one inside for the page and hands it back.
@MainActor
final class SignInRelay {
    private let port: UInt16
    private let path: String
    private let fetch: (URL) async -> Data?
    private var listener: NWListener?

    /// The port and path a sign-in page will send the browser back to, if that is on this device.
    nonisolated static func callback(of link: URL) -> (port: UInt16, path: String)? {
        guard let value = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "redirect_uri" })?.value,
              let redirect = URL(string: value), redirect.scheme == "http",
              ["localhost", "127.0.0.1"].contains(redirect.host() ?? ""),
              let port = redirect.port.flatMap(UInt16.init(exactly:)), port >= 1024
        else { return nil }
        return (port, redirect.path())
    }

    /// Where a browser's request goes inside macOS. Anything but the sign-in coming back is turned away.
    nonisolated static func target(of request: String, port: UInt16, path: String) -> URL? {
        let words = request.prefix { !$0.isNewline }.split(separator: " ")
        guard words.count == 3, words[0] == "GET",
              words[1] == path || words[1].hasPrefix(path + "?")
        else { return nil }
        return URL(string: "http://127.0.0.1:\(port)\(words[1])")
    }

    init(port: UInt16, path: String, fetch: @escaping (URL) async -> Data?) {
        self.port = port
        self.path = path
        self.fetch = fetch
    }

    func start() throws {
        let parameters = NWParameters.tcp
        // Only this device, never the network it is on.
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.answer(connection) }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func answer(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
            MainActor.assumeIsolated {
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                Task {
                    var status = "404 Not Found"
                    var page = Data()
                    if let url = Self.target(of: request, port: self.port, path: self.path) {
                        if let answer = await self.fetch(url), !answer.isEmpty {
                            status = "200 OK"
                            page = answer
                        } else {
                            status = "502 Bad Gateway"
                            page = Data("The sign-in didn’t reach macOS. Start it again in EXCode.".utf8)
                        }
                    }
                    let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n"
                        + "Content-Length: \(page.count)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(head.utf8) + page,
                                    completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
    }
}
