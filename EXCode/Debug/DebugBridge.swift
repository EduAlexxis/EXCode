#if !targetEnvironment(simulator)
import Foundation
import IDevice

/// Carries the debugger's conversation between LLDB in macOS, which connects to a port here, and the debug server
/// of this device.
nonisolated final class DebugBridge: @unchecked Sendable {
    let port: UInt16
    private let server: OpaquePointer?
    private let listener: Int32
    private let lock = NSLock()
    private var client: Int32 = -1

    /// Attaches to a process, which stays stopped until LLDB says otherwise. Blocks.
    init(tunnel: DeviceTunnel, process: UInt32) throws {
        let (adapter, handshake) = try tunnel.services()
        var socket: OpaquePointer?
        try DeviceSupport.check(
            service_socket_open(adapter, handshake, "com.apple.internal.dt.remote.debugproxy", &socket), "open the debug server")
        server = socket

        func send(_ bytes: [UInt8]) throws {
            try DeviceSupport.check(service_socket_write(socket, bytes, UInt(bytes.count)), "talk to the debug server")
        }
        func exchange(_ text: String) throws -> String {
            let sum = text.utf8.reduce(0) { ($0 + Int($1)) & 0xff }
            try send(Array("$\(text)#\(String(format: "%02x", sum))".utf8))
            var reply = ""
            var buffer = [UInt8](repeating: 0, count: 4096)
            while reply.range(of: "#[0-9a-f]{2}$", options: .regularExpression) == nil {
                var count: UInt = 0
                try DeviceSupport.check(service_socket_read(socket, &buffer, UInt(buffer.count), &count), "hear the debug server")
                if count == 0 { throw EngineFailure(message: "The debug server hung up.") }
                reply += String(decoding: buffer[..<Int(count)], as: UTF8.self)
            }
            return reply
        }
        _ = try exchange("QStartNoAckMode")
        try send(Array("+".utf8))
        // LLDB expects to find a stopped process, so it's attached before LLDB connects.
        let attached = try exchange("vAttach;\(String(process, radix: 16))")
        guard attached.contains("$T") else { throw EngineFailure(message: "The debugger couldn’t attach to the app.") }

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
        guard bound else { throw EngineFailure(message: "The debugger couldn’t open a port.") }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in carry() }
    }

    private func carry() {
        let connection = accept(listener, nil, nil)
        guard connection >= 0 else { return }
        lock.withLock { client = connection }
        var one: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                var count: UInt = 0
                if let error = service_socket_read(server, &buffer, UInt(buffer.count), &count) { idevice_error_free(error); break }
                if count == 0 || Darwin.write(connection, buffer, Int(count)) <= 0 { break }
            }
        }
        var buffer = [UInt8](repeating: 0, count: 65536)
        var isFirst = true
        while true {
            let count = Darwin.read(connection, &buffer, buffer.count)
            if count <= 0 { break }
            // LLDB starts out expecting each packet to be acknowledged, which the server has stopped doing.
            if isFirst { _ = Darwin.write(connection, "+", 1); isFirst = false }
            if let error = service_socket_write(server, buffer, UInt(count)) { idevice_error_free(error); break }
        }
    }

    /// Ends the conversation. The threads finish once the device connection is shut down too.
    func close() {
        Darwin.shutdown(listener, SHUT_RDWR)
        Darwin.close(listener)
        lock.withLock { if client >= 0 { Darwin.shutdown(client, SHUT_RDWR) } }
    }
}
#endif
