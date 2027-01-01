import Perception
import SwiftUI
import UniformTypeIdentifiers

/// The same centred card as New Project: where Xcode comes from, which version, then how it is going.
struct XcodeDialog: View {
    private enum Source { case download, file }
    private enum Step { case choose, versions }

    /// Opened from Accounts, to sign in and nothing else.
    enum SignIn { case download, account }
    var signIn: SignIn?

    private var signInOnly: Bool { signIn != nil }

    private func startSignIn() {
        if signIn == .account { installer.startAccountSignIn() } else { installer.startSignIn() }
    }

    @Environment(\.closeDialog) private var close
    private let installer = XcodeInstaller.shared
    @State private var step = Step.choose
    @State private var source = Source.download
    @State private var releases: [XcodeRelease]?
    @State private var release: XcodeRelease.ID?
    @State private var isImporting = false
    @State private var loadFailure: String?

    @AppStorage("appleAccount") private var account = ""
    @State private var password = ""
    @State private var showsPassword = false
    @State private var code = ""

    private var title: String {
        if installer.didFinish { return installer.isSignInOnly ? "Signed In" : "Xcode Installed" }
        if installer.failure != nil { return installer.isSignInOnly ? "Couldn’t Sign In" : "Couldn’t Install" }
        switch installer.question {
        case .account: return "Sign In to Apple"
        case .code: return "Verification Code"
        case .phone: return "Send a Code"
        case nil: break
        }
        if installer.isBusy { return installer.isSignInOnly ? "Signing In" : "Installing Xcode" }
        if signInOnly { return "Sign In to Apple" }
        return step == .versions ? "Choose a Version" : "Get Xcode"
    }

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                header
                ScrollView {
                    content
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 40)
                        .padding(.vertical, 20)
                }
                .bouncesOnlyWhenNeeded()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
            .background(Color(.secondarySystemBackground))
            .clipShape(.rect(cornerRadius: 28))
            .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.separatorLine) }
            .frame(maxWidth: 560, maxHeight: 700)
            .padding(16)
            .onAppear {
                guard signInOnly, !installer.isBusy else { return }
                installer.acknowledge()
                startSignIn()
            }
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data]) { result in
                switch result {
                case let .success(url): installer.install(file: url)
                case let .failure(error): installer.failure = error.localizedDescription
                }
            }
        }
    }

    private var header: some View {
        Text(title)
            .dialogTitle()
            .lineLimit(2)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.top, 24)
    }

    @ViewBuilder private var content: some View {
        if installer.didFinish {
            outcome("checkmark.circle.fill", color: .green, text: signIn == .account ? "Xcode can now use your account." : installer.isSignInOnly ? "You can now download Xcode." : "Xcode is ready inside macOS.")
        } else if let failure = installer.failure {
            outcome("exclamationmark.triangle.fill", color: .orange, text: failure)
        } else if let question = installer.question {
            sign(question)
        } else if let job = installer.job {
            VStack(spacing: 16) {
                Text(job.title).multilineTextAlignment(.center)
                if let fraction = job.fraction {
                    ProgressView(value: fraction)
                    Text("\(Int(fraction * 100))%").font(.title2.monospacedDigit())
                } else {
                    ProgressView().controlSize(.large)
                }
                if !installer.isSignInOnly {
                Text("This takes a long time. You can close this and it carries on, but keep EXCode open and the device charged.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                }
            }
        } else if signInOnly {
            ProgressView().controlSize(.large)
        } else if step == .versions {
            versions
        } else {
            HStack(spacing: 12) {
                tile(.download, title: "Download from Apple", symbol: "icloud.and.arrow.down")
                tile(.file, title: "Import .xip File", symbol: "doc.zipper")
            }
        }
    }

    private func tile(_ value: Source, title: String, symbol: String) -> some View {
        let isSelected = source == value
        return Button { source = value } label: {
            VStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 36, weight: .light))
                    .frame(height: 48)
                Text(title)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: 170, minHeight: 124)
            .background(isSelected ? AnyShapeStyle(.quaternaryFill) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
            }
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var versions: some View {
        if let releases {
            VStack(spacing: 8) {
                Text("\(freeSpace) free. Xcode needs tens of gigabytes while it installs.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(releases.prefix(20)) { item in WithPerceptionTracking {
                    let isInstalled = installer.isInstalled(item)
                    Button { release = item.id } label: {
                        HStack {
                            Text("Xcode \(item.displayVersion)")
                            Spacer()
                            Text(isInstalled ? "Installed" : item.archiveSize.formatted(.byteCount(style: .file)))
                                .foregroundStyle(.secondary)
                            Image(systemName: "checkmark").foregroundStyle(.tint).opacity(release == item.id ? 1 : 0)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(.tertiaryFill, in: .rect(cornerRadius: 12))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(isInstalled)
                    .opacity(isInstalled ? 0.45 : 1)
 } }
            }
        } else if let loadFailure {
            Text(loadFailure).foregroundStyle(.red)
        } else {
            ProgressView("Loading versions…")
        }
    }

    private var freeSpace: String {
        let values = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return (values?.volumeAvailableCapacityForImportantUsage ?? 0).formatted(.byteCount(style: .file))
    }

    @ViewBuilder private func sign(_ question: XcodeInstaller.Question) -> some View {
        switch question {
        case .account:
            VStack(spacing: 12) {
                field {
                    TextField("Apple Account email", text: $account)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                }
                field {
                    HStack {
                        Group {
                            if showsPassword {
                                TextField("Password", text: $password)
                            } else {
                                SecureField("Password", text: $password)
                            }
                        }
                        Button { showsPassword.toggle() } label: {
                            Image(systemName: showsPassword ? "eye.slash" : "eye")
                                .frame(width: 32, height: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(showsPassword ? "Hide password" : "Show password")
                    }
                }
                Text("Your email and password are case-sensitive. You sign in with Apple directly; the password isn’t saved.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case let .code(allowSMS, incorrect):
            VStack(spacing: 12) {
                if let notice = installer.notice { Text(notice).foregroundStyle(.secondary) }
                field { TextField("Code", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode) }
                if incorrect { Text("That code wasn’t right.").font(.footnote).foregroundStyle(.red) }
                HStack(spacing: 24) {
                    Button("Send Again") { installer.answer(.resend) }
                    if allowSMS { Button("Text Me Instead") { installer.answer(.sms) } }
                }
                .frame(minHeight: 44)
            }
        case let .phone(numbers):
            VStack(spacing: 8) {
                ForEach(numbers, id: \.id) { number in WithPerceptionTracking {
                    Button(number.displayNumber) { installer.choose(number) }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(.tertiaryFill, in: .rect(cornerRadius: 12))
 } }
            }
        }
    }

    private func field(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(.tertiaryFill, in: .rect(cornerRadius: 12))
    }

    private func outcome(_ symbol: String, color: Color, text: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 60))
                .foregroundStyle(color)
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var footer: some View {
        VStack(spacing: 16) {
            Divider()
            HStack(spacing: 24) {
                if signInOnly, !installer.didFinish {
                    Button("Cancel") {
                        installer.cancel()
                        installer.acknowledge()
                        close()
                    }
                    .frame(minHeight: 44)
                    .keyboardShortcut(.cancelAction)
                    Spacer()
                } else if installer.isBusy {
                    Button("Cancel Install", role: .destructive) { installer.cancel() }.frame(minHeight: 44)
                    Spacer()
                    Button("Hide") { close() }.frame(minHeight: 44)
                } else if !installer.didFinish {
                    Button(step == .choose || installer.failure != nil ? "Cancel" : "Back") {
                        if step == .choose || installer.failure != nil {
                            installer.acknowledge()
                            close()
                        } else {
                            step = .choose
                        }
                    }
                    .frame(minHeight: 44)
                    .keyboardShortcut(.cancelAction)
                    Spacer()
                } else {
                    Spacer()
                }
                primary
            }
            .frame(minHeight: 48)
        }
        .padding(.horizontal, 40)
        .padding(.bottom, 20)
        .background(Color(.secondarySystemBackground))
    }

    @ViewBuilder private var primary: some View {
        if installer.didFinish {
            action("Done") {
                installer.acknowledge()
                close()
            }
        } else if installer.failure != nil {
            action("Try Again") {
                installer.acknowledge()
                if signInOnly { startSignIn() }
            }
        } else if case .account = installer.question {
            action("Sign In") {
                account = account.trimmingCharacters(in: .whitespacesAndNewlines)
                installer.signIn(account: account, password: password)
                password = ""
                showsPassword = false
            }
            .disabled(account.isEmpty || password.isEmpty)
        } else if case .code = installer.question {
            action("Verify") {
                installer.answer(.code(code))
                code = ""
            }
            .disabled(code.isEmpty)
        } else if !installer.isBusy, !signInOnly {
            if step == .choose {
                action("Next") {
                    if source == .file { isImporting = true } else { showVersions() }
                }
            } else {
                action("Download") {
                    if let chosen = releases?.first(where: { $0.id == release }) { installer.download(chosen) }
                }
                .disabled(release == nil)
            }
        }
    }

    private func action(_ title: String, perform: @escaping () -> Void) -> some View {
        Button(title, action: perform)
            .buttonStyle(FlatProminentButtonStyle())
            .keyboardShortcut(.defaultAction)
    }

    private func showVersions() {
        step = .versions
        loadFailure = nil
        guard releases == nil else { return }
        Task {
            do {
                releases = try await XcodeRelease.available()
                await installer.refresh()
                release = releases?.first { !installer.isInstalled($0) }?.id
            } catch {
                loadFailure = error.localizedDescription
            }
        }
    }
}
