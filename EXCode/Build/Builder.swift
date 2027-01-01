// The steps follow the build, iinstall, binstall and ipa commands of the Swipterm fork (Device/DeviceSetup.swift),
// Copyright (C) 2026 nekohasekai, GPLv3 or later. Changed for EXCode on 2026-12-29.

import Foundation
import Perception
import SwiptermDarwin
import UIKit

/// Builds a project with the Xcode inside macOS, and installs or packages what it made.
@MainActor @Perceptible
final class Builder {
    static let shared = Builder()

    enum Action {
        /// Compile and sign.
        case build
        /// Install what the last build made.
        case install
        /// Build and install.
        case run
        /// Build, install and run under the debugger.
        case debug
        /// Package an unsigned .ipa, for sideloading tools to sign.
        case ipa
        /// Compile without signing, which touches nothing on the developer account.
        case compile
    }

    struct TeamChoice: Identifiable, Hashable, Codable {
        let account: String
        let team: XcodeTeam
        var id: String { team.id }
    }

    struct Fix: Hashable {
        /// Positions count UTF-8 bytes from the start of the file.
        struct Edit: Hashable {
            let offset: Int
            let length: Int
            let text: String
        }
        let title: String
        let edits: [Edit]
    }

    /// An error or warning from the last build. `file` is nil when it isn't about a place in the code.
    struct Problem: Identifiable, Hashable {
        let isError: Bool
        let message: String
        var file: URL?
        var line = 0
        var column = 0
        /// What the compiler suggests, and the text it was said about.
        var fixes: [Fix] = []
        var checked = ""
        var id: Self { self }
    }

    /// What the last build of a project found, for choosing between them.
    func schemes(of project: Project) -> [String] {
        UserDefaults.standard.stringArray(forKey: "schemes.\(Self.stable(project.id))") ?? []
    }

    func scheme(of project: Project) -> String? {
        UserDefaults.standard.string(forKey: "scheme.\(Self.stable(project.id))")
    }

    func setScheme(_ scheme: String?, of project: Project) {
        UserDefaults.standard.set(scheme, forKey: "scheme.\(Self.stable(project.id))")
        settingsChanged += 1
    }

    func configuration(of project: Project) -> String {
        UserDefaults.standard.string(forKey: "configuration.\(Self.stable(project.id))") ?? "Debug"
    }

    func setConfiguration(_ configuration: String, of project: Project) {
        UserDefaults.standard.set(configuration, forKey: "configuration.\(Self.stable(project.id))")
        settingsChanged += 1
    }

    /// Makes views read the choices above again.
    private(set) var settingsChanged = 0
    private(set) var problems: [Problem] = []
    /// What the compiler says about edited files as they are now, by path. It replaces the build's word on them.
    private(set) var live: [String: [Problem]] = [:]

    func setLive(_ problems: [Problem], for file: URL) { live[file.resolvingSymlinksInPath().path] = problems }
    func forgetLive() { live = [:] }

    /// The last build's problems, brought up to date by the live ones.
    func problems(in project: Project) -> [Problem] {
        let folder = project.url.pathExtension == "xcodeproj" ? project.url.deletingLastPathComponent() : project.url
        let root = folder.resolvingSymlinksInPath().path + "/"
        let built = projectID == project.id
            ? problems.filter { $0.file.map { live[$0.resolvingSymlinksInPath().path] == nil } ?? true }
            : []
        return built + live.filter { $0.key.hasPrefix(root) }.sorted { $0.key < $1.key }.flatMap(\.value)
    }

    /// The project the problems and output are about.
    private(set) var projectID: Project.ID?
    /// Where the project was copied to inside macOS and where it came from, to point problems at the real files.
    @PerceptionIgnored private var mirror: (guest: String, folder: URL)?
    private(set) var output: [String] = []
    /// Given each line as it comes, for the command in a terminal that asked for this build.
    @PerceptionIgnored var listener: ((String) -> Void)?
    var mirrorPath: String? { mirror?.guest }
    /// The same, in everyday words and without the tools' own chatter, for when verbose output is off.
    private(set) var plainOutput: [String] = []
    private(set) var status: String?
    private(set) var isBuilding = false
    #if !targetEnvironment(simulator)
    @PerceptionIgnored private var session: AppSession?
    #endif
    /// Keeps EXCode running behind the app it opened, to go on listening to it.
    @PerceptionIgnored private let listening = BackgroundAssertion()

    /// Set while waiting for the user to pick one of several teams.
    private(set) var teamChoices: [TeamChoice]?

    @PerceptionIgnored private var task: Task<Void, Never>?
    /// Whether the log file is from the command on screen.
    @PerceptionIgnored private var hasLogFile = false
    @PerceptionIgnored private var teamWaiter: CheckedContinuation<TeamChoice?, Never>?
    @PerceptionIgnored private let assertion = BackgroundAssertion()

    /// The whole output of the last command, for looking into failures.
    private static let logFile = URL.libraryDirectory.appending(path: "build.log")
    private static let home = "/Users/\(MacEngine.user)"

    private init() {}

    func start(_ action: Action, project: Project) {
        guard task == nil else { return }
        stopApp()
        output = []
        plainOutput = []
        repeated = ("", 0)
        if action != .install {
            problems = []
            live = [:]
            projectID = project.id
        }
        hasLogFile = false
        isBuilding = true
        assertion.setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            do {
                try await perform(action, project: project)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    finish("Stopped")
                } else {
                    AppLog.write("Build failed at \(status) \(AppLog.describe(error))")
                    append("error: \(AppLog.describe(error))")
                    // A failure outside the compiler, such as signing, is a problem too.
                    if !problems.contains(where: \.isError) {
                        problems.append(Problem(isError: true, message: error.localizedDescription))
                    }
                    finish("Failed")
                }
            }
            isBuilding = false
            task = nil
            assertion.setActive(false)
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// Closes the app opened after installing, if it's still being followed.
    private func stopApp() {
        #if !targetEnvironment(simulator)
        session?.stop()
        session = nil
        Task { await Debugger.shared.stop() }
        AppLogWindow.shared.stop()
        #endif
        listening.setActive(false)
    }

    func stop() {
        Task { await Debugger.shared.stop() }
        chooseTeam(nil)
        task?.cancel()
    }

    func chooseTeam(_ choice: TeamChoice?) {
        teamChoices = nil
        teamWaiter?.resume(returning: choice)
        teamWaiter = nil
    }

    func forgetTeam(of project: Project) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "team.\(Self.stable(project.id))")
        // Registering is checked again too, in case the device was removed from the team.
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("registered.") {
            defaults.removeObject(forKey: key)
        }
    }

    /// Everything there is to know for reporting a problem: how macOS started, the steps, and what `xcodebuild` wrote,
    /// including the lines the Console leaves out.
    var fullLog: String {
        var sections = [MacEngine.shared.log, output].filter { !$0.isEmpty }.map { $0.joined(separator: "\n") }
        if hasLogFile, let text = try? String(contentsOf: Self.logFile, encoding: .utf8) {
            sections.append("--- Full build output ---\n" + text)
        }
        return sections.joined(separator: "\n\n")
    }

    // MARK: Steps

    private func perform(_ action: Action, project: Project) async throws {
        step("Waiting for macOS")
        await MacEngine.shared.startIfSetUp()
        while MacEngine.shared.state == .starting { try await Task.sleep(for: .milliseconds(300)) }
        guard let runtime = MacEngine.shared.runtime else {
            throw EngineFailure(message: "macOS isn’t running. Import your certificate in Settings › Build & Run.")
        }
        guard try await !runtime.installedXcodes().isEmpty else {
            throw EngineFailure(message: "Install Xcode in Settings › Components first.")
        }

        let folder = project.url.pathExtension == "xcodeproj" ? project.url.deletingLastPathComponent() : project.url
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let projects = contents.filter { $0.hasSuffix(".xcodeproj") }.sorted()
        guard let xcodeproj = projects.first(where: { $0 == "\(project.name).xcodeproj" }) ?? projects.first else {
            throw EngineFailure(message: "There’s no Xcode project in this folder. Only Xcode projects build for now.")
        }
        let key = Self.key(of: folder)
        let guest = "\(Self.home)/Projects/\(key)"
        let derived = Self.derivedData(of: folder) + (action == .ipa ? "-ipa" : "")
        // Optimised code can't be stepped through or looked into.
        let configuration = action == .ipa ? "Release" : action == .debug ? "Debug" : configuration(of: project)
        let products = "\(derived)/Build/Products/\(configuration)-iphoneos"

        if action == .install {
            let app = try await install(from: products, in: runtime)
            return await open(app, from: folder, otherwise: "Installed")
        }

        // Finding out early that the device can't be reached saves a whole build.
        var device: (identifier: String, name: String)?
        if action == .run || action == .debug { device = try await deviceIdentity() }
        if action == .build { device = try? await deviceIdentity() }

        var signing = ["CODE_SIGNING_ALLOWED=NO"]
        if action == .run || action == .build || action == .debug {
            let choice = try await team(for: project, in: runtime)
            // Once is enough for each team.
            if let device {
                let registered = "registered.\(choice.team.id).\(device.identifier)"
                if !UserDefaults.standard.bool(forKey: registered) {
                    step("Registering this device with \(choice.team.name)")
                    let _: XcodeAccounts.Done = try await XcodeAccounts.run(
                        "register", account: choice.account, [choice.team.id, device.identifier, device.name], in: runtime
                    )
                    UserDefaults.standard.set(true, forKey: registered)
                }
            }
            if choice.team.id == SigningCertificate.teamIdentifier {
                try await addCertificate(to: runtime)
            }
            signing = ["-allowProvisioningUpdates", "DEVELOPMENT_TEAM=\(choice.team.id)"]
        }

        mirror = (guest, folder)
        step("Copying the project into macOS")
        try await copy(folder, to: guest, in: runtime)

        let workspace = String(xcodeproj.dropLast(".xcodeproj".count)) + ".xcworkspace"
        let container = contents.contains(workspace)
            ? ["-workspace", "\(guest)/\(workspace)"] : ["-project", "\(guest)/\(xcodeproj)"]
        // Packages bring code that runs while building, which can't be sandboxed a second time in here.
        let packages = ["-skipPackagePluginValidation", "-skipMacroValidation",
                        "-IDEPackageSupportDisableManifestSandbox=YES", "-IDEPackageSupportDisablePluginExecutionSandbox=YES"]
        let environment = try await Self.environment(in: runtime)

        step("Reading the schemes")
        let list = try await runtime.run(
            "/usr/bin/xcodebuild", arguments: ["-list", "-json"] + container + packages,
            as: MacEngine.user, environment: environment, workingDirectory: guest
        )
        let json = try JSONSerialization.jsonObject(with: Data(list.drop { $0 != "{" }.utf8)) as? [String: Any]
        let entry = (json?["project"] ?? json?["workspace"]) as? [String: Any]
        let schemes = entry?["schemes"] as? [String] ?? []
        UserDefaults.standard.set(schemes, forKey: "schemes.\(Self.stable(project.id))")
        settingsChanged += 1
        let chosen = self.scheme(of: project).flatMap { schemes.contains($0) ? $0 : nil }
        guard let scheme = chosen ?? schemes.first(where: { "\($0).xcodeproj" == xcodeproj }) ?? schemes.first else {
            throw EngineFailure(message: "The project has no schemes.")
        }

        step("Building \(scheme)")
        _ = try? await runtime.run("/bin/rm", arguments: ["-rf", products], as: MacEngine.user)
        try await stream(
            "/usr/bin/xcodebuild",
            container + [
                "-scheme", scheme, "-configuration", configuration,
                "-destination", "generic/platform=iOS", "-derivedDataPath", derived,
            ] + packages + signing + ["build"],
            directory: guest, environment: environment, in: runtime
        )
        // The versions that were picked belong to the project, so that the next build uses the same ones.
        await keepResolvedPackages(of: xcodeproj, from: guest, to: folder, in: runtime)

        switch action {
        case .run:
            let app = try await install(from: products, in: runtime)
            await open(app, from: folder, otherwise: "Installed. Tap the app’s icon to open it.")
        case .debug:
            let app = try await install(from: products, in: runtime)
            try await debug(app, product: "\(products)/\(app.lastPathComponent)", guest: guest, folder: folder, in: runtime)
        case .ipa:
            let ipas = URL.documentsDirectory.appending(path: ProjectStore.ipaFolderName, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: ipas, withIntermediateDirectories: true)
            try await package(from: products, into: ipas, in: runtime, environment: environment)
        default:
            finish("Build succeeded")
        }
    }

    private static func key(of folder: URL) -> String {
        "\(folder.lastPathComponent)-\(checksum(stable(folder.path)))"
    }

    private static func derivedData(of folder: URL) -> String { "\(home)/Library/Developer/EXCode/\(key(of: folder))" }

    private func keepResolvedPackages(of xcodeproj: String, from guest: String, to folder: URL, in runtime: DarwinRuntime) async {
        let path = "\(xcodeproj)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
        guard let built = try? await runtime.fileSystem.hostURL(for: "\(guest)/\(path)", writable: false),
              let data = try? Data(contentsOf: built) else { return }
        let kept = folder.appending(path: path)
        guard data != (try? Data(contentsOf: kept)) else { return }
        try? FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: kept)
    }

    /// What the compiler needs to use a project's packages outside `xcodebuild`, taken from its last build. `linking`
    /// adds their code too. Empty when there are no packages or nothing has been built.
    static func packageArguments(for folder: URL, linking: Bool, in runtime: DarwinRuntime) async -> [String] {
        guard (try? SwiftPackages(projectURL: folder).list())?.isEmpty == false else { return [] }
        let build = "\(derivedData(of: folder))/Build"
        for configuration in ["Debug", "Release"] {
            let products = "\(build)/Products/\(configuration)-iphoneos"
            guard let host = try? await runtime.fileSystem.hostURL(for: products, writable: false),
                  let contents = try? FileManager.default.contentsOfDirectory(atPath: host.path),
                  contents.contains(where: { $0.hasSuffix(".o") || $0.hasSuffix(".swiftmodule") }) else { continue }
            var arguments = ["-I", products, "-F", "\(products)/PackageFrameworks"]
            // Packages with C code describe it here.
            let maps = "\(build)/Intermediates.noindex/GeneratedModuleMaps-iphoneos"
            if let host = try? await runtime.fileSystem.hostURL(for: maps, writable: false) {
                for map in (try? FileManager.default.contentsOfDirectory(atPath: host.path)) ?? [] where map.hasSuffix(".modulemap") {
                    arguments += ["-Xcc", "-fmodule-map-file=\(maps)/\(map)"]
                }
            }
            // Or bring the description with their source.
            let checkouts = "\(derivedData(of: folder))/SourcePackages/checkouts"
            if let host = try? await runtime.fileSystem.hostURL(for: checkouts, writable: false) {
                let walker = FileManager.default.enumerator(atPath: host.path)
                while let path = walker?.nextObject() as? String {
                    let parts = path.split(separator: "/")
                    if parts.last == "module.modulemap", parts.contains("Sources") {
                        arguments += ["-Xcc", "-fmodule-map-file=\(checkouts)/\(path)"]
                    }
                }
            }
            if linking { arguments += contents.filter { $0.hasSuffix(".o") }.sorted().map { "\(products)/\($0)" } }
            return arguments
        }
        return []
    }

    static func environment(in runtime: DarwinRuntime) async throws -> [String: String] {
        let user = MacEngine.user
        let temporary = try await runtime.run("/usr/bin/getconf", arguments: ["DARWIN_USER_TEMP_DIR"], as: user)
        let developer = try await runtime.run("/usr/bin/xcode-select", arguments: ["-p"], as: user)
        return [
            "HOME": home, "USER": user, "LOGNAME": user, "SHELL": "/bin/zsh", "LANG": "en_US.UTF-8",
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": temporary.trimmingCharacters(in: .newlines),
            "DEVELOPER_DIR": developer.trimmingCharacters(in: .newlines),
        ]
    }

    private static func teams(of accounts: [String], in runtime: DarwinRuntime) async throws -> [TeamChoice] {
        var choices: [TeamChoice] = []
        for account in accounts {
            let teams: [XcodeTeam] = try await XcodeAccounts.run("teams", account: account, in: runtime)
            for team in teams where team.kind != .appStoreConnect && !choices.contains(where: { $0.id == team.id }) {
                choices.append(TeamChoice(account: account, team: team))
            }
        }
        return choices
    }

    /// The teams of every account signed in, for choosing one ahead of a build.
    func availableTeams() async throws -> [TeamChoice] {
        await MacEngine.shared.startIfSetUp()
        while MacEngine.shared.state == .starting { try await Task.sleep(for: .milliseconds(300)) }
        guard let runtime = MacEngine.shared.runtime else { throw EngineFailure(message: "macOS isn’t running.") }
        return try await Self.teams(of: try await runtime.xcodeAccounts(as: MacEngine.user), in: runtime)
    }

    /// The team the project is signed with, once one has been picked.
    func chosenTeam(of project: Project) -> TeamChoice? {
        UserDefaults.standard.data(forKey: "team.\(Self.stable(project.id))")
            .flatMap { try? JSONDecoder().decode(TeamChoice.self, from: $0) }
    }

    func setTeam(_ choice: TeamChoice, of project: Project) {
        UserDefaults.standard.set(try? JSONEncoder().encode(choice), forKey: "team.\(Self.stable(project.id))")
        settingsChanged += 1
    }

    /// The team remembered for the project, the only one there is, or the one the user picks.
    private func team(for project: Project, in runtime: DarwinRuntime) async throws -> TeamChoice {
        let accounts = try await runtime.xcodeAccounts(as: MacEngine.user)
        guard !accounts.isEmpty else { throw EngineFailure(message: "Sign in under Settings › Accounts first.") }
        // Asking Apple takes a while, so the choice is kept with its account.
        let key = "team.\(Self.stable(project.id))"
        if let saved = UserDefaults.standard.data(forKey: key),
           let choice = try? JSONDecoder().decode(TeamChoice.self, from: saved), accounts.contains(choice.account) {
            return choice
        }
        step("Reading your teams")
        let choices = try await Self.teams(of: accounts, in: runtime)
        var chosen = choices.count == 1 ? choices[0] : nil
        if chosen == nil, !choices.isEmpty {
            step("Choose a team")
            chosen = await withCheckedContinuation { teamWaiter = $0; teamChoices = choices }
            try Task.checkCancellation()
            if chosen == nil { throw CancellationError() }
        }
        guard let chosen else { throw EngineFailure(message: "Your account has no developer team.") }
        UserDefaults.standard.set(try JSONEncoder().encode(chosen), forKey: key)
        return chosen
    }

    /// Gives Xcode the certificate imported into EXCode, private key and all. Without it Xcode wants a new one, and
    /// Apple may only allow that after revoking the one there is.
    private func addCertificate(to runtime: DarwinRuntime) async throws {
        guard let certificate = SigningCertificate.load() else { return }
        step("Adding your certificate to macOS")
        try await Self.importCertificate(certificate, into: runtime)
    }

    /// Puts the certificate and its key into the keychain that signing inside macOS looks in.
    static func importCertificate(_ certificate: SigningCertificate, into runtime: DarwinRuntime) async throws {
        let user = MacEngine.user
        let environment = try await Self.environment(in: runtime)
        let file = "\(environment["TMPDIR"]!)/certificate-\(UUID().uuidString).p12"
        try await runtime.fileSystem.writeFile(file, contents: certificate.pkcs12, permissions: 0o600)
        let url = try await runtime.fileSystem.hostURL(for: file, writable: true, followingLast: false)
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try await runtime.run("/usr/sbin/chown", arguments: [user, file], as: "root")
        let keychain = "\(Self.home)/Library/Keychains/login.keychain-db"
        let script = """
            security unlock-keychain -p "" "$1" || true
            security import "$2" -k "$1" -f pkcs12 -P "$3" -A 2>&1 || true
            security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$1" >/dev/null 2>&1 || true
            security find-identity -v -p codesigning "$1"
            """
        let identities = try await runtime.run(
            "/bin/sh", arguments: ["-c", script, "sh", keychain, file, certificate.password],
            as: user, environment: environment
        )
        // Kept in the log file, as it says why a certificate isn't usable. It names no secrets.
        try? identities.write(to: URL.libraryDirectory.appending(path: "certificate.log"), atomically: true, encoding: .utf8)
    }

    private func copy(_ folder: URL, to guest: String, in runtime: DarwinRuntime) async throws {
        _ = try await runtime.run("/bin/rm", arguments: ["-rf", guest], as: "root")
        try await runtime.fileSystem.createDirectory(guest, withIntermediateDirectories: true)
        let destination = try await runtime.fileSystem.hostURL(for: guest, writable: true)
        try await Self.copyContents(of: folder, to: destination)
        _ = try await runtime.run("/usr/sbin/chown", arguments: ["-R", MacEngine.user, "\(Self.home)/Projects"], as: "root")
    }

    @concurrent
    nonisolated static func copyContents(of folder: URL, to destination: URL) async throws {
        let manager = FileManager.default
        for item in try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) {
            try Task.checkCancellation()
            let name = item.lastPathComponent
            if [".git", ".build", "build", "DerivedData"].contains(name) { continue }
            let target = destination.appending(path: name)
            if try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try manager.createDirectory(at: target, withIntermediateDirectories: true)
                try await copyContents(of: item, to: target)
            } else {
                // Coordination fetches files that iCloud hasn't downloaded yet.
                var coordination: NSError?
                var failure: (any Error)?
                NSFileCoordinator().coordinate(readingItemAt: item, options: .withoutChanges, error: &coordination) { url in
                    do { try manager.copyItem(at: url, to: target) } catch { failure = error }
                }
                if let error = coordination ?? failure { throw error }
            }
        }
    }

    /// Runs a long command, showing the lines that matter as they are written.
    private func stream(
        _ path: String, _ arguments: [String], directory: String, environment: [String: String], in runtime: DarwinRuntime
    ) async throws {
        try Data().write(to: Self.logFile)
        hasLogFile = true
        let writer = try FileHandle(forWritingTo: Self.logFile)
        let reader = try FileHandle(forReadingFrom: Self.logFile)
        defer { try? reader.close() }
        let process = try await runtime.spawn(DarwinProcess.Configuration(
            user: MacEngine.user, executablePath: path, arguments: arguments, environment: environment,
            workingDirectory: directory, standardOutput: .fileDescriptor(writer.fileDescriptor),
            standardError: .fileDescriptor(writer.fileDescriptor), startsSession: true
        ))
        try writer.close()

        var succeeded: Bool?
        let waiting = Task { succeeded = await process.termination == .exited(0) }
        defer { waiting.cancel() }
        var rest = Data()
        func show() throws {
            rest.append(try reader.readToEnd() ?? Data())
            guard let end = rest.lastIndex(of: UInt8(ascii: "\n")) else { return }
            let lines = String(decoding: rest[..<end], as: UTF8.self).split(separator: "\n")
            rest = Data(rest[rest.index(after: end)...])
            // Indented lines are the full command of each step, which is only noise here.
            let shown = lines.filter { !($0.first?.isWhitespace ?? true) || $0.contains("error:") }
            output = Array((output + shown.map { String($0.prefix(300)) }).suffix(400))
            for line in shown {
                if let text = problem(in: String(line)) == nil ? Self.plain(String(line)) : String(line) { listener?(text) }
                if let problem = problem(in: String(line)), problems.count < 200, !problems.contains(problem) {
                    problems.append(problem)
                }
            }
            for line in shown.compactMap({ Self.plain(String($0)) }) where !plainOutput.contains(line) {
                plainOutput.append(String(line.prefix(300)))
            }
        }
        while succeeded == nil {
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                try? process.send(.kill)
                throw error
            }
            try show()
        }
        try show()
        if succeeded != true { throw EngineFailure(message: "The build failed. The errors are above.") }
    }

    func problem(in line: String) -> Problem? {
        if let match = line.wholeMatch(of: /(\/.+?):(\d+):(\d+): (fatal error|error|warning): (.*)/) {
            var path = String(match.1)
            var file = URL(filePath: path)
            if let mirror, path.hasPrefix(mirror.guest + "/") {
                path = String(path.dropFirst(mirror.guest.count + 1))
                file = mirror.folder.appending(path: path)
            }
            return Problem(isError: match.4 != "warning", message: String(match.5), file: file,
                           line: Int(match.2) ?? 1, column: Int(match.3) ?? 1)
        }
        guard let match = line.firstMatch(of: /(?:^|: )error: (.*)/) else { return nil }
        return Problem(isError: true, message: String(match.1))
    }

    private func app(in products: String, of runtime: DarwinRuntime) async throws -> URL {
        let folder = try? await runtime.fileSystem.hostURL(for: products)
        let apps = folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
        guard let app = apps?.first(where: { $0.pathExtension == "app" && !$0.lastPathComponent.hasSuffix("-Runner.app") }) else {
            throw EngineFailure(message: "Nothing has been built yet.")
        }
        return app
    }

    private func deviceIdentity() async throws -> (identifier: String, name: String) {
        #if targetEnvironment(simulator)
        throw EngineFailure(message: "Installing needs a real device.")
        #else
        guard DeviceSupport.isPaired else {
            throw EngineFailure(message: "Pair this device in Settings › Build & Run first.")
        }
        return try await DeviceSupport.perform { try DeviceTunnel().identity() }
        #endif
    }

    @discardableResult
    private func install(from products: String, in runtime: DarwinRuntime) async throws -> URL {
        let app = try await app(in: products, of: runtime)
        step("Installing \(app.deletingPathExtension().lastPathComponent)")
        #if !targetEnvironment(simulator)
        let (messages, continuation) = AsyncStream.makeStream(of: String.self)
        async let installation: Void = {
            defer { continuation.finish() }
            try await DeviceSupport.perform {
                try DeviceTunnel().install(app) { continuation.yield($0) }
            }
        }()
        for await message in messages { append(message) }
        try await installation
        #endif
        return app
    }

    /// Opens what was just installed and follows it, unless that's switched off. Failing to is not a failed build.
    private func open(_ app: URL, from folder: URL, otherwise result: String) async {
        #if !targetEnvironment(simulator)
        guard UserDefaults.standard.object(forKey: Self.opensAfterInstall) as? Bool ?? true else {
            return finish(result)
        }
        let name = app.deletingPathExtension().lastPathComponent
        step("Opening \(name)")
        do {
            let info = try PropertyListSerialization.propertyList(
                from: Data(contentsOf: app.appending(path: "Info.plist")), format: nil) as? [String: Any]
            guard let identifier = info?["CFBundleIdentifier"] as? String,
                  let executable = info?["CFBundleExecutable"] as? String
            else { throw EngineFailure(message: "The app’s Info.plist says too little.") }
            let target = AppSession.App(identifier: identifier, executable: executable, folder: app.lastPathComponent,
                                        categories: Self.logCategories(in: folder))
            guard UserDefaults.standard.object(forKey: Self.showsAppLogs) as? Bool ?? true else {
                try await DeviceSupport.perform { try AppSession.open(target) }
                return finish("Opened \(name)")
            }
            listening.setActive(true)
            // Asked for before the app comes up, while EXCode is still in front.
            // A Release build is the app as its users get it, so no window of logs goes over it.
            let isRelease = app.deletingLastPathComponent().lastPathComponent.hasPrefix("Release")
            if !isRelease, UserDefaults.standard.bool(forKey: Self.showsLogWindow),
               await !AppLogWindow.shared.start(title: "▸ Running \(name)") {
                append("Picture in Picture didn’t start. \(AppLogWindow.shared.failure ?? "")")
            }
            let session = try await DeviceSupport.perform { try AppSession(target) }
            self.session = session
            finish("Running \(name)")
            Task {
                for await line in session.lines where self.session === session { appendFromApp(line) }
                guard self.session === session else { return }
                self.session = nil
                listening.setActive(false)
                if !isBuilding { status = "\(name) ended" }
            }
        } catch {
            listening.setActive(false)
            AppLogWindow.shared.stop()
            append("Couldn’t open \(name). \(error.localizedDescription)")
            finish(result)
        }
        #else
        finish(result)
        #endif
    }

    private func debug(_ app: URL, product: String, guest: String, folder: URL, in runtime: DarwinRuntime) async throws {
        #if !targetEnvironment(simulator)
        let info = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: app.appending(path: "Info.plist")), format: nil) as? [String: Any]
        guard let identifier = info?["CFBundleIdentifier"] as? String,
              let executable = info?["CFBundleExecutable"] as? String
        else { throw EngineFailure(message: "The app’s Info.plist says too little.") }
        step("Debugging \(app.deletingPathExtension().lastPathComponent)")
        let target = AppSession.App(identifier: identifier, executable: executable, folder: app.lastPathComponent,
                                    categories: Self.logCategories(in: folder))
        try await Debugger.shared.start(target, product: product, guest: guest, folder: folder, in: runtime)
        finish("Debugging \(app.deletingPathExtension().lastPathComponent)")
        #endif
    }

    /// The name the choice of opening the app is kept under.
    static let opensAfterInstall = "opensAfterInstall"
    /// And the choice of following what that app says.
    static let showsAppLogs = "showsAppLogs"
    /// And of floating it over the app.
    static let showsLogWindow = "showsLogWindow"

    /// The `category:` of every logger the project's code makes.
    private static func logCategories(in folder: URL) -> Set<String> {
        var categories: Set<String> = []
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            guard ["swift", "m", "mm"].contains(file.pathExtension),
                  let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for match in text.matches(of: /category:\s*"([^"\\]+)"/) { categories.insert(String(match.1)) }
        }
        return categories
    }

    /// The line the app wrote last, and how many times running.
    @PerceptionIgnored private var repeated = (line: "", count: 0)

    func appendFromApp(_ line: String) {
        // The same line over and over is counted instead of listed.
        if line == repeated.line, !output.isEmpty, !plainOutput.isEmpty {
            repeated.count += 1
            let counted = "\(line)  (×\(repeated.count))"
            output[output.count - 1] = counted
            plainOutput[plainOutput.count - 1] = counted
            AppLogWindow.shared.replaceLast(counted)
            return
        }
        repeated = (line, 1)
        append(line)
        AppLogWindow.shared.show(line)
        // An app can print without end.
        if output.count > 3000 { output.removeFirst(1000) }
        if plainOutput.count > 3000 { plainOutput.removeFirst(1000) }
    }

    private func package(
        from products: String, into folder: URL, in runtime: DarwinRuntime, environment: [String: String]
    ) async throws {
        let name = try await app(in: products, of: runtime).deletingPathExtension().lastPathComponent
        step("Packaging \(name).ipa")
        let staging = "\(environment["TMPDIR"]!)/ipa-\(UUID().uuidString)"
        let script = #"mkdir -p "$1/Payload" && cp -R "$2" "$1/Payload/" && cd "$1" && zip -qry app.ipa Payload"#
        _ = try await runtime.run(
            "/bin/sh", arguments: ["-ec", script, "sh", staging, "\(products)/\(name).app"],
            as: MacEngine.user, environment: environment
        )
        let made = try await runtime.fileSystem.hostURL(for: "\(staging)/app.ipa")
        let target = folder.appending(path: "\(name).ipa")
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: made, to: target)
        _ = try? await runtime.run("/bin/rm", arguments: ["-rf", staging], as: MacEngine.user)
        finish("Saved \(name).ipa in EXCode/\(ProjectStore.ipaFolderName)")
    }

    // MARK: Output

    private func append(_ line: String) {
        listener?(line)
        output.append(line)
        plainOutput.append(line)
    }

    /// What a line of `xcodebuild` means to someone writing the app, or nil for the tools' own business.
    static func plain(_ line: String) -> String? {
        // Problems in the code, without the folders in front of the file's name.
        if let match = line.wholeMatch(of: /\/.*\/([^\/]+:\d+:\d+: (?:fatal error|error|warning): .*)/) {
            return String(match.1)
        }
        if line.contains("error:") { return line }

        // A space within a name is written "\ ", which must not split it.
        let words = line.replacingOccurrences(of: "\\ ", with: "\u{1}").split(separator: " ").map(String.init)
        func name(_ path: String) -> String {
            URL(filePath: path.replacingOccurrences(of: "\u{1}", with: " ")).lastPathComponent
        }
        switch words.first {
        case "SwiftCompile":
            guard let start = words.firstIndex(where: { $0.hasPrefix("Compiling\u{1}") }) else { return nil }
            let files = words[start].dropFirst("Compiling\u{1}".count).components(separatedBy: ",\u{1}")
                .filter { $0 != "GeneratedAssetSymbols.swift" }
            return files.isEmpty ? nil : "Compiling \(files.joined(separator: ", "))"
        case "CompileC":
            let source = words.first { word in [".c", ".m", ".mm", ".cpp"].contains { word.hasSuffix($0) } }
            return source.map { "Compiling \(name($0))" }
        case "CompileStoryboard", "CompileXIB":
            return words.count > 1 ? "Compiling \(name(words[1]))" : nil
        case "CompileAssetCatalog", "CompileAssetCatalogVariant":
            return "Compiling assets"
        case "Ld":
            return "Linking"
        case "CodeSign":
            return "Signing"
        default:
            return nil
        }
    }

    private func step(_ name: String) {
        status = "\(name)…"
        append("▸ \(name)")
    }

    private func finish(_ result: String) {
        status = result
        append("▸ \(result)")
        // Kept in the app's log, to see afterwards how it went.
        MacEngine.shared.note("Build: \(result)" + (output.last { $0.hasPrefix("error:") }.map { " (\($0))" } ?? ""))
    }

    /// A path inside the app without the part that changes when the app is updated.
    private static func stable(_ path: String) -> String {
        path.replacingOccurrences(of: #"/Application/[0-9A-F-]{36}/"#, with: "/Application/", options: .regularExpression)
    }

    /// Keeps two projects of one name apart.
    private static func checksum(_ text: String) -> UInt32 {
        text.utf8.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 }
    }
}
