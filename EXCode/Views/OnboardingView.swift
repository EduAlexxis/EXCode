import Perception
import SwiftUI
import SwiptermDarwin

/// Walks through what has to be in place to build. Each step opens the settings page that does it, and can be left
/// for later.
struct OnboardingView: View {
    enum Step: Int, CaseIterable {
        case welcome, certificate, xcode, account, pairing, extras, done
    }

    /// False while the splash is still over it.
    var isRevealed = true
    let finish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The welcome's pieces arrive one after another.
    @State private var hasArrived = false
    /// Which way the last turn of the page went, so that pages slide the right way.
    @State private var isGoingBack = false
    /// A phone on its side has no height to spare for pictures.
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var step = Step.welcome
    /// The settings page open over the welcome, for the optional extras.
    @State private var settingUp: SettingsCategory?
    /// What a step asks for, over the welcome.
    @State private var dialog: Dialog?
    @State private var importsPairing = false

    private enum Dialog: Identifiable {
        case certificate, xcode, account, pairing
        var id: Self { self }
    }
    @State private var showsTerms = false
    @State private var hasAccount = false
    @State private var isPaired = false
    @State private var failure: String?

    private let engine = MacEngine.shared
    private let installer = XcodeInstaller.shared
    private let github = GitHub.shared

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                topBar
                GeometryReader { geometry in WithPerceptionTracking {
                    // As on an unfolded phone: too short for the welcome in one column, and wide enough for two.
                    let isShort = geometry.size.height < 640
                    let sideBySide = step == .welcome && isShort && geometry.size.width >= 700
                    ScrollView {
                        Group {
                            if step == .welcome { welcome(isShort: isShort, sideBySide: sideBySide) } else { page }
                        }
                            .frame(maxWidth: sideBySide ? 800 : 520)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                    }
                    .bouncesOnlyWhenNeeded()
                    // Each step starts at its own top.
                    .id(step)
                    .transition(turn)
 } }
                preparation
                // Beside the button that accepts them, where no screen can scroll them away.
                if step == .welcome { terms }
                bottomBar
            }
            .background(Color(.systemBackground).ignoresSafeArea())
            .onUpdate(of: isRevealed, initial: true) { if isRevealed { hasArrived = true } }
            .task(id: engine.state) { await check() }
            .fullScreenCover(item: $settingUp, onDismiss: { Task { await check() } }) { category in WithPerceptionTracking {
                NavigationStack {
                    SettingsDetail(category: category)
                        .navigationTitle(category.title)
                        .inlineTitle()
                        .toolbar { DoneButton { settingUp = nil } }
                }
                .coversWhatIsBehind()
 } }
            .fullScreenCover(item: $dialog, onDismiss: { Task { await check() } }) { dialog in WithPerceptionTracking {
                DialogContainer {
                    switch dialog {
                    case .certificate: CertificateDialog()
                    case .xcode: XcodeDialog()
                    // Without Xcode yet, the account signs in to download it.
                    case .account: XcodeDialog(signIn: installer.installed.isEmpty ? .download : .account)
                    case .pairing: PairingDialog()
                    }
                }
 } }
            .copyImporter(isPresented: $importsPairing, allowedContentTypes: [.data]) { importPairing($0) }
            .failureAlert("Pairing", message: $failure)
            .sheet(isPresented: $showsTerms) { WithPerceptionTracking {
                NavigationStack {
                    TermsView().toolbar { DoneButton { showsTerms = false } }
                }
 } }
        }
    }

    private func check() async {
        isPaired = DeviceSupport.isPaired
        await installer.refresh()
        // Only Xcode can say who is signed in to it.
        if engine.state == .running, !installer.installed.isEmpty, let runtime = engine.runtime {
            hasAccount = (try? await runtime.xcodeAccounts(as: MacEngine.user))?.isEmpty == false
        }
    }

    private func open(_ next: Dialog) {
        presentingDialog { dialog = next }
    }

    /// Before iOS 27 the device can't pair by itself and takes the file a computer made.
    private func importPairing(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            defer { removeImportedCopy(url) }
            try DeviceSupport.importRecord(from: url)
        } catch {
            failure = error.localizedDescription
        }
        isPaired = DeviceSupport.isPaired
    }

    // MARK: Frame

    private var topBar: some View {
        HStack {
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { item in WithPerceptionTracking {
                    Capsule()
                        .fill(item == step ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondaryFill))
                        .frame(width: item == step ? 20 : 7, height: 7)
 } }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")
            Spacer()
            if step != .done {
                Button("Skip Setup", action: finish).frame(minHeight: 44)
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }

    /// How far macOS has got with being set up, on every step until the end.
    private var preparation: some View {
        HStack(spacing: 8) {
            switch engine.preparation {
            case .preparing:
                ProgressView().controlSize(.small)
                Text(engine.isDownloading ? "Downloading macOS… keep EXCode open." : "Preparing macOS… keep EXCode open.")
            case .ready:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                Text("macOS is prepared")
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text(message).lineLimit(2)
                Button("Try Again") { Task { await engine.prepare() } }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(minHeight: 28)
        .padding(.horizontal, 24)
        .animation(.smooth, value: engine.preparation)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            if step != .welcome {
                Button("Back") { show(Step(rawValue: step.rawValue - 1) ?? .welcome) }
                    .frame(minWidth: 64, minHeight: 44)
            }
            Button {
                if let next = Step(rawValue: step.rawValue + 1) { show(next) } else { finish() }
            } label: {
                Text(forward).frame(maxWidth: .infinity, minHeight: 30).contentTransition(.opacity)
            }
            .buttonStyle(FlatProminentButtonStyle())
            .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private func show(_ next: Step) {
        isGoingBack = next.rawValue < step.rawValue
        // A moment later, so that the page leaving already knows which way to go.
        Task { withAnimation(.smooth(duration: 0.45)) { step = next } }
    }

    private var turn: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let distance: CGFloat = isGoingBack ? -90 : 90
        return .asymmetric(insertion: .offset(x: distance).combined(with: .opacity),
                           removal: .offset(x: -distance).combined(with: .opacity))
    }

    /// One of the welcome's pieces, rising into place in its turn.
    private func arriving(_ order: Int, _ piece: some View) -> some View {
        piece
            .opacity(hasArrived ? 1 : 0)
            .offset(y: hasArrived || reduceMotion ? 0 : 28)
            .animation(.spring(duration: 0.6, bounce: 0.2).delay(0.1 + Double(order) * 0.12), value: hasArrived)
    }

    private var forward: String {
        switch step {
        case .welcome: "Get Started"
        case .certificate: engine.hasCertificate ? "Continue" : "Set Up Later"
        case .xcode: installer.installed.isEmpty ? "Set Up Later" : "Continue"
        case .account: hasAccount ? "Continue" : "Set Up Later"
        case .pairing: isPaired ? "Continue" : "Set Up Later"
        case .extras: "Continue"
        case .done: "Start Coding"
        }
    }

    // MARK: Pages

    @ViewBuilder private var page: some View {
        switch step {
        case .welcome: EmptyView()
        case .certificate:
            setup("checkmark.seal", "Signing Certificate",
                  "Import your developer certificate and its password. EXCode uses it to run Apple’s build tools on this device.",
                  status: engine.hasCertificate ? "Imported" : nil,
                  action: "Import Certificate…") { open(.certificate) }
        case .xcode:
            setup("hammer", "macOS and Xcode",
                  engine.hasCertificate
                      ? "macOS runs inside EXCode. Download Xcode into it with your Apple Account, or import a .xip file. It’s large, so use Wi-Fi and keep EXCode open."
                      : "macOS needs the certificate from the step before. Once it’s imported, get Xcode here.",
                  status: installer.installed.isEmpty ? nil : "Installed",
                  action: "Get Xcode…", isEnabled: engine.state == .running) { open(.xcode) }
        case .account:
            setup("person.crop.circle", "Apple Account",
                  "Xcode signs your apps and registers this device with it. Your password goes to Apple only.",
                  status: hasAccount ? "Signed in" : nil,
                  action: "Sign In…", isEnabled: engine.state == .running) { open(.account) }
        case .pairing:
            setup("iphone.radiowaves.left.and.right", "Pair This Device",
                  "This lets EXCode install the apps you build. Install LocalDevVPN from the App Store, connect it, then pair.",
                  status: isPaired ? "Paired" : nil,
                  action: DevicePairing.isSupported ? "Pair…" : "Import Pairing File…") {
                if DevicePairing.isSupported { open(.pairing) } else { importsPairing = true }
            }
        case .extras: extras
        case .done: done
        }
    }

    @ViewBuilder private func welcome(isShort: Bool, sideBySide: Bool) -> some View {
        if sideBySide {
            HStack(spacing: 32) {
                VStack(spacing: 20) {
                    if heightClass != .compact { arriving(0, AppMark()) }
                    arriving(1, welcomeHeading)
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 12) {
                    arriving(2, features(showsText: true, isShort: true))
                    arriving(3, MemoryNotice(isFull: AppEntitlements.hasFullMemory))
                }
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: isShort ? 10 : 20) {
                // A short screen keeps its room for what has to be read.
                if heightClass != .compact, !isShort { arriving(0, AppMark()) }
                arriving(1, welcomeHeading)
                arriving(2, features(showsText: !isShort, isShort: isShort))
                arriving(3, MemoryNotice(isFull: AppEntitlements.hasFullMemory))
            }
        }
    }

    private var welcomeHeading: some View {
        VStack(spacing: 8) {
            Text("Welcome to EXCode").font(.title.bold()).accessibilityAddTraits(.isHeader)
            Text("Write, build and run iOS apps, right on this device.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
    }

    private func features(showsText: Bool, isShort: Bool) -> some View {
        VStack(spacing: isShort ? 8 : 12) {
            feature("curlybraces", "A real editor", showsText ? "Projects, search, completions and Git." : nil)
            Divider()
            feature("play", "Build and run", showsText ? "Xcode compiles, and the app installs on this device." : nil)
            Divider()
            feature("apple.terminal", "A macOS terminal", showsText ? "With AI coding agents, if you like." : nil)
        }
        .padding(isShort ? 14 : 18)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24))
    }

    private var terms: some View {
        Button("By continuing you agree to the Terms of Use") { showsTerms = true }
            .font(.footnote)
            .frame(minHeight: 44)
    }

    private var extras: some View {
        VStack(spacing: 20) {
            symbol("sparkles")
            heading("Optional Extras", "Add these now, or any time in Settings.")
            panel {
                extra("arrow.triangle.branch", "GitHub", github.user.map { "Signed in as \($0.login)" } ?? "Clone and create repositories.", opens: .accounts)
                Divider()
                extra("sparkles", "AI Agents", "Claude Code, Codex, Grok Build, OpenCode and Freebuff.", opens: .agents)
                Divider()
                extra("paintbrush", "Appearance", "Theme, font and text size.", opens: .appearance)
            }
        }
    }

    private var done: some View {
        let waiting = [
            engine.hasCertificate ? nil : "Signing certificate",
            installer.installed.isEmpty ? "Xcode" : nil,
            hasAccount ? nil : "Apple Account",
            isPaired ? nil : "Pairing",
        ].compactMap(\.self)
        return VStack(spacing: 20) {
            symbol(waiting.isEmpty ? "checkmark" : "clock")
            heading(waiting.isEmpty ? "You’re All Set" : "Ready When You Are",
                    waiting.isEmpty ? "Create a project or clone one to begin."
                        : "You can write code now. Building to this device needs these, in Settings:")
            if !waiting.isEmpty {
                panel {
                    ForEach(waiting, id: \.self) { item in WithPerceptionTracking {
                        if item != waiting.first { Divider() }
                        Label(item, systemImage: "circle").frame(maxWidth: .infinity, alignment: .leading)
 } }
                }
            }
        }
    }

    // MARK: Pieces

    private func setup(
        _ name: String, _ title: String, _ text: String, status: String?, action: String, isEnabled: Bool = true,
        perform: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 20) {
            symbol(name)
            heading(title, text)
            if let status {
                Label(status, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 34)
                    .background(Color.green.opacity(0.16), in: .capsule)
            }
            Button(status == nil ? action : "Change…", action: perform)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!isEnabled)
        }
    }

    @ViewBuilder private func symbol(_ name: String) -> some View {
        if heightClass != .compact { picture(name) }
    }

    private func picture(_ name: String) -> some View {
        StepPicture(name: name)
    }

    private func heading(_ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
    }

    private func panel(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 12, content: content)
            .padding(18)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24))
    }

    private func feature(_ name: String, _ title: String, _ text: String?) -> some View {
        HStack(spacing: 14) {
            Image(systemName: name).font(.title3).frame(width: 30).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                if let text { Text(text).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
    }

    private func extra(_ name: String, _ title: String, _ text: String, opens category: SettingsCategory) -> some View {
        Button { settingUp = category } label: {
            HStack {
                feature(name, title, text)
                Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Which of the two kinds of install this is, as the signing decided.
struct MemoryNotice: View {
    let isFull: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: isFull ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(isFull ? .green : .orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(isFull ? "Full memory" : "Standard memory").font(.subheadline.weight(.semibold))
                Text(isFull ? "Your signing includes Apple’s memory permissions."
                     : "Your signing leaves out Apple’s memory permissions. Very large apps may not build, and Claude Code can’t run.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
}

/// A step's picture, which hops once as its page arrives.
private struct StepPicture: View {
    let name: String
    @State private var hops = false

    var body: some View {
        WithPerceptionTracking {
            Image(systemName: name)
                .font(.system(size: 30, weight: .light))
                .bounce(on: hops)
                .frame(width: 72, height: 72)
                .background(.secondaryFill, in: .rect(cornerRadius: 18))
                .accessibilityHidden(true)
                .task {
                    try? await Task.sleep(for: .milliseconds(350))
                    hops = true
                }
        }
    }
}
