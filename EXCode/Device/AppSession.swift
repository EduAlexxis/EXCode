#if !targetEnvironment(simulator)
import Foundation
import IDevice

/// An app EXCode opened on this device, followed until it ends: what it prints, what it logs, and how it crashed.
nonisolated final class AppSession: @unchecked Sendable {
    struct App: Sendable {
        let identifier: String
        let executable: String
        /// The name of the bundle, such as `Test1.app`.
        let folder: String
        /// The categories the project's own code logs under.
        let categories: Set<String>
    }

    /// Ends when the app does.
    let lines: AsyncStream<String>

    private let app: App
    private let tunnel: DeviceTunnel
    private let output: AsyncStream<String>.Continuation
    private let readers = DispatchGroup()
    private let lock = NSLock()
    private var isStopped = false

    private var service: OpaquePointer?
    private var processID: UInt32 = 0
    private var earlierReports: Set<String> = []

    /// Where a debugger finds it.
    var process: UInt32 { processID }
    var connection: DeviceTunnel { tunnel }

    /// Opens the app, closing it first if it's running. Blocks, so call it off the main thread. `suspended` leaves it
    /// stopped before its first instruction, for a debugger.
    init(_ app: App, suspended: Bool = false) throws {
        self.app = app
        tunnel = try DeviceTunnel()
        (lines, output) = AsyncStream.makeStream(of: String.self)
        let (adapter, handshake) = try tunnel.services()

        var stdio: OpaquePointer?
        var identifier = [UInt8](repeating: 0, count: 16)
        try DeviceSupport.check(stdio_socket_open(adapter, handshake, &identifier, &stdio), "open the app’s output")
        do {
            try DeviceSupport.check(app_service_connect_rsd(adapter, handshake, &service), "open the launch service")
            earlierReports = Set(reports())
            try DeviceSupport.check(
                suspended ? stdio_app_launch_suspended(service, app.identifier, identifier, &processID)
                    : stdio_app_launch(service, app.identifier, identifier, &processID), "open the app")
        } catch {
            stdio_socket_free(stdio)
            if let service { app_service_free(service) }
            throw error
        }

        readOutput(stdio)
        Thread.detachNewThread { [self] in watch() }
    }

    /// Opens the app, closing it first if it's running, and leaves it be. Blocks.
    static func open(_ app: App) throws {
        let tunnel = try DeviceTunnel()
        let (adapter, handshake) = try tunnel.services()
        var service: OpaquePointer?
        try DeviceSupport.check(app_service_connect_rsd(adapter, handshake, &service), "open the launch service")
        defer { app_service_free(service) }
        var response: UnsafeMutablePointer<LaunchResponseC>?
        try DeviceSupport.check(
            app_service_launch_app(service, app.identifier, nil, 0, 1, 0, nil, &response), "open the app")
        app_service_free_launch_response(response)
    }

    /// Brings an app to the front, leaving one that's running as it is: the debugged one, or EXCode itself. Over
    /// this session's connection, as a second one waits on the first. Blocks.
    func show(_ identifier: String) throws {
        let (adapter, handshake) = try tunnel.services()
        var service: OpaquePointer?
        try DeviceSupport.check(app_service_connect_rsd(adapter, handshake, &service), "open the launch service")
        defer { app_service_free(service) }
        var response: UnsafeMutablePointer<LaunchResponseC>?
        try DeviceSupport.check(app_service_launch_app(service, identifier, nil, 0, 0, 0, nil, &response), "show the app")
        app_service_free_launch_response(response)
    }

    /// Closes the app.
    func stop() {
        lock.withLock { isStopped = true }
    }

    private var wasStopped: Bool { lock.withLock { isStopped } }

    /// `print`, `Logger`, and what the Swift runtime says as it gives up.
    private func readOutput(_ stdio: OpaquePointer?) {
        nonisolated(unsafe) let stdio = stdio
        readers.enter()
        Thread.detachNewThread { [self] in
            var pending = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                var count: UInt = 0
                if let error = stdio_socket_read(stdio, &buffer, UInt(buffer.count), &count) {
                    idevice_error_free(error)
                    break
                }
                if count == 0 { break }
                pending.append(contentsOf: buffer[..<Int(count)])
                while let end = pending.firstIndex(of: 0x0A) {
                    if let line = line(pending[..<end]) { output.yield(line) }
                    pending = Data(pending[pending.index(after: end)...])
                }
            }
            if !pending.isEmpty, let line = line(pending) { output.yield(line) }
            stdio_socket_free(stdio)
            readers.leave()
        }
    }

    /// What to show of a line, if anything. Logged lines start with the date and process, which `print` doesn't
    /// add. iOS's own frameworks log into the app's process too, so of the lines under a category only the project's
    /// are kept.
    private func line(_ data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        let stamp = /^\d{4}-\d\d-\d\d\s\d\d:\d\d:\d\d\.\d+(?:[+-]\d{4})?\s[^\[]+\[\d+:\d+\]\s/
        guard let match = text.prefixMatch(of: stamp) else { return text }
        let message = String(text[match.range.upperBound...])
        if let category = message.prefixMatch(of: /\[([^\]]+)\]\s/), !app.categories.contains(String(category.1)) {
            return nil
        }
        return message
    }

    private func watch() {
        var lostContact = false
        while !wasStopped {
            Thread.sleep(forTimeInterval: 1)
            var processes: UnsafeMutablePointer<ProcessTokenC>?
            var count: UInt = 0
            if let error = app_service_list_processes(service, &processes, &count) {
                idevice_error_free(error)
                lostContact = true
                break
            }
            let isRunning = UnsafeBufferPointer(start: processes, count: Int(count)).contains { $0.pid == processID }
            app_service_free_process_list(processes, count)
            if !isRunning { break }
        }

        if wasStopped {
            var response: UnsafeMutablePointer<SignalResponseC>?
            if let error = app_service_send_signal(service, processID, 9, &response) { idevice_error_free(error) }
        } else if lostContact {
            output.yield("Lost the connection to the app.")
        } else if let crash = newReport() {
            output.yield(crash)
        } else {
            output.yield("\(app.executable) ended.")
        }
        app_service_free(service)

        // Lets the last of the output arrive, then ends the reads that are still waiting.
        Thread.sleep(forTimeInterval: 0.5)
        tunnel.shutDown()
        readers.wait()
        output.finish()
    }

    // MARK: Crash reports

    private func withReports<Value>(_ work: (OpaquePointer?) -> Value) -> Value? {
        guard let (adapter, handshake) = try? tunnel.services() else { return nil }
        var client: OpaquePointer?
        if let error = crash_report_client_connect_rsd(adapter, handshake, &client) {
            idevice_error_free(error)
            return nil
        }
        defer { crash_report_client_free(client) }
        return work(client)
    }

    private func reports() -> [String] {
        withReports { client in
            var entries: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
            var count = 0
            if let error = crash_report_client_ls(client, nil, &entries, &count) {
                idevice_error_free(error)
                return []
            }
            let names = UnsafeBufferPointer(start: entries, count: count).compactMap { $0.map { String(cString: $0) } }
            // Rust allocates with the system's allocator, so the list itself is freed the plain way.
            for index in 0..<count { idevice_string_free(entries?[index]) }
            free(entries)
            return names.filter { $0.hasPrefix("\(app.executable)-") && $0.hasSuffix(".ips") }
        } ?? []
    }

    /// The report of the crash just now, in a few lines. The system takes a moment to write it.
    private func newReport() -> String? {
        for _ in 0..<8 {
            Thread.sleep(forTimeInterval: 1)
            if wasStopped { return nil }
            guard let name = reports().filter({ !earlierReports.contains($0) }).max() else { continue }
            let text = withReports { client -> String? in
                var data: UnsafeMutablePointer<UInt8>?
                var length = 0
                if let error = crash_report_client_pull(client, name, &data, &length) {
                    idevice_error_free(error)
                    return nil
                }
                guard let data else { return nil }
                defer { idevice_data_free(data, UInt(length)) }
                return String(decoding: UnsafeBufferPointer(start: data, count: length), as: UTF8.self)
            } ?? nil
            return text.flatMap(CrashReport.summary) ?? "\(app.executable) crashed. The report is \(name)."
        }
        return nil
    }
}
#endif
