import Foundation
import SwiptermDarwin

/// Code completion from the Swift compiler inside macOS, through the `CodeComplete` helper over pipes.
@MainActor
final class CompletionService {
    static let shared = CompletionService()

    struct Item: Sendable {
        let label: String
        let insert: String
        let detail: String
        /// Where the cursor goes within `insert`; -1 for its end.
        let cursor: Int
    }

    private final class Session {
        /// The project on iOS and its copy inside macOS.
        let folder: URL
        let guest: String
        let files: Set<String>
        var process: DarwinProcess?
        var input: Int32 = -1
        /// Held for as long as the helper writes; letting go closes the pipe under it.
        var output: FileHandle?
        var buffer = Data()
        var nextID = 0
        /// Callers awaiting an answer, which comes as the whole message.
        var waiting: [Int: CheckedContinuation<Data?, Never>] = [:]
        /// The compiler's arguments, the same for every file.
        var arguments: [String] = []
        var reading: Task<Void, Never>?
        let writer = DispatchQueue(label: "completion.write")

        init(folder: URL, guest: String, files: Set<String>) {
            self.folder = folder
            self.guest = guest
            self.files = files
        }
    }

    private var folder: URL?
    private var session: Session?
    private var starting: Task<Void, Never>?
    private static let log = URL.libraryDirectory.appending(path: "completion.log")

    private init() {}

    /// The project being edited. The server starts with the first request.
    func open(_ folder: URL) {
        let folder = folder.pathExtension == "xcodeproj" ? folder.deletingLastPathComponent() : folder
        if self.folder != folder { stop() }
        self.folder = folder
    }

    func close() {
        stop()
        folder = nil
    }

    private func stop() {
        starting?.cancel()
        starting = nil
        guard let session else { return }
        self.session = nil
        session.reading?.cancel()
        try? session.process?.send(.kill)
        session.waiting.values.forEach { $0.resume(returning: nil) }
        session.waiting = [:]
        if session.input >= 0 {
            let input = session.input
            session.writer.async { Darwin.close(input) }
        }
    }

    /// Keeps the other files the server reads up to date.
    func saved(_ file: URL, text: String) {
        guard let session, let relative = relative(file, to: session.folder), let runtime = MacEngine.shared.runtime
        else { return }
        let target = "\(session.guest)/\(relative)"
        Task {
            if let url = try? await runtime.fileSystem.hostURL(for: target, writable: true) {
                try? Data(text.utf8).write(to: url)
            }
        }
    }

    /// Suggestions at a position given in UTF-8 bytes, where the name being typed begins.
    func completions(in file: URL, text: String, offset: Int, prefix: String) async -> [Item] {
        guard let (session, relative) = await ready(for: file) else { return [] }

        let reply = await request([
            "file": "\(session.guest)/\(relative)", "text": text, "offset": offset, "prefix": prefix,
            "arguments": session.arguments,
        ], session)
        let message = reply.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        if let error = message?["error"] as? String, !error.isEmpty { MacEngine.shared.note("Completion: \(error)") }
        return (message?["items"] as? [[String: Any]] ?? []).compactMap { item in
            guard let label = item["label"] as? String, let insert = item["insert"] as? String else { return nil }
            return Item(label: label, insert: insert, detail: item["detail"] as? String ?? "",
                        cursor: item["cursor"] as? Int ?? -1)
        }
    }

    enum Definition {
        case found(URL, offset: Int)
        /// Declared outside the project, in this module if known.
        case elsewhere(String)
        case unavailable
    }

    /// Where the name at a position, in UTF-8 bytes, is declared.
    func definition(in file: URL, text: String, offset: Int) async -> Definition {
        guard let (session, relative) = await ready(for: file) else { return .unavailable }
        let reply = await request([
            "kind": "definition", "file": "\(session.guest)/\(relative)", "text": text, "offset": offset,
            "arguments": session.arguments,
        ], session)
        guard let message = reply.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              let found = message["definition"] as? [String: Any]
        else { return .unavailable }
        let path = found["file"] as? String ?? ""
        guard path.hasPrefix(session.guest + "/"), let at = found["offset"] as? Int else {
            return .elsewhere(found["module"] as? String ?? "")
        }
        return .found(session.folder.appending(path: String(path.dropFirst(session.guest.count + 1))), offset: at)
    }

    /// The compiler's errors and warnings for the file as typed; nil when it can't be asked.
    func diagnostics(in file: URL, text: String) async -> [Builder.Problem]? {
        guard let (session, relative) = await ready(for: file), let runtime = MacEngine.shared.runtime else { return nil }
        let path = "\(session.guest)/\(relative)"
        guard let url = try? await runtime.fileSystem.hostURL(for: path, writable: true),
              (try? Data(text.utf8).write(to: url)) != nil
        else { return nil }
        let reply = await request(["kind": "diagnose", "file": path, "arguments": session.arguments], session)
        guard let message = reply.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              let found = message["diagnostics"] as? [[String: Any]]
        else { return nil }
        if let error = message["error"] as? String, !error.isEmpty {
            MacEngine.shared.note("Completion: \(error)")
            return nil
        }
        return found.compactMap { item in
            guard item["file"] as? String == path, let words = item["message"] as? String else { return nil }
            let fixes = (item["fixes"] as? [[String: Any]] ?? []).compactMap { fix -> Builder.Fix? in
                guard let title = fix["title"] as? String, let edits = fix["edits"] as? [[String: Any]] else { return nil }
                return Builder.Fix(title: title, edits: edits.compactMap { edit in
                    guard let offset = edit["offset"] as? Int, let length = edit["length"] as? Int,
                          let replacement = edit["text"] as? String else { return nil }
                    return .init(offset: offset, length: length, text: replacement)
                })
            }
            return Builder.Problem(isError: item["error"] as? Bool == true, message: words, file: file,
                                   line: item["line"] as? Int ?? 1, column: item["column"] as? Int ?? 1,
                                   fixes: fixes, checked: text)
        }
    }

    /// The helper, started if need be, and the file's path within the project.
    private func ready(for file: URL) async -> (Session, String)? {
        guard file.pathExtension == "swift", let folder, let relative = relative(file, to: folder),
              MacEngine.shared.state == .running, let runtime = MacEngine.shared.runtime
        else { return nil }
        // A file made or removed since the helper started needs it to start again.
        if let session, !session.files.contains(relative)
            || !session.files.allSatisfy({ FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }) {
            stop()
        }
        if session == nil {
            if starting == nil {
                starting = Task {
                    do { try await start(folder, in: runtime) } catch {
                        MacEngine.shared.note("Completion: \(error.localizedDescription)")
                        stop()
                    }
                    starting = nil
                }
            }
            await starting?.value
        }
        // One question at a time: what was typed past while waiting isn't asked at all.
        while let session, !session.waiting.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard let session, !Task.isCancelled else { return nil }
        return (session, relative)
    }

    /// For when files changed underneath, such as after switching branches.
    func reset() { stop() }

    // MARK: Starting

    private func start(_ folder: URL, in runtime: DarwinRuntime) async throws {
        guard try await !runtime.installedXcodes().isEmpty else { return }
        let user = MacEngine.user
        let environment = try await Builder.environment(in: runtime)
        let guest = "/Users/\(user)/Completion/\(folder.lastPathComponent)"

        _ = try await runtime.run("/bin/rm", arguments: ["-rf", guest], as: "root")
        try await runtime.fileSystem.createDirectory(guest, withIntermediateDirectories: true)
        let destination = try await runtime.fileSystem.hostURL(for: guest, writable: true)
        try await Builder.copyContents(of: folder, to: destination)

        let project = Self.settings(of: folder)
        var sources: [String] = []
        let walker = FileManager.default.enumerator(atPath: destination.path)
        while let path = walker?.nextObject() as? String {
            let parts = path.split(separator: "/")
            // Tests import modules that aren't built here.
            if path.hasSuffix(".swift"), parts.last != "Package.swift", !parts.contains(where: { $0.hasSuffix("Tests") }) {
                sources.append(path)
            }
        }
        let xcrun = { (arguments: [String]) in
            try await runtime.run("/usr/bin/xcrun", arguments: arguments, as: user, environment: environment)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let sdk = try await xcrun(["--sdk", "iphoneos", "--show-sdk-path"])
        // .../Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc
        let toolchain = URL(filePath: try await xcrun(["--find", "swiftc"])).deletingLastPathComponent()
            .deletingLastPathComponent().path
        let arguments = [
            "-module-name", project.module, "-sdk", sdk, "-target", "arm64-apple-ios\(project.target)",
            "-swift-version", project.swift,
        ] + sources.map { "\(guest)/\($0)" }
            + (await Builder.packageArguments(for: folder, linking: false, in: runtime))
        let server = "\(guest)/.CodeComplete"
        guard let packed = Bundle.main.url(forResource: "CodeComplete", withExtension: "deflate") else { return }
        let helper = try (Data(contentsOf: packed) as NSData).decompressed(using: .zlib) as Data
        try await runtime.fileSystem.writeFile(server, contents: helper, permissions: 0o755)
        _ = try await runtime.run("/usr/sbin/chown", arguments: ["-R", user, "/Users/\(user)/Completion"], as: "root")

        let input = Pipe(), output = Pipe()
        try Data().write(to: Self.log)
        let errors = try FileHandle(forWritingTo: Self.log)
        let process = try await runtime.spawn(DarwinProcess.Configuration(
            user: user, executablePath: server,
            arguments: ["\(toolchain)/lib/sourcekitdInProc.framework/Versions/A/sourcekitdInProc"],
            environment: environment, workingDirectory: guest,
            standardInput: .fileDescriptor(input.fileHandleForReading.fileDescriptor),
            standardOutput: .fileDescriptor(output.fileHandleForWriting.fileDescriptor),
            standardError: .fileDescriptor(errors.fileDescriptor), startsSession: true
        ))
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        try? errors.close()

        let session = Session(folder: folder, guest: guest, files: Set(sources))
        session.process = process
        session.arguments = arguments
        session.output = output.fileHandleForReading
        session.input = dup(input.fileHandleForWriting.fileDescriptor)
        try? input.fileHandleForWriting.close()
        // Writing to a server that has quit must fail, not end the app.
        _ = fcntl(session.input, F_SETNOSIGPIPE, 1)

        let (chunks, continuation) = AsyncStream.makeStream(of: Data.self)
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(data)
            }
        }
        session.reading = Task { [weak self] in
            for await chunk in chunks { self?.receive(chunk, session) }
            // The server is gone: the next request starts another.
            if let self, self.session === session { self.stop() }
        }
        self.session = session
    }

    /// The few build settings completion depends on, as written in the Xcode project.
    private static func settings(of folder: URL) -> (module: String, target: String, swift: String) {
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let project = contents.first { $0.hasSuffix(".xcodeproj") }
        let text = project.flatMap {
            try? String(contentsOf: folder.appending(path: $0).appending(path: "project.pbxproj"), encoding: .utf8)
        } ?? ""
        func value(_ key: String) -> String? {
            text.firstMatch(of: try! Regex("\(key) = \"?([0-9.]+)\"?;")).flatMap { $0.output[1].substring.map(String.init) }
        }
        let name = project.map { String($0.dropLast(".xcodeproj".count)) } ?? folder.lastPathComponent
        let module = String(name.map { $0.isLetter || $0.isNumber ? $0 : "_" })
        var swift = value("SWIFT_VERSION") ?? "5"
        if swift.hasSuffix(".0") { swift.removeLast(2) }
        return (module, value("IPHONEOS_DEPLOYMENT_TARGET") ?? deploymentVersion, swift)
    }

    // MARK: Protocol

    private func send(_ message: [String: Any], _ session: Session) {
        guard session.input >= 0, let body = try? JSONSerialization.data(withJSONObject: message) else { return }
        var data = Data("\(body.count)\n".utf8)
        data.append(body)
        let input = session.input
        session.writer.async {
            data.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let written = write(input, bytes.baseAddress! + sent, bytes.count - sent)
                    if written <= 0 { return }
                    sent += written
                }
            }
        }
    }

    private func request(_ message: [String: Any], _ session: Session) async -> Data? {
        session.nextID += 1
        let id = session.nextID
        var message = message
        message["id"] = id
        // A helper that stops answering mustn't leave the caller waiting.
        let timeout = Task {
            try await Task.sleep(for: .seconds(120))
            MacEngine.shared.note("Completion: no answer")
            stop()
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            session.waiting[id] = continuation
            send(message, session)
        }
    }

    private func receive(_ chunk: Data, _ session: Session) {
        session.buffer.append(chunk)
        while let newline = session.buffer.firstIndex(of: UInt8(ascii: "\n")) {
            guard let length = Int(String(decoding: session.buffer[session.buffer.startIndex..<newline], as: UTF8.self))
            else {
                session.buffer = Data(session.buffer[session.buffer.index(after: newline)...])
                continue
            }
            let start = session.buffer.index(after: newline)
            guard session.buffer.distance(from: start, to: session.buffer.endIndex) >= length else { return }
            let end = session.buffer.index(start, offsetBy: length)
            let body = Data(session.buffer[start..<end])
            session.buffer = Data(session.buffer[end...])
            let message = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            if let id = message?["id"] as? Int { session.waiting.removeValue(forKey: id)?.resume(returning: body) }
        }
    }

    private func relative(_ file: URL, to folder: URL) -> String? {
        let base = folder.resolvingSymlinksInPath().path + "/"
        let path = file.resolvingSymlinksInPath().path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }
}
