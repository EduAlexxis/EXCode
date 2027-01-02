import Foundation
import Perception
import SwiptermDarwin

/// The macOS container inside the app. There is one for all windows.
@MainActor @Perceptible
final class MacEngine {
    static let shared = MacEngine()

    enum State: Equatable { case stopped, starting, running }

    /// Making the disk and account that macOS keeps its files in, which the first launch has to do.
    enum Preparation: Equatable { case preparing, ready, failed(String) }

    private(set) var state = State.stopped
    private(set) var preparation = Preparation.preparing
    /// Set while a build that doesn't carry macOS fetches it.
    private(set) var isDownloading = false
    /// How far the disk of an earlier version is converted, while it is.
    private(set) var conversion: Double?
    private(set) var log: [String] = [] {
        // Kept on disk too, to see afterwards what happened.
        didSet {
            try? log.joined(separator: "\n").write(to: Self.logFile, atomically: true, encoding: .utf8)
            for line in log.dropFirst(oldValue.count) { AppLog.write("macOS: \(line)") }
        }
    }
    private(set) var hasCertificate = SigningCertificate.load() != nil
    @PerceptionIgnored private(set) var runtime: DarwinRuntime?

    /// The account that programs run as.
    static let user = "dev"
    private static let logFile = URL.libraryDirectory.appending(path: "console.log")

    private init() {}

    /// Throws when the password is wrong or the certificate doesn't fit this app.
    func importCertificate(_ pkcs12: Data, password: String) throws {
        guard let directory = Self.directory else { throw Failure.noAppGroup }
        let caches = directory.appendingPathComponent("Library/Caches")
        var certificate = SigningCertificate(pkcs12: pkcs12, password: password)
        do {
            _ = try certificate.makeSigner(in: caches)
        } catch {
            // iOS can't read every .p12 in the newer format, so try once more in the older one.
            guard let legacy = ModernPKCS12.legacy(pkcs12, password: password) else { throw error }
            certificate = SigningCertificate(pkcs12: legacy, password: password)
            _ = try certificate.makeSigner(in: caches)
        }
        try certificate.save()
        hasCertificate = true
        Task { await start() }
    }

    func note(_ line: String) {
        log.append(line)
    }

    func report(_ error: Error) {
        log.append("Error: \(AppLog.describe(error))")
    }

    /// Called as soon as the app opens. It needs no certificate, so it's done by the time setting up gets to macOS.
    func prepare() async {
        preparation = .preparing
        do {
            try await makeData()
            preparation = .ready
        } catch {
            report(error)
            preparation = .failed(error.localizedDescription)
        }
    }

    /// Called when the app opens, so that macOS is ready by the time a project is.
    func startIfSetUp() async {
        if hasCertificate { await start() }
    }

    @PerceptionIgnored private var data: Task<Void, any Error>?

    /// Both opening the app and starting macOS need it, whichever comes first. A failure is tried again the next time.
    private func makeData() async throws {
        let task = data ?? Task {
            guard let directory = Self.directory else { throw Failure.noAppGroup }
            let image = try await Self.systemImage(in: directory)
            try await Self.makeData(in: directory, image: image)
        }
        data = task
        do {
            try await task.value
        } catch {
            data = nil
            throw error
        }
    }

    private static func systemImage(in directory: URL) async throws -> URL {
        defer { shared.isDownloading = false }
        return try await SystemImage.url(in: directory) {
            Task { @MainActor in
                shared.isDownloading = true
                shared.note("Downloading macOS (41 MB)…")
            }
        }
    }

    @concurrent
    static func makeData(in directory: URL, image: URL) async throws {
        let support = directory.appendingPathComponent("Library/Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let data = support.appendingPathComponent("Data", isDirectory: true)
        try await convertDiskImage(at: data)
        if !FileManager.default.fileExists(atPath: data.path) {
            // A folder, not a disk image: EXCode reads and writes the files of macOS itself, which an image rules out.
            _ = try await DarwinDataVolume.create(at: data, format: .fakefs)
        }
        let userMarker = support.appendingPathComponent("user-created")
        if !FileManager.default.fileExists(atPath: userMarker.path) {
            try await DarwinDataVolume(url: data).createUser(
                name: user, realName: user, userID: 501, groupID: 20,
                shell: "/bin/zsh", password: nil, administrator: true, systemImage: image
            )
            try Data().write(to: userMarker)
        }
        // The system that earlier versions of EXCode unpacked; the engine now reads the image as it is.
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("DarwinSystem", isDirectory: true))
    }

    /// Versions up to 1.0.3 made the disk of a new install as a disk image, which building can't work with. Such a
    /// disk is copied into a folder, with everything on it, and only then removed.
    @concurrent
    private static func convertDiskImage(at data: URL) async throws {
        let files = FileManager.default
        let support = data.deletingLastPathComponent()
        let old = support.appendingPathComponent("Data.old")
        let new = support.appendingPathComponent("Data.new", isDirectory: true)
        let archive = support.appendingPathComponent("Data.tar.gz")
        // Closed between the two renames at the end: the image is still the disk.
        if !files.fileExists(atPath: data.path), files.fileExists(atPath: old.path) {
            try files.moveItem(at: old, to: data)
        }
        // What an interrupted try left.
        for leftover in [old, new, archive] where files.fileExists(atPath: leftover.path) {
            try files.removeItem(at: leftover)
        }
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: data.path, isDirectory: &isFolder), !isFolder.boolValue else { return }

        let volume = DarwinDataVolume(url: data)
        let size = try volume.size
        let free = try support.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage ?? 0
        // The compressed copy and the new folder are both there before the image goes.
        let needed = size + size / 2 + (1 << 30)
        guard free > needed else { throw Failure.noRoomToConvert(needed) }
        AppLog.write("Converting the macOS disk image to a folder: \(size >> 20) MB, \(free >> 20) MB free")

        @Sendable func report(_ fraction: Double) {
            Task { @MainActor in
                if shared.conversion != nil { shared.conversion = fraction }
            }
        }
        await MainActor.run {
            shared.conversion = 0
            AppLifecycle.shared.conversionChanged()
        }
        defer {
            Task { @MainActor in
                shared.conversion = nil
                AppLifecycle.shared.conversionChanged()
            }
        }
        do {
            try await volume.export(to: archive) { report($0 / 2) }
            _ = try await DarwinDataVolume.create(at: new, format: .fakefs, importing: archive) { report(0.5 + $0 / 2) }
            guard files.fileExists(atPath: new.appendingPathComponent("Users").path) else {
                throw EngineFailure(message: "The converted macOS disk is incomplete.")
            }
            try files.moveItem(at: data, to: old)
            try files.moveItem(at: new, to: data)
        } catch {
            AppLog.write("Converting the disk failed: \(AppLog.describe(error))")
            try? files.removeItem(at: new)
            try? files.removeItem(at: archive)
            throw error
        }
        try? files.removeItem(at: old)
        try? files.removeItem(at: archive)
        AppLog.write("The macOS disk is converted")
    }

    @PerceptionIgnored private var tools: Task<Void, any Error>?

    /// Installs what Xcode needs, once. A failure is tried again the next time.
    func installTools() async throws {
        guard let runtime else { throw Failure.notRunning }
        let task = tools ?? Task {
            try await XcodeTools.install(in: runtime, as: Self.user) { line in
                await MainActor.run { MacEngine.shared.log.append(line) }
            }
        }
        tools = task
        do {
            try await task.value
        } catch {
            tools = nil
            throw error
        }
    }

    /// Boots the container and runs a first command in it.
    func start() async {
        guard state == .stopped else { return }
        state = .starting
        do {
            guard let directory = Self.directory else { throw Failure.noAppGroup }
            guard let certificate = SigningCertificate.load() else { throw Failure.noCertificate }
            guard let launcher = DarwinExtensionLauncher(failed: { error in
                Task { @MainActor in MacEngine.shared.report(error) }
            }), DarwinExtensionLauncher.isSupported else { throw Failure.noExtension }
            log.append("Starting macOS. The first start after an update takes longer…")
            try await makeData()
            let runtime = try await Self.boot(
                in: directory, image: try await Self.systemImage(in: directory), certificate: certificate, launcher: launcher
            )
            self.runtime = runtime
            log.append("$ echo && uname -a")
            let output = try await runtime.run(
                "/bin/sh", arguments: ["-c", "echo Hello from macOS; uname -a"], as: "root"
            )
            log.append(String(describing: output).trimmingCharacters(in: .newlines))
            try await runtime.startServices(for: Self.user)
            state = .running
            DeviceHub.shared.attach(runtime)
            Task { await BuildCommands.serve(runtime) }
            // An agent installed by hand is told how to build here too.
            Task { await AgentStore.shared.refresh() }
            // Set up now, so that installing Xcode doesn't find out late that they're missing.
            Task {
                do { try await installTools() } catch { report(error) }
            }
        } catch {
            report(error)
            DeviceHub.shared.detach()
            try? await runtime?.shutdown()
            runtime = nil
            state = .stopped
        }
    }

    @concurrent
    static func boot(
        in directory: URL, image: URL, certificate: SigningCertificate, launcher: DarwinExtensionLauncher
    ) async throws -> DarwinRuntime {
        let support = directory.appendingPathComponent("Library/Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let data = support.appendingPathComponent("Data", isDirectory: true)
        let run = support.appendingPathComponent("DarwinRun", isDirectory: true)
        if FileManager.default.fileExists(atPath: run.path) {
            try await DarwinRuntime.cleanup(run: run)
        }
        let signer = try certificate.makeSigner(in: directory.appendingPathComponent("Library/Caches"))
        return try await DarwinRuntime(.init(
            data: data, run: run, hostname: "workspace",
            workers: DarwinWorkers(
                launcher: launcher, signer: signer, jit: JITDebugger.shared,
                jitHistory: directory.appendingPathComponent("Library/Caches/DarwinJITHistory")
            ),
            systemImage: image,
            failureHandler: { error in
                Task { @MainActor in MacEngine.shared.report(error) }
            }
        ))
    }

    /// Shared with the extension that runs the processes.
    private static var directory: URL? {
        AppGroup.container
    }

    enum Failure: LocalizedError {
        case noAppGroup, noCertificate, noExtension, notRunning
        case noRoomToConvert(Int64)

        var errorDescription: String? {
            switch self {
            case .noAppGroup: "EXCode can’t open its App Group."
            case .noCertificate: "Import your developer certificate first."
            case .notRunning: "macOS isn’t running."
            case .noExtension: "This device can’t start the extension that runs macOS programs."
            case let .noRoomToConvert(needed):
                "EXCode has to repair its macOS disk, which takes about \(needed.formatted(.byteCount(style: .file))) of free space. Free some up and open EXCode again."
            }
        }
    }
}
