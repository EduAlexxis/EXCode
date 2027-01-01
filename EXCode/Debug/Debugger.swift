import Perception
import Foundation
import SwiftUI
import SwiptermDarwin
import UserNotifications

/// Runs the app under LLDB: breakpoints, stepping, the call stack and variables.
///
/// LLDB runs inside macOS as `lldb-dap`. It reaches the app through `DebugBridge`.
@MainActor @Perceptible
final class Debugger {
    static let shared = Debugger()

    enum State: Equatable {
        case idle
        case starting(String)
        case running
        case paused
    }

    struct Frame: Identifiable, Equatable {
        let id: Int
        let name: String
        /// Set for the project's own code.
        let file: URL?
        let module: String
        let line: Int
    }

    struct Thread: Identifiable, Equatable, Decodable {
        let id: Int
        let name: String
    }

    struct Variable: Identifiable, Equatable {
        /// The path of names from the top, which stays the same from one stop to the next.
        let id: String
        let name: String
        let value: String
        let type: String
        let reference: Int
        let depth: Int
    }

    struct Location: Equatable {
        let file: URL
        let line: Int
        /// Changes with every stop, so that stopping twice on a line still counts.
        let stop: Int
    }

    private(set) var state = State.idle
    private(set) var appName = ""
    private(set) var reason = ""
    private(set) var threads: [Thread] = []
    private(set) var threadID = 0
    private(set) var frames: [Frame] = []
    private(set) var frameID: Int?
    private(set) var variables: [Variable] = []
    private(set) var expanded: Set<String> = []
    private(set) var location: Location?
    var failure: String?

    /// Lines to stop on, by each file's path within its project.
    private(set) var breakpoints: [String: Set<Int>] = [:]
    @PerceptionIgnored private var project: URL?

    var isActive: Bool { state != .idle }

    @PerceptionIgnored private var adapter: DebugAdapter?
    #if !targetEnvironment(simulator)
    @PerceptionIgnored private var session: AppSession?
    @PerceptionIgnored private var bridge: DebugBridge?
    #endif
    @PerceptionIgnored private var guest = ""
    @PerceptionIgnored private var appIdentifier = ""
    @PerceptionIgnored private var stops = 0
    @PerceptionIgnored private var server: Task<Void, Never>?
    @PerceptionIgnored private let assertion = BackgroundAssertion()
    /// Set apart for each run, so that what's left of an earlier one is ignored.
    @PerceptionIgnored private var run = 0

    private init() {}

    // MARK: Breakpoints

    func open(_ folder: URL) {
        let folder = folder.resolvingSymlinksInPath()
        guard folder != project else { return }
        project = folder
        let saved = UserDefaults.standard.dictionary(forKey: key) as? [String: [Int]] ?? [:]
        breakpoints = saved.mapValues(Set.init)
    }

    private var key: String { "breakpoints.\(project?.lastPathComponent ?? "")" }

    private func relative(_ file: URL) -> String? {
        guard let project else { return nil }
        let base = project.path + "/"
        let path = file.resolvingSymlinksInPath().path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }

    func breakpoints(in file: URL) -> Set<Int> {
        relative(file).flatMap { breakpoints[$0] } ?? []
    }

    func toggle(line: Int, in file: URL) {
        var lines = breakpoints(in: file)
        if lines.remove(line) == nil { lines.insert(line) }
        set(lines, in: file)
    }

    func set(_ lines: Set<Int>, in file: URL) {
        guard let path = relative(file), lines != breakpoints[path] ?? [] else { return }
        breakpoints[path] = lines.isEmpty ? nil : lines
        UserDefaults.standard.set(breakpoints.mapValues { $0.sorted() }, forKey: key)
        if adapter != nil { Task { await send(path) } }
    }

    func removeAllBreakpoints() {
        let paths = Array(breakpoints.keys)
        breakpoints = [:]
        UserDefaults.standard.removeObject(forKey: key)
        if adapter != nil { Task { for path in paths { await send(path) } } }
    }

    private func send(_ path: String) async {
        let lines: [[String: any Sendable]] = (breakpoints[path] ?? []).sorted().map { ["line": $0] }
        _ = try? await adapter?.request("setBreakpoints", [
            "source": ["path": "\(guest)/\(path)"] as [String: any Sendable], "breakpoints": lines,
        ])
    }

    // MARK: Session

    /// Opens the installed app stopped, attaches, sets the breakpoints and lets it go.
    /// `guest` is where the project's copy was built from, and `product` the built `.app`, both inside macOS.
    func start(_ app: AppSession.App, product: String, guest: String, folder: URL, in runtime: DarwinRuntime) async throws {
        #if targetEnvironment(simulator)
        throw EngineFailure(message: "Debugging needs a real device.")
        #else
        await stop()
        run += 1
        let run = run
        open(folder)
        self.guest = guest
        appName = app.folder.replacingOccurrences(of: ".app", with: "")
        appIdentifier = app.identifier
        failure = nil
        state = .starting("Starting the debugger")
        // Asked for while EXCode is still in front.
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        assertion.setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        do {
            try await DebugSymbols.prepare(in: runtime) { state = .starting($0) }
            try check(run)

            state = .starting("Opening \(appName)")
            let session = try await DeviceSupport.perform { try AppSession(app, suspended: true) }
            self.session = session
            Task {
                for await line in session.lines where self.run == run { Builder.shared.appendFromApp(line) }
                if self.run == run { await stop() }
            }
            try check(run)

            state = .starting("Attaching to \(appName)")
            let bridge = try await DeviceSupport.perform { try DebugBridge(tunnel: session.connection, process: session.process) }
            self.bridge = bridge

            let adapter = try DebugAdapter()
            let environment = try await Builder.environment(in: runtime)
            server = Task {
                // The server talks on its own input and output, which Perl points at EXCode before starting it.
                let dial = "use IO::Socket::INET; open(P, q(>), q(/tmp/excode-dap.pid)); print P $$; close P; "
                    + "my $s = IO::Socket::INET->new(q(127.0.0.1:\(adapter.port))) or die qq($!); "
                    + "open(STDIN, q(<&), $s); open(STDOUT, q(>&), $s); exec @ARGV"
                do {
                    _ = try await runtime.run("/usr/bin/perl", arguments: ["-e", dial, "/usr/bin/xcrun", "lldb-dap"],
                                              as: MacEngine.user, environment: environment)
                } catch {
                    // Stopping it ends up here too.
                    if self.run == run { MacEngine.shared.note("lldb-dap failed: \(error)") }
                }
            }
            try await DeviceSupport.perform { try adapter.accept() }
            self.adapter = adapter
            try check(run)
            Task { for await event in adapter.events where self.run == run { await handle(event) } }

            try await adapter.request("initialize", [
                "adapterID": "lldb", "pathFormat": "path", "linesStartAt1": true, "columnsStartAt1": true, "supportsVariableType": true,
            ])
            // Answered only once the configuration below is done.
            let attach = Task {
                try await adapter.request("attach", [
                    "program": product,
                    "gdb-remote-port": Int(bridge.port),
                    "gdb-remote-hostname": "127.0.0.1",
                    "initCommands": [
                        "settings set plugin.process.gdb-remote.packet-timeout 60",
                        "settings set target.memory-module-load-level minimal",
                        "settings set target.preload-symbols false",
                        "settings set target.parallel-module-load false",
                        // Its own copy of the system can't be borrowed from in here, and trying to ends LLDB.
                        "settings set symbols.shared-cache-binary-loading inferior-shared-cache-only",
                        "platform select remote-ios --sysroot \(DebugSymbols.folder)",
                    ],
                ])
            }
            for path in breakpoints.keys { await send(path) }
            try await adapter.request("configurationDone")
            try await attach.value
            try check(run)
            if state != .paused { state = .running }
        } catch {
            if self.run == run {
                await stop()
                failure = error.localizedDescription
            }
            throw error
        }
        #endif
    }

    private func check(_ run: Int) throws {
        if self.run != run { throw CancellationError() }
    }

    /// Ends debugging and closes the app.
    func stop() async {
        guard isActive else { return }
        run += 1
        state = .idle
        clearStop()
        UIApplication.shared.isIdleTimerDisabled = false
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["debugger"])
        let adapter = adapter
        self.adapter = nil
        adapter?.close()
        #if !targetEnvironment(simulator)
        bridge?.close()
        bridge = nil
        session?.stop()
        session = nil
        #endif
        if server != nil {
            server = nil
            _ = try? await MacEngine.shared.runtime?.run(
                "/bin/sh", arguments: ["-c", "kill $(cat /tmp/excode-dap.pid) 2>/dev/null; true"], as: MacEngine.user)
        }
        // Last, since without it EXCode can be put to sleep in the middle of tidying up. Not if another run has begun.
        if state == .idle { assertion.setActive(false) }
    }

    // MARK: Control

    func resume() { control("continue") }
    func stepOver() { control("next") }
    func stepInto() { control("stepIn") }
    func stepOut() { control("stepOut") }

    private func control(_ command: String) {
        guard state == .paused, let adapter else { return }
        let thread = threadID
        state = .running
        clearStop()
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["debugger"])
        Task {
            do { try await adapter.request(command, ["threadId": thread]) } catch { failure = error.localizedDescription }
            // Back to the app, now that it's running and can be.
            if command == "continue", state == .running { show(appIdentifier) }
        }
    }

    func pause() {
        guard state == .running, let adapter else { return }
        let thread = threads.first?.id ?? threadID
        Task {
            do { try await adapter.request("pause", ["threadId": thread]) } catch { failure = error.localizedDescription }
        }
    }

    private func show(_ identifier: String) {
        #if !targetEnvironment(simulator)
        guard let session else { return }
        Task {
            do {
                try await DeviceSupport.perform { try session.show(identifier) }
            } catch {
                MacEngine.shared.note("Couldn’t show \(identifier): \(error.localizedDescription)")
            }
        }
        #endif
    }

    /// iOS lets nothing be brought forward over an app that's stopped, so a notification offers the way back.
    private func tellWhereItStopped() {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(appName) paused"
        content.body = (location.map { "\($0.file.lastPathComponent), line \($0.line). " } ?? "") + "Tap to return to EXCode."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "debugger", content: content, trigger: nil))
    }

    private func clearStop() {
        frames = []
        frameID = nil
        variables = []
        location = nil
        reason = ""
    }

    // MARK: Events

    private struct Stopped: Decodable {
        let reason: String?
        let description: String?
        let threadId: Int?
    }

    private func handle(_ event: DebugAdapter.Event) async {
        switch event.name {
        case "stopped":
            guard let stopped = try? JSONDecoder().decode(Stopped.self, from: event.body), let adapter else { return }
            state = .paused
            reason = stopped.description ?? stopped.reason ?? "Paused"
            struct Threads: Decodable { let threads: [Thread] }
            if let data = try? await adapter.request("threads") {
                threads = (try? JSONDecoder().decode(Threads.self, from: data))?.threads ?? []
            }
            await select(thread: stopped.threadId ?? threads.first?.id ?? 0)
            tellWhereItStopped()
        case "continued":
            if state == .paused {
                state = .running
                clearStop()
            }
        case "terminated", "exited":
            await stop()
        default:
            break
        }
    }

    func select(thread: Int) async {
        struct Stack: Decodable {
            struct Item: Decodable {
                struct Source: Decodable { let path: String?; let name: String? }
                let id: Int
                let name: String
                let line: Int
                let source: Source?
                let moduleId: String?
            }
            let stackFrames: [Item]
        }
        guard let adapter else { return }
        threadID = thread
        guard let data = try? await adapter.request("stackTrace", ["threadId": thread, "levels": 60]),
              let stack = try? JSONDecoder().decode(Stack.self, from: data), threadID == thread else { return }
        frames = stack.stackFrames.map { item in
            var file: URL?
            if let path = item.source?.path, path.hasPrefix(guest + "/") {
                file = project?.appending(path: String(path.dropFirst(guest.count + 1)))
            }
            return Frame(id: item.id, name: item.name, file: file, module: item.source?.name ?? "", line: item.line)
        }
        // A crash or a trap is deep in the system; the line of one's own that led there is what to look at.
        if let frame = frames.first(where: { $0.file != nil }) ?? frames.first { await select(frame: frame) }
    }

    func select(frame: Frame) async {
        frameID = frame.id
        if let file = frame.file {
            stops += 1
            location = Location(file: file, line: frame.line, stop: stops)
        }
        struct Scopes: Decodable {
            struct Item: Decodable { let name: String; let variablesReference: Int }
            let scopes: [Item]
        }
        guard let data = try? await adapter?.request("scopes", ["frameId": frame.id]),
              let locals = (try? JSONDecoder().decode(Scopes.self, from: data))?.scopes.first, frameID == frame.id else { return }
        var found = await children(of: locals.variablesReference, under: "", depth: 0)
        // Opens again what was open at the last stop.
        var index = 0
        while index < found.count {
            let variable = found[index]
            if variable.reference > 0, expanded.contains(variable.id) {
                found.insert(contentsOf: await children(of: variable.reference, under: variable.id, depth: variable.depth + 1),
                             at: index + 1)
            }
            index += 1
        }
        if frameID == frame.id { variables = found }
    }

    private func children(of reference: Int, under path: String, depth: Int) async -> [Variable] {
        struct Variables: Decodable {
            struct Item: Decodable {
                let name: String
                let value: String
                let type: String?
                let variablesReference: Int
            }
            let variables: [Item]
        }
        guard let data = try? await adapter?.request("variables", ["variablesReference": reference]),
              let found = try? JSONDecoder().decode(Variables.self, from: data) else { return [] }
        return found.variables.prefix(200).map {
            Variable(id: "\(path)/\($0.name)", name: $0.name, value: $0.value, type: $0.type ?? "",
                     reference: $0.variablesReference, depth: depth)
        }
    }

    func evaluate(_ expression: String) async throws -> String {
        struct Result: Decodable { let result: String }
        guard let data = try await adapter?.request("evaluate", ["expression": expression, "context": "repl"]) else { return "" }
        let text = try JSONDecoder().decode(Result.self, from: data).result
        MacEngine.shared.note("lldb-dap eval \(text)")
        return text
    }

    func toggle(_ variable: Variable) async {
        guard variable.reference > 0 else { return }
        if expanded.remove(variable.id) != nil {
            variables.removeAll { $0.id.hasPrefix(variable.id + "/") }
        } else {
            expanded.insert(variable.id)
            let more = await children(of: variable.reference, under: variable.id, depth: variable.depth + 1)
            if let index = variables.firstIndex(of: variable) { variables.insert(contentsOf: more, at: index + 1) }
        }
    }
}
