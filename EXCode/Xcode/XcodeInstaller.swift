import Foundation
import Perception
import SwiptermDarwin
import SwiptermKit
import UIKit

/// Gets Xcode into the container, by download or from a file. It carries on while its dialog is closed.
@MainActor @Perceptible
final class XcodeInstaller: AppleDeveloperPrompt {
    static let shared = XcodeInstaller()

    /// What the sign-in is waiting for.
    enum Question {
        case account
        case code(allowSMS: Bool, incorrect: Bool)
        case phone([TrustedPhoneNumber])
    }

    struct Job {
        var title: String
        var fraction: Double?
    }

    private(set) var installed: [DarwinXcode] = []
    private(set) var job: Job?
    private(set) var question: Question?
    private(set) var notice: String?
    var failure: String?
    /// Whether the current or last job only signs in, without installing anything.
    private(set) var isSignInOnly = false
    /// Whether the current job is the Accounts sign-in, which signs Xcode in by itself.
    @PerceptionIgnored private var isAccountSignIn = false
    /// Credentials already typed, for a sign-in that has to do something before using them.
    @PerceptionIgnored private var typed: (account: String, password: String)?
    private(set) var didFinish = false
    /// What was typed for a download's sign-in, kept just long enough to sign Xcode in with it too.
    @PerceptionIgnored private var entered: (account: String, password: String)?

    @PerceptionIgnored private var task: Task<Void, Never>?
    @PerceptionIgnored private var account: CheckedContinuation<(account: String, password: String), any Error>?
    @PerceptionIgnored private var verification: CheckedContinuation<VerificationAction, any Error>?
    @PerceptionIgnored private var phone: CheckedContinuation<TrustedPhoneNumber, any Error>?
    @PerceptionIgnored private let assertion = BackgroundAssertion()

    private init() {}

    var isBusy: Bool { job != nil }

    /// The build tells versions apart exactly: a beta and the release of it share a number.
    func isInstalled(_ release: XcodeRelease) -> Bool {
        installed.contains { $0.build.caseInsensitiveCompare(release.build) == .orderedSame }
    }

    func refresh() async {
        guard let runtime = MacEngine.shared.runtime else { return }
        installed = (try? await runtime.installedXcodes()) ?? installed
    }

    /// Clears the outcome of the last installation.
    func acknowledge() {
        didFinish = false
        failure = nil
    }

    /// Signs in the way a download does, and remembers the session for later ones.
    func startSignIn() {
        run("Signing in…", signInOnly: true) { runtime in
            // Apple grants the session when a download is asked for. Nothing is downloaded.
            guard let newest = try await XcodeRelease.available().first else {
                throw EngineFailure(message: "Couldn’t get the list of Xcode versions.")
            }
            _ = try await AppleDeveloperDownload.authorizeDownload(
                of: newest.archiveURL, in: runtime, as: MacEngine.user, prompt: self
            )
            try await self.addEnteredAccount(to: runtime)
        }
    }

    /// Signs in the Xcode inside macOS, which is what signs apps.
    func startAccountSignIn() {
        run("Signing in…", signInOnly: true, isAccountSignIn: true) { runtime in
            try await self.signInXcode(with: self.credentials(), in: runtime)
        }
    }

    private func signInXcode(with credentials: (account: String, password: String), in runtime: DarwinRuntime) async throws {
        typed = credentials
        // Apple only signs in a Mac it can identify, which the chosen server vouches for.
        let server = await XcodeAccounts.reachableAnisetteServer()
        try await runtime.setAnisetteServer(server, for: MacEngine.user)
        let result = try await XcodeAccountAuth.signIn(
            anisette: VirtualMacAnisette(runtime: runtime, user: MacEngine.user), prompt: self
        )
        try Task.checkCancellation()
        try await runtime.saveXcodeAccount(
            username: result.username, alternateDSID: result.alternateDSID, token: result.token, as: MacEngine.user
        )
        XcodeAccounts.setName(result.name.formatted(), of: result.username)
        let saved = try await runtime.xcodeAccounts(as: MacEngine.user)
        MacEngine.shared.note("Xcode account saved. Accounts in macOS: \(saved.count)")
    }

    /// Signing in to download also signs Xcode in, so it isn't asked for again under Accounts.
    private func addEnteredAccount(to runtime: DarwinRuntime) async throws {
        // Nothing was typed if an earlier download's session was still good.
        guard let entered else { return }
        self.entered = nil
        question = nil
        job = Job(title: "Adding your account to Xcode…")
        do {
            try await signInXcode(with: entered, in: runtime)
        } catch {
            if Task.isCancelled || error is CancellationError { throw error }
            // The download doesn't depend on it, and Accounts can still sign in.
            MacEngine.shared.note("Couldn’t add the account to Xcode: \(error.localizedDescription)")
        }
        question = nil
        typed = nil
    }

    func download(_ release: XcodeRelease) {
        guard !isInstalled(release) else { return }
        run("Xcode \(release.displayVersion)") { runtime in
            let directory = URL.cachesDirectory.appending(path: "Xcode", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let archive = directory.appending(path: release.archiveURL.lastPathComponent)
            // A finished download is kept until it installs, and an unfinished one resumes.
            if !FileManager.default.fileExists(atPath: archive.path) {
                self.job = Job(title: "Signing in…")
                let request = try await AppleDeveloperDownload.authorizeDownload(
                    of: release.archiveURL, in: runtime, as: MacEngine.user, prompt: self
                )
                try await self.addEnteredAccount(to: runtime)
                self.question = nil
                self.job = Job(title: "Downloading Xcode \(release.displayVersion)", fraction: 0)
                try await HTTPClient.resumeDownload(
                    for: request, to: archive, digest: release.archiveDigest, size: release.archiveSize
                ) { written, total in
                    Task { @MainActor in
                        XcodeInstaller.shared.progress(Double(written) / Double(total ?? release.archiveSize))
                    }
                }.requireSuccess()
            }
            try await self.expand(FileHandle(forReadingFrom: archive), in: runtime)
            try FileManager.default.removeItem(at: archive)
        }
    }

    func install(file url: URL) {
        run(url.lastPathComponent) { runtime in
            let isScoped = url.startAccessingSecurityScopedResource()
            defer {
                if isScoped { url.stopAccessingSecurityScopedResource() }
                removeImportedCopy(url)
            }
            self.job = Job(title: "Opening \(url.lastPathComponent)…")
            try await self.expand(Self.open(url), in: runtime)
        }
    }

    func cancel() {
        task?.cancel()
        account?.resume(throwing: CancellationError())
        verification?.resume(throwing: CancellationError())
        phone?.resume(throwing: CancellationError())
        (account, verification, phone, question) = (nil, nil, nil, nil)
    }

    // MARK: Sign-in

    func signIn(account name: String, password: String) {
        question = nil
        if !isAccountSignIn { entered = (name, password) }
        account?.resume(returning: (name, password))
        account = nil
    }

    func answer(_ action: VerificationAction) {
        question = nil
        verification?.resume(returning: action)
        verification = nil
    }

    func choose(_ number: TrustedPhoneNumber) {
        question = nil
        phone?.resume(returning: number)
        phone = nil
    }

    @MainActor
    func credentials() async throws -> (account: String, password: String) {
        try Task.checkCancellation()
        if let typed { return typed }
        return try await withCheckedThrowingContinuation { account = $0; question = .account }
    }

    @MainActor
    func verificationCodeSent(to phone: TrustedPhoneNumber?) {
        notice = phone.map { "A code was sent to \($0.displayNumber)." } ?? "A code was sent to your trusted devices."
    }

    @MainActor
    func verificationCode(allowSMS: Bool, incorrect: Bool) async throws -> VerificationAction {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation {
            verification = $0
            question = .code(allowSMS: allowSMS, incorrect: incorrect)
        }
    }

    @MainActor
    func choosePhoneNumber(_ phones: [TrustedPhoneNumber]) async throws -> TrustedPhoneNumber {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { phone = $0; question = .phone(phones) }
    }

    // MARK: Work

    private func progress(_ fraction: Double) {
        job?.fraction = min(max(fraction, 0), 1)
    }

    private func expand(_ archive: FileHandle, in runtime: DarwinRuntime) async throws {
        try Task.checkCancellation()
        job = Job(title: "Setting up the tools Xcode needs…")
        try await MacEngine.shared.installTools()
        job = Job(title: "Unpacking Xcode…", fraction: 0)
        _ = try await runtime.installXcode(from: archive, as: MacEngine.user) { progress in
            Task { @MainActor in
                switch progress {
                case let .extracting(fraction): XcodeInstaller.shared.progress(fraction)
                case .installingPackages: XcodeInstaller.shared.job = Job(title: "Installing Xcode’s packages…")
                }
            }
        }
    }

    private func run(_ name: String, signInOnly: Bool = false, isAccountSignIn: Bool = false, _ work: @escaping @MainActor (DarwinRuntime) async throws -> Void) {
        guard task == nil else { return }
        acknowledge()
        isSignInOnly = signInOnly
        self.isAccountSignIn = isAccountSignIn
        job = Job(title: name)
        assertion.setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            do {
                await MacEngine.shared.startIfSetUp()
                guard let runtime = MacEngine.shared.runtime else {
                    throw EngineFailure(message: "macOS isn’t running. Start it first.")
                }
                try await work(runtime)
                await refresh()
                didFinish = true
            } catch {
                if !Task.isCancelled, !(error is CancellationError) {
                    failure = error.localizedDescription
                    MacEngine.shared.note("\(signInOnly ? "Sign-in" : "Installation") failed: \(error.localizedDescription)")
                }
            }
            job = nil
            question = nil
            typed = nil
            entered = nil
            task = nil
            assertion.setActive(false)
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// Coordination downloads the file when iCloud or another provider hasn't done so yet.
    @concurrent
    private nonisolated static func open(_ url: URL) async throws -> FileHandle {
        var coordinationError: NSError?
        var result: Result<FileHandle, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { url in
            result = Result { try FileHandle(forReadingFrom: url) }
        }
        if let coordinationError { throw coordinationError }
        guard let archive = try result?.get(), try archive.read(upToCount: 4) == Data("xar!".utf8) else {
            throw EngineFailure(message: "“\(url.lastPathComponent)” isn’t an Xcode .xip archive.")
        }
        return archive
    }
}
