// The protocol is a Swift port of debugserver/jit.go and session.go from libcoredevice, which the engine was made to
// work with. Copyright (C) 2026 nekohasekai, GPLv3 or later. Ported for EXCode on 2026-12-31.

import Darwin
import Foundation
import SwiptermDarwin
#if !targetEnvironment(simulator)
import IDevice
#endif

/// Turns on JIT for the programs in macOS. Each one that generates code gets this device's own debug server attached to
/// it, reached over the same VPN and pairing as installing an app.
nonisolated final class JITDebugger: DarwinJITDebugger, @unchecked Sendable {
    static let shared = JITDebugger()

    var isAvailable: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        DeviceSupport.isPaired && Self.isVPNUp
        #endif
    }

    /// Whether an interface has an address of the loopback VPN.
    private static var isVPNUp: Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        return sequence(first: list, next: { $0?.pointee.ifa_next }).contains { entry in
            guard let address = entry?.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { return false }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0
            else { return false }
            return String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self).hasPrefix("10.7.")
        }
    }

    func serveJIT(for process: pid_t, reason: DarwinDebugReason, attached: @escaping @Sendable () -> Void) async throws {
        #if targetEnvironment(simulator)
        throw CancellationError()
        #else
        // Reading from the debug server blocks, for as long as the process lives.
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            Thread.detachNewThread {
                done.resume(with: Result { try self.serve(UInt32(process), attached: attached) })
            }
        }
        #endif
    }

    #if !targetEnvironment(simulator)
    private let lock = NSLock()
    /// One connection for all processes, made when the first one needs it.
    private var tunnel: DeviceTunnel?

    private func open() throws -> Connection {
        try lock.withLock {
            if let tunnel, let connection = try? Connection(tunnel) { return connection }
            let tunnel = try DeviceTunnel()
            self.tunnel = tunnel
            return try Connection(tunnel)
        }
    }

    private func serve(_ process: UInt32, attached: @Sendable () -> Void) throws {
        let connection = try open()
        try connection.command("QStartNoAckMode")
        try connection.write(Array("+".utf8))
        for packet in ["QSetDetachOnError:1", "QThreadSuffixSupported", "QListThreadsInStopReply",
                       // The process receives its own signals for these, which the debug server can't pass on.
                       "QSetIgnoredExceptions:EXC_BAD_ACCESS|EXC_BAD_INSTRUCTION|EXC_ARITHMETIC"] {
            try connection.command(packet)
        }
        var stop = try connection.exchange(["vAttach;" + String(process, radix: 16)])[0]
        guard stop.hasPrefix("T") || stop.hasPrefix("S") else { throw EngineFailure(message: "JIT couldn’t attach: \(stop)") }
        try proceed(stop, connection)
        attached()
        while true {
            stop = try connection.receive()
            // The process ended.
            if stop.hasPrefix("W") || stop.hasPrefix("X") { return }
            guard stop.hasPrefix("T") else { throw EngineFailure(message: "JIT lost the process: \(stop)") }
            if try !proceed(stop, connection) {
                try connection.command("D")
                try resume(process)
                return
            }
        }
    }

    /// What a process puts in X16 before it stops to ask for memory to be prepared, or to be let go.
    private static let request: UInt64 = 0x54494a7470697753

    private struct ThreadStop {
        let thread: UInt64
        let exception: UInt64
        let data: [UInt64]

        /// The signal it was about to get. The debug server's own SIGSTOP, to attach, doesn't count.
        var signal: UInt64? {
            exception == 5 && data.count == 2 && data[0] == 0x10003 && data[1] != 17 ? data[1] : nil
        }
        var isSoftwareSignal: Bool { exception == 5 && data.count == 2 && data[0] == 0x10003 }
    }

    /// Continues the process after a stop, having done what it asked. False when it asked to be detached from.
    @discardableResult
    private func proceed(_ packet: String, _ connection: Connection) throws -> Bool {
        let fields = packet.dropFirst(3).split(separator: ";").map { $0.split(separator: ":", maxSplits: 1).map(String.init) }
        func field(_ key: String) -> String? { fields.first { $0.count == 2 && $0[0] == key }?[1] }
        func register(_ number: String) throws -> UInt64 {
            guard let text = field(number), let bytes = Self.bytes(text), bytes.count == 8 else {
                throw EngineFailure(message: "JIT got a stop without register \(number).")
            }
            return bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) }
        }
        guard let thread = field("thread"), let current = UInt64(thread, radix: 16) else {
            throw EngineFailure(message: "JIT got a stop it can’t read.")
        }

        var stops = [ThreadStop(thread: current, exception: field("metype").flatMap { UInt64($0) } ?? 0,
                                data: fields.filter { $0.count == 2 && $0[0] == "medata" }.compactMap { UInt64($0[1], radix: 16) })]
        // One stop covers every thread that had something to report.
        if let others = field("jstopinfo").flatMap(Self.bytes),
           let list = try JSONSerialization.jsonObject(with: Data(others)) as? [[String: Any]] {
            for other in list {
                guard let id = (other["tid"] as? NSNumber)?.uint64Value, id != current else { continue }
                stops.append(ThreadStop(thread: id, exception: (other["metype"] as? NSNumber)?.uint64Value ?? 0,
                                        data: (other["medata"] as? [NSNumber])?.map(\.uint64Value) ?? []))
            }
        }

        var command = "vCont"
        var detaches = false
        for stop in stops {
            if stop.exception == 0 { continue }
            if stop.isSoftwareSignal {
                if let signal = stop.signal { command += ";C\(Self.hex(signal)):\(String(stop.thread, radix: 16))" }
                continue
            }
            guard stop.exception == 6 else { throw EngineFailure(message: "JIT stopped for something else.") }
            // Another thread's breakpoint runs again.
            guard stop.thread == current else { continue }
            guard try register("10") == Self.request else { throw EngineFailure(message: "JIT stopped at a breakpoint that isn’t its own.") }

            let ranges = [(try register("00"), try register("01")), (try register("02"), try register("03"))]
                .filter { $0.0 != $0.1 }
            var status: UInt64 = 0
            if ranges.isEmpty {
                // Detaching would lose the signals of the other threads.
                if stops.contains(where: { $0.signal != nil }) { status = 1 } else { detaches = true }
            } else {
                do { try prepare(ranges, connection) } catch { status = 1 }
            }
            let next = try register("20") + 4
            try connection.command("P00=\(Self.littleEndian(status));thread:\(thread);")
            try connection.command("P20=\(Self.littleEndian(next));thread:\(thread);")
        }
        if detaches { return false }
        try connection.send([command + ";c"])
        return true
    }

    /// Writing a byte of each page back through the debugger is what lets the process run code from it.
    private func prepare(_ ranges: [(UInt64, UInt64)], _ connection: Connection) throws {
        let page: UInt64 = 16 << 10
        var addresses: [String] = []
        for (start, end) in ranges {
            var address = start & ~(page - 1)
            while address < end {
                addresses.append(String(address, radix: 16))
                address += page
            }
        }
        // A few hundred at a time, so that neither side waits for the other to read.
        for first in stride(from: 0, to: addresses.count, by: 256) {
            let group = addresses[first..<min(first + 256, addresses.count)]
            let contents = try connection.exchange(group.map { "m\($0),1" })
            for (address, content) in zip(group, contents) where content.count != 2 {
                throw EngineFailure(message: "JIT couldn’t read \(address).")
            }
            for reply in try connection.exchange(zip(group, contents).map { "M\($0),1:\($1)" }) where reply != "OK" {
                throw EngineFailure(message: "JIT couldn’t prepare memory: \(reply)")
            }
        }
    }

    /// Detaching can leave the process stopped, so it is told to carry on.
    private func resume(_ process: UInt32) throws {
        try lock.withLock {
            guard let tunnel else { return }
            let (adapter, handshake) = try tunnel.services()
            var service: OpaquePointer?
            try DeviceSupport.check(app_service_connect_rsd(adapter, handshake, &service), "open the app service")
            defer { app_service_free(service) }
            var response: UnsafeMutablePointer<SignalResponseC>?
            try DeviceSupport.check(app_service_send_signal(service, process, UInt32(SIGCONT), &response), "resume a program")
            if let response { app_service_free_signal_response(response) }
        }
    }

    private static func bytes(_ hex: String) -> [UInt8]? {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        let bytes = stride(from: 0, to: digits.count, by: 2).compactMap {
            UInt8(String(decoding: digits[$0...$0 + 1], as: UTF8.self), radix: 16)
        }
        return bytes.count * 2 == digits.count ? bytes : nil
    }

    private static func hex(_ value: UInt64) -> String {
        (value < 16 ? "0" : "") + String(value, radix: 16)
    }

    private static func littleEndian(_ value: UInt64) -> String {
        (0..<8).map { hex((value >> ($0 * 8)) & 0xff) }.joined()
    }

    /// One conversation with the debug server, in the packets of GDB's remote protocol.
    private final class Connection {
        private let socket: OpaquePointer?
        private var pending: [UInt8] = []

        init(_ tunnel: DeviceTunnel) throws {
            let (adapter, handshake) = try tunnel.services()
            var socket: OpaquePointer?
            try DeviceSupport.check(
                service_socket_open(adapter, handshake, "com.apple.internal.dt.remote.debugproxy", &socket), "open the debug server")
            self.socket = socket
        }

        deinit {
            if let socket { service_socket_free(socket) }
        }

        func write(_ bytes: [UInt8]) throws {
            try DeviceSupport.check(service_socket_write(socket, bytes, UInt(bytes.count)), "talk to the debug server")
        }

        func send(_ packets: [String]) throws {
            try write(packets.flatMap { packet in
                let sum = packet.utf8.reduce(UInt8(0)) { $0 &+ $1 }
                return Array("$\(packet)#\(JITDebugger.hex(UInt64(sum)))".utf8)
            })
        }

        func exchange(_ packets: [String]) throws -> [String] {
            try send(packets)
            return try packets.map { _ in try receive() }
        }

        func command(_ packet: String) throws {
            let reply = try exchange([packet])[0]
            guard reply == "OK" else { throw EngineFailure(message: "The debug server refused \(packet): \(reply)") }
        }

        /// The next packet that isn't the program's own output.
        func receive() throws -> String {
            var buffer = [UInt8](repeating: 0, count: 16384)
            while true {
                if let start = pending.firstIndex(of: UInt8(ascii: "$")),
                   let end = pending[start...].firstIndex(of: UInt8(ascii: "#")), pending.count > end + 2 {
                    let packet = Self.decode(pending[(start + 1)..<end])
                    pending.removeFirst(end + 3)
                    if packet.hasPrefix("O") && packet != "OK" { continue }
                    return packet
                }
                var count: UInt = 0
                try DeviceSupport.check(service_socket_read(socket, &buffer, UInt(buffer.count), &count), "hear the debug server")
                if count == 0 { throw EngineFailure(message: "The debug server hung up.") }
                pending += buffer[..<Int(count)]
            }
        }

        /// Undoes the escaping and run-length encoding of a packet.
        private static func decode(_ raw: ArraySlice<UInt8>) -> String {
            var out: [UInt8] = []
            var index = raw.startIndex
            while index < raw.endIndex {
                let byte = raw[index]
                if byte == UInt8(ascii: "}"), index + 1 < raw.endIndex {
                    index += 1
                    out.append(raw[index] ^ 0x20)
                } else if byte == UInt8(ascii: "*"), index + 1 < raw.endIndex, let last = out.last {
                    index += 1
                    out += repeatElement(last, count: max(0, Int(raw[index]) - 29))
                } else {
                    out.append(byte)
                }
                index += 1
            }
            return String(decoding: out, as: UTF8.self)
        }
    }
    #endif
}
