import Foundation

/// A connection to `lldb-dap`, Apple's debug server for editors, which speaks the Debug Adapter Protocol.
nonisolated final class DebugAdapter: @unchecked Sendable {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    struct Event: Sendable {
        let name: String
        /// The event's `body`, still as JSON.
        let body: Data
    }

    let events: AsyncStream<Event>
    private let eventsOut: AsyncStream<Event>.Continuation
    let port: UInt16
    private let listener: Int32
    private var socket: Int32 = -1
    private let lock = NSLock()
    private var sequence = 0
    private var waiting: [Int: CheckedContinuation<Data, Error>] = [:]
    private var isClosed = false

    /// Waits for the server to call: macOS can reach a port here, though not the other way about.
    init() throws {
        (events, eventsOut) = AsyncStream.makeStream(of: Event.self)
        listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { [listener] in
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 1) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        guard bound else { throw Failure(errorDescription: "The debugger couldn’t open a port.") }
        port = UInt16(bigEndian: address.sin_port)
    }

    /// Blocks until the server connects.
    func accept() throws {
        var poll = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        let ready = Darwin.poll(&poll, 1, 90_000)
        let connection = ready > 0 ? Darwin.accept(listener, nil, nil) : -1
        Darwin.close(listener)
        guard connection >= 0 else { throw Failure(errorDescription: "The debugger didn’t start.") }
        var one: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        lock.withLock { socket = connection }
        Thread.detachNewThread { [self] in receive() }
    }

    /// Sends a request and waits for its answer's `body`.
    @discardableResult
    func request(_ command: String, _ arguments: [String: any Sendable] = [:]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            defer { lock.unlock() }
            if isClosed { return continuation.resume(throwing: Failure(errorDescription: "The debugger has ended.")) }
            sequence += 1
            waiting[sequence] = continuation
            let message: [String: Any] = ["seq": sequence, "type": "request", "command": command, "arguments": arguments]
            guard let body = try? JSONSerialization.data(withJSONObject: message) else {
                waiting[sequence] = nil
                return continuation.resume(throwing: Failure(errorDescription: "Couldn’t write the request."))
            }
            var bytes = [UInt8]("Content-Length: \(body.count)\r\n\r\n".utf8) + [UInt8](body)
            while !bytes.isEmpty {
                let written = Darwin.write(socket, bytes, bytes.count)
                if written <= 0 { break }
                bytes.removeFirst(written)
            }
        }
    }

    func close() {
        lock.withLock { if socket >= 0 { Darwin.shutdown(socket, SHUT_RDWR) } }
    }

    private func receive() {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = Darwin.read(socket, &buffer, buffer.count)
            if count <= 0 { break }
            pending.append(contentsOf: buffer[..<count])
            while let header = pending.range(of: Data("\r\n\r\n".utf8)) {
                let text = String(decoding: pending[pending.startIndex..<header.lowerBound], as: UTF8.self)
                guard let length = text.split(separator: ":").last.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }),
                      pending.distance(from: header.upperBound, to: pending.endIndex) >= length
                else { break }
                let end = pending.index(header.upperBound, offsetBy: length)
                handle(Data(pending[header.upperBound..<end]))
                pending = Data(pending[end...])
            }
        }
        let unanswered = lock.withLock {
            isClosed = true
            defer { waiting = [:] }
            return waiting.values.map(\.self)
        }
        unanswered.forEach { $0.resume(throwing: Failure(errorDescription: "The debugger has ended.")) }
        eventsOut.finish()
        Darwin.close(socket)
    }

    private func handle(_ data: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let body = (try? JSONSerialization.data(withJSONObject: message["body"] as? [String: Any] ?? [:])) ?? Data()
        if message["type"] as? String == "event", let name = message["event"] as? String {
            eventsOut.yield(Event(name: name, body: body))
        } else if let asked = message["request_seq"] as? Int,
                  let continuation = lock.withLock({ waiting.removeValue(forKey: asked) }) {
            if message["success"] as? Bool == true {
                continuation.resume(returning: body)
            } else {
                let error = (message["body"] as? [String: Any])?["error"] as? [String: Any]
                let text = error?["format"] as? String ?? message["message"] as? String
                continuation.resume(throwing: Failure(errorDescription: text ?? "The debugger refused."))
            }
        }
    }
}
