import GameController
import GhosttyTerminal
import Perception
import SwiftUI
import SwiptermDarwin
import SwiptermSupport

/// A terminal inside macOS: a login shell in a project's folder, or one script run from the home folder. It carries on
/// while its pop-up is closed.
@MainActor @Perceptible
final class MacTerminal {
    private static var open: [URL: MacTerminal] = [:]
    /// Where each project folder shows up inside macOS.
    private static var mounts: [String: (folder: URL, runtime: ObjectIdentifier)] = [:]

    /// The project folder that a path inside macOS is in, and where that folder is in there.
    static func folder(containing directory: String) -> (path: String, folder: URL)? {
        mounts.filter { directory == $0.key || directory.hasPrefix($0.key + "/") }
            .max { $0.key.count < $1.key.count }
            .map { ($0.key, $0.value.folder) }
    }

    static func of(_ folder: URL) -> MacTerminal {
        if let terminal = open[folder] { return terminal }
        let terminal = MacTerminal(folder: folder)
        open[folder] = terminal
        return terminal
    }

    enum Phase: Equatable {
        case idle, starting, running
        case ended(String)
    }

    /// The same background and margin as the Build tab's output, so switching between them changes only the text.
    private static let theme: TerminalTheme = {
        var light = TerminalConfiguration.alabaster.background("FFFFFF")
        var dark = TerminalConfiguration.afterglow.background("000000")
        // Smaller type and margins on the phone, for more lines above its keyboard.
        let padding = "14"
        light = light.custom("window-padding-x", padding).custom("window-padding-y", padding)
        dark = dark.custom("window-padding-x", padding).custom("window-padding-y", padding)
        if !UIDevice.current.isActualPad {
            light = light.custom("font-size", "11")
            dark = dark.custom("font-size", "11")
        }
        return TerminalTheme(light: light, dark: dark)
    }()

    private(set) var phase = Phase.idle
    /// The screen and its history. A new one for every shell.
    private(set) var screen: TerminalViewState?

    /// A web page a program in here asked for, to sign in with.
    private(set) var signInLink: URL?
    /// The code that page asks for.
    private(set) var oneTimeCode: String?
    /// How the script ended. Nil for a shell, and while it runs.
    private(set) var exitCode: Int32?

    @PerceptionIgnored var onEnd: (() -> Void)?
    @PerceptionIgnored private let folder: URL?
    @PerceptionIgnored fileprivate let script: String?
    @PerceptionIgnored private var recent = Data()
    @PerceptionIgnored private var relay: SignInRelay?
    @PerceptionIgnored private var view: TerminalView?
    @PerceptionIgnored private var runtime: DarwinRuntime?
    @PerceptionIgnored private var process: DarwinProcess?
    @PerceptionIgnored private var isEnded = false

    private init(folder: URL?, script: String? = nil) {
        self.folder = folder
        self.script = script
    }

    /// A shell in the home folder that is nobody else's. Whoever asks for it ends it.
    static func scratch() -> MacTerminal {
        MacTerminal(folder: nil)
    }

    /// Stops the shell and what it started, for good.
    func end() {
        isEnded = true
        guard let process else { return }
        try? process.send(ProcessSignal(rawValue: SIGHUP))
        Task {
            // For what doesn't take the hint.
            try? await Task.sleep(for: .seconds(1))
            try? process.send(.kill)
        }
    }

    static func running(_ script: String) -> MacTerminal {
        MacTerminal(folder: nil, script: script)
    }

    /// Starts a shell unless one is already running in the current macOS.
    func start() async {
        guard !isEnded, let runtime = MacEngine.shared.runtime, phase != .starting else { return }
        if phase == .running && runtime === self.runtime { return }
        // One that ended stays on screen until a new one is asked for.
        if case .ended = phase, runtime === self.runtime { return }
        await launch(in: runtime)
    }

    func restart() async {
        guard let runtime = MacEngine.shared.runtime, phase != .starting, phase != .running else { return }
        await launch(in: runtime)
    }

    private func launch(in runtime: DarwinRuntime) async {
        phase = .starting
        self.runtime = runtime
        do {
            let user = MacEngine.user
            guard let account = try await runtime.fileSystem.account(named: user) else {
                throw EngineFailure(message: "macOS has no “\(user)” account yet.")
            }
            let directory = if let folder { try await mount(folder, in: runtime, home: account.home) } else { account.home }
            signInLink = nil
            oneTimeCode = nil
            relay?.stop()
            relay = nil
            exitCode = nil
            recent = Data()
            let temporary = try await runtime.run("/usr/bin/getconf", arguments: ["DARWIN_USER_TEMP_DIR"], as: user)
            var environment = [
                "HOME": account.home, "USER": account.name, "LOGNAME": account.name, "SHELL": account.shell,
                // Where the AI agents install themselves.
                "PATH": "\(account.home)/.local/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                // macOS has no browser. Programs that open one are given a link to show instead, printed whole.
                "BROWSER": "\(account.home)/.local/bin/open", "FORCE_HYPERLINK": "1",
                "TMPDIR": temporary.trimmingCharacters(in: .newlines),
                // OpenCode looks for SQLite by name alone.
                "DYLD_FALLBACK_LIBRARY_PATH": "/usr/lib",
                "TERM": "xterm-256color", "COLORTERM": "truecolor", "LANG": "en_US.UTF-8",
                "TZ": TimeZone.current.identifier,
            ]
            // Without the VPN there is no JIT, and a program built on Bun has to be told.
            if !JITDebugger.shared.isAvailable { environment["BUN_JSC_useJIT"] = "0" }

            // The size of the screen if there has been one. It reports its own as soon as it is up.
            let size = screen?.surfaceSize.map { TerminalSize(columns: $0.columns, rows: $0.rows) }
            let (terminal, slave) = try runtime.openTerminal(size: size ?? TerminalSize(columns: 80, rows: 24))
            let process: DarwinProcess
            do {
                defer { close(slave) }
                process = try await runtime.spawn(DarwinProcess.Configuration(
                    user: account.name, executablePath: script == nil ? account.shell : "/bin/bash",
                    arguments: script.map { ["-c", $0] } ?? ["-l"], environment: environment,
                    workingDirectory: directory, standardInput: .fileDescriptor(slave),
                    standardOutput: .fileDescriptor(slave), standardError: .fileDescriptor(slave), startsSession: true
                ))
            } catch {
                terminal.close()
                throw error
            }
            self.process = process
            // Closed while it was starting.
            if isEnded { end() }

            // Typing goes through one stream, so keys arrive in the order they were pressed.
            let (input, typed) = AsyncStream<Data>.makeStream()
            let session = InMemoryTerminalSession(
                write: { typed.yield($0) },
                resize: { terminal.resize(TerminalSize(columns: $0.columns, rows: $0.rows)) }
            )
            let writing = Task { for await data in input { await terminal.write(data) } }

            let screen = TerminalViewState(theme: Self.theme)
            screen.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
            // The phone's keyboard has no key to put itself away, as the iPad's has.
            if !UIDevice.current.isActualPad { screen.inputAccessoryItems = ShellView.phoneKeys }
            view = nil
            screen.makePlatformView = { [weak self] in
                // The same view every time the pop-up opens, so what was on screen is still there.
                if let view = self?.view { return view }
                let view = ShellView(frame: .zero)
                self?.view = view
                return view
            }
            self.screen = screen
            phase = .running

            Task {
                for await data in terminal.output {
                    session.receive(data)
                    self.findSignInLink(in: data)
                }
                let termination = await process.termination
                typed.finish()
                writing.cancel()
                terminal.close()
                if self.screen === screen {
                    relay?.stop()
                    relay = nil
                    switch termination {
                    case let .exited(code):
                        exitCode = code
                        phase = .ended(script == nil ? "The shell ended (\(code))." : code == 0 ? "Finished." : "It didn’t finish (\(code)).")
                    case .signaled:
                        // A script that crashed has ended too.
                        if script != nil { exitCode = -1 }
                        phase = .ended(script == nil ? "The shell was stopped." : "It was stopped.")
                    }
                    onEnd?()
                }
            }
        } catch {
            screen = nil
            phase = .ended(error.localizedDescription)
            MacEngine.shared.note("Terminal failed: \(error.localizedDescription)")
        }
    }

    /// Looks through the latest output for a page to sign in on. A page on this device's own loopback address is left
    /// out: Safari can't reach a server inside macOS. One that only comes back there is answered by a `SignInRelay`.
    private func findSignInLink(in data: Data) {
        recent.append(data)
        if recent.count > 16_384 { recent = Data(recent.suffix(16_384)) }
        let text = String(decoding: recent, as: UTF8.self)
        for match in text.matches(of: /https:\/\/[^\s\x00-\x20\x7f"'<>`]+/) {
            let link = String(match.0)
            let lowered = link.lowercased()
            guard ["auth", "login", "device", "activate"].contains(where: lowered.contains),
                  let url = URL(string: link), !["localhost", "127.0.0.1"].contains(url.host() ?? ""),
                  // A shorter piece of the link already found is that link broken across lines.
                  signInLink?.absoluteString.hasPrefix(link) != true
            else { continue }
            signInLink = url
            startRelay(for: url)
        }
        if signInLink != nil, let code = Self.oneTimeCode(in: text) { oneTimeCode = code }
    }

    private func startRelay(for link: URL) {
        guard let callback = SignInRelay.callback(of: link), let runtime else { return }
        relay?.stop()
        let relay = SignInRelay(port: callback.port, path: callback.path) { url in
            // Asked from inside, following on to the page that says it worked.
            try? await Data(runtime.run("/usr/bin/curl", arguments: ["-sL", "-m", "30", url.absoluteString],
                                        as: MacEngine.user).utf8)
        }
        do {
            try relay.start()
            self.relay = relay
        } catch {
            MacEngine.shared.note("Sign-in can't come back: \(error.localizedDescription)")
        }
    }

    /// The last code like WYSW-CG7SU printed shortly after the word "code", colors aside.
    nonisolated static func oneTimeCode(in output: String) -> String? {
        let plain = output.replacing(/\x1B\[[0-9;?]*[ -\/]*[@-~]/, with: "")
        return plain.matches(of: /(?i:code)\b[^\/=]{0,120}?\s([A-Z0-9]{4}-[A-Z0-9]{4,6})(?![A-Za-z0-9-])/)
            .last.map { String($0.1) }
    }

    /// Puts the real folder, not a copy, inside macOS, so changes on either side are the same change.
    private func mount(_ folder: URL, in runtime: DarwinRuntime, home: String) async throws -> String {
        let engine = ObjectIdentifier(runtime)
        var name = folder.lastPathComponent
        var number = 1
        var path = "\(home)/Workspace/\(name)"
        while let taken = Self.mounts[path], taken.runtime == engine, taken.folder != folder {
            number += 1
            name = "\(folder.lastPathComponent) \(number)"
            path = "\(home)/Workspace/\(name)"
        }
        if Self.mounts[path]?.runtime == engine { return path }

        // Held for as long as the app runs, like the mount.
        _ = folder.startAccessingSecurityScopedResource()
        SharedFolders.shared.add(folder)
        guard let id = UInt32(try await runtime.run("/usr/bin/id", arguments: ["-u", MacEngine.user], as: "root")
            .trimmingCharacters(in: .whitespacesAndNewlines))
        else { throw EngineFailure(message: "Couldn’t find the macOS account.") }
        _ = try await runtime.run("/bin/mkdir", arguments: ["-p", path], as: MacEngine.user)
        try await runtime.mount(folder, at: path, readOnly: false, owner: id, group: 20)
        // The processes of macOS are told about the folder on the way. A shell in it has to be able to say where it
        // is and start programs, so that is what gets tried.
        var failure: (any Error)?
        for attempt in 0..<10 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(300)) }
            do {
                _ = try await runtime.run("/bin/sh", arguments: ["-c", "cd \"$0\" && /bin/pwd && /bin/ls", path],
                                          as: MacEngine.user)
                failure = nil
                break
            } catch {
                failure = error
            }
        }
        if let failure {
            try? await runtime.unmount(at: path)
            throw EngineFailure(message: "macOS can’t open this folder. \(failure.localizedDescription)")
        }
        Self.mounts[path] = (folder, engine)
        return path
    }
}

/// A text view lies invisibly over the whole terminal, so a tap is handled by iPadOS the same way as in the code editor.
/// Asking for the keyboard on the terminal's behalf gave it the focus without putting the on-screen keyboard up.
private final class ShellView: TerminalView {
    private let keys = Keys()

    override init(frame: CGRect) {
        super.init(frame: frame)
        keys.shell = self
        addSubview(keys)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        keys.frame = bounds
        bringSubviewToFront(keys)
    }

    /// The text view over the terminal looks after the keyboard. The terminal taking the focus would put it away.
    override func toggleSoftwareKeyboard() {}

    fileprivate var extraKeys: UIView? { inputAccessoryView }

    /// On the phone only the text view may have the keyboard. The terminal taking it back would leave the row of keys
    /// on screen after it was put away.
    override var canBecomeFirstResponder: Bool {
        UIDevice.current.isActualPad || GCKeyboard.coalesced != nil ? super.canBecomeFirstResponder : false
    }

    // Whichever of the two has the keyboard, the row is this one.
    override var inputAccessoryView: UIView? {
        let bar = super.inputAccessoryView
        if let bar { bindHideKey(in: bar) }
        return bar
    }

    private static let hideName = "Hide Keyboard"
    private static let hideAction = UIAction.Identifier("excode.hideKeyboard")

    /// The package's row of keys with one in front to put the keyboard away.
    static let phoneKeys: [TerminalInputAccessoryItem] = [
        .symbol(hideName, presentation: .image(
            UIImage(systemName: "keyboard.chevron.compact.down") ?? UIImage(), accessibilityLabel: hideName
        )),
        .divider,
    ] + TerminalInputAccessoryItem.defaultItems

    /// A key of the row can only type, so what this one does is put in its place.
    private func bindHideKey(in view: UIView) {
        guard let button = view as? UIButton else { return view.subviews.forEach { bindHideKey(in: $0) } }
        guard button.accessibilityLabel == Self.hideName else { return }
        var typing: [UIAction] = []
        button.enumerateEventHandlers { action, _, event, _ in
            if let action, event.contains(.touchUpInside), action.identifier != Self.hideAction { typing.append(action) }
        }
        guard !typing.isEmpty else { return }
        typing.forEach { button.removeAction($0, for: .touchUpInside) }
        button.addAction(UIAction(identifier: Self.hideAction) { [weak self] _ in
            self?.window?.endEditing(true)
        }, for: .touchUpInside)
    }
}

/// Stays empty and draws nothing: what is typed goes straight to the terminal.
private final class Keys: UITextView {
    weak var shell: ShellView?

    init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        textColor = .clear
        tintColor = .clear
        isScrollEnabled = false
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        if #available(iOS 17, *) { inlinePredictionType = .no }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var inputAccessoryView: UIView? {
        get { GCKeyboard.coalesced == nil ? shell?.extraKeys : nil }
        set {}
    }

    override var hasText: Bool { true }
    override func insertText(_ text: String) { shell?.insertText(text) }
    override func deleteBackward() { shell?.deleteBackward() }
    override func paste(_ sender: Any?) {
        if let text = UIPasteboard.general.string { _ = shell?.paste(text: text) }
    }

    // Arrows, Escape and Control on a physical keyboard are the terminal's business.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        shell?.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        shell?.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        shell?.pressesCancelled(presses, with: event)
    }
}

struct MacTerminalView: View {
    let terminal: MacTerminal
    private let engine = MacEngine.shared
    @State private var copied: String?
    /// The sign-in page open over the terminal.
    @State private var page: URL?

    init(folder: URL) {
        terminal = .of(folder)
    }

    init(terminal: MacTerminal) {
        self.terminal = terminal
    }

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 8) {
                if let screen = terminal.screen, engine.state == .running {
                    TerminalSurfaceView(context: screen)
                        .id(ObjectIdentifier(screen))
                    if let link = terminal.signInLink {
                        HStack(spacing: 8) {
                            if let code = terminal.oneTimeCode {
                                Button {
                                    UIPasteboard.general.string = code
                                    copied = code
                                } label: {
                                    Label(copied == code ? "Copied" : "Copy \(code)",
                                          systemImage: copied == code ? "checkmark" : "doc.on.doc")
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                }
                            }
                            Button {
                                // Ready to paste on the page, where the button for it can't be reached.
                                if let code = terminal.oneTimeCode {
                                    UIPasteboard.general.string = code
                                    copied = code
                                }
                                page = link
                            } label: {
                                Label("Open Sign-In Page", systemImage: "safari").frame(maxWidth: .infinity, minHeight: 32)
                            }
                        }
                        .buttonStyle(.bordered)
                        .lineLimit(1)
                    }
                    if terminal.exitCode == nil || terminal.script == nil, case let .ended(reason) = terminal.phase {
                        HStack {
                            Text(reason).font(.footnote).foregroundStyle(.secondary)
                            Spacer()
                            Button("New Shell") { Task { await terminal.restart() } }.frame(minHeight: 44)
                        }
                    }
                } else {
                    placeholder.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .sheet(isPresented: Binding(get: { page != nil }, set: { if !$0 { page = nil } })) { WithPerceptionTracking {
                if let page {
                    SafariView(url: page) { self.page = nil }.ignoresSafeArea()
                }
            } }
            // A sign-in that has gone through needs the page no longer.
            .onUpdate(of: terminal.exitCode) { if terminal.exitCode == 0 { page = nil } }
            .task(id: engine.state) {
                if engine.state == .stopped { await engine.startIfSetUp() }
                if engine.state == .running { await terminal.start() }
            }
        }
    }

    @ViewBuilder private var placeholder: some View {
        if !engine.hasCertificate {
            UnavailableView("No Certificate", systemImage: "apple.terminal",
                                   description: Text("Import one in Settings under Build & Run to start macOS."))
        } else if case let .ended(reason) = terminal.phase, engine.state == .running {
            UnavailableView {
                Label("Terminal Didn’t Start", systemImage: "apple.terminal")
            } description: {
                Text(reason)
            } actions: {
                Button("Try Again") { Task { await terminal.restart() } }
            }
        } else {
            ProgressView(engine.state == .running ? "Opening Terminal…" : "Starting macOS…")
        }
    }
}
