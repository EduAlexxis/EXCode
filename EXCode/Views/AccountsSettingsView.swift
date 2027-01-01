import Perception
import SwiftUI
import SwiptermDarwin

/// Apple Accounts, their teams and certificates, as Xcode shows them. Until Xcode is installed there is only the
/// sign-in for downloading it.
struct AccountsSettingsView: View {
    private let engine = MacEngine.shared
    private let installer = XcodeInstaller.shared

    var body: some View {
        WithPerceptionTracking {
            Group {
                if installer.installed.isEmpty {
                    CentredPage { SideBySide { DownloadAccountCard(); GitHubCard() } }
                } else {
                    AccountList()
                }
            }
            .task(id: engine.state) { await installer.refresh() }
        }
    }
}

/// Cards next to each other where there's room, and on top of each other where there isn't.
private struct SideBySide<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { content }
                VStack(spacing: 16) { content }
            }
        }
    }
}

private struct CentredPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            GeometryReader { geometry in WithPerceptionTracking {
                ScrollView {
                    content
                        .frame(maxWidth: .infinity)
                        .padding(20)
                        .frame(minHeight: geometry.size.height)
                }
                .bouncesOnlyWhenNeeded()
 } }
        }
    }
}

// MARK: Accounts

private struct AccountList: View {
    private let engine = MacEngine.shared
    private let installer = XcodeInstaller.shared
    @State private var accounts: [String]?
    @State private var failure: String?
    @State private var showsDialog = false

    var body: some View {
        WithPerceptionTracking {
            Group {
                if accounts?.isEmpty == true {
                    CentredPage { SideBySide {
                        SettingsCard(
                            symbol: "person.crop.circle",
                            title: "Apple Account",
                            status: "Not signed in",
                            isDone: false,
                            description: "Xcode uses it to sign your apps and register your devices."
                        ) {
                            Button { signIn() } label: { Text("Sign In…").frame(maxWidth: .infinity) }
                                .buttonStyle(FlatProminentButtonStyle())
                                .disabled(!canSignIn)
                        } secondary: {
                            EmptyView()
                        }
                        GitHubCard()
                    } }
                } else {
                    list
                }
            }
            .fullScreenCover(isPresented: $showsDialog, onDismiss: { Task { await load() } }) { WithPerceptionTracking {
                DialogContainer { XcodeDialog(signIn: .account) }
 } }
            .task(id: engine.state) { await load() }
        }
    }

    private var canSignIn: Bool { engine.state == .running && (!installer.isBusy || installer.isSignInOnly) }

    private func signIn() { presentingDialog { showsDialog = true } }

    private var list: some View {
        Page {
            Text("Apple Accounts").font(.headline)
            if let accounts {
                Card {
                    ForEach(accounts, id: \.self) { username in WithPerceptionTracking {
                        NavigationLink {
                            AccountDetail(username: username) { Task { await load() } }
                        } label: {
                            Row(title: XcodeAccounts.name(of: username), detail: username) {
                                Avatar(name: XcodeAccounts.name(of: username), size: 36)
                            }
                        }
                        .buttonStyle(.plain)
                        Divider()
 } }
                    Button { signIn() } label: {
                        Label("Add Account…", systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .disabled(!canSignIn)
                }
            } else {
                Loading(failure: failure) { Task { await load() } }
            }
            Text("GitHub").font(.headline).padding(.top, 10)
            GitHubRow()
        }
    }

    private func load() async {
        guard let runtime = engine.runtime else { return }
        failure = nil
        do {
            accounts = try await runtime.xcodeAccounts(as: MacEngine.user)
        } catch {
            failure = error.localizedDescription
            MacEngine.shared.note("Couldn’t read accounts: \(error.localizedDescription)")
        }
    }
}

private struct AccountDetail: View {
    let username: String
    let signedOut: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var teams: [XcodeTeam]?
    @State private var failure: String?
    @State private var confirmsSignOut = false

    var body: some View {
        WithPerceptionTracking {
            Page {
                Header(title: XcodeAccounts.name(of: username), detail: username) {
                    Avatar(name: XcodeAccounts.name(of: username), size: 64)
                }
                Text("Teams").font(.headline)
                if let teams {
                    Card {
                        ForEach(teams) { team in WithPerceptionTracking {
                            if team != teams.first { Divider() }
                            NavigationLink {
                                TeamDetail(username: username, team: team)
                            } label: {
                                Row(title: team.name, detail: team.role) { Avatar(name: team.name, size: 36, isSquare: true) }
                            }
                            .buttonStyle(.plain)
 } }
                        if teams.isEmpty { Text("No Teams").foregroundStyle(.secondary).padding(.vertical, 8) }
                    }
                } else {
                    Loading(failure: failure) { Task { await load() } }
                }
                Button("Sign Out…", role: .destructive) { confirmsSignOut = true }
                    .buttonStyle(.bordered)
                    .confirmationDialog("Sign out of \(username)?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                        Button("Sign Out", role: .destructive) { signOut() }
                    }
            }
            .navigationTitle(XcodeAccounts.name(of: username))
            .navigationBarTitleDisplayMode(.inline)
            .task { if teams == nil { await load() } }
        }
    }

    private func load() async {
        guard let runtime = MacEngine.shared.runtime else { return }
        failure = nil
        do {
            let found: [XcodeTeam] = try await XcodeAccounts.run("teams", account: username, in: runtime)
            teams = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func signOut() {
        Task {
            guard let runtime = MacEngine.shared.runtime else { return }
            do {
                _ = try await runtime.removeXcodeAccount(username: username, as: MacEngine.user)
                // Apple's download sign-in is remembered separately. Signing out means both.
                try await runtime.setXcodeDownloadSession(nil, as: MacEngine.user)
                XcodeAccounts.setName(nil, of: username)
                signedOut()
                dismiss()
            } catch {
                failure = error.localizedDescription
                teams = nil
            }
        }
    }
}

// MARK: Team

private struct TeamDetail: View {
    let username: String
    let team: XcodeTeam

    @Environment(\.openURL) private var openURL
    @State private var devices: Int?
    @State private var isDownloading = false
    @State private var message: String?

    var body: some View {
        WithPerceptionTracking {
            Page {
                Header(title: team.name, detail: team.kindName) { Avatar(name: team.name, size: 64, isSquare: true) }
                Card {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Role")
                            Text(team.role.isEmpty ? "—" : team.role).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Manage…") { openURL(URL(string: "https://developer.apple.com/account")!) }
                            .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 8)
                    if team.kind == .developer {
                        Divider()
                        Label("Certificates, Identifiers, & Profiles", systemImage: "checkmark.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10)
                    }
                }
                if team.kind != .appStoreConnect {
                    Card {
                        HStack {
                            Label("On Device Testing", systemImage: "iphone")
                            Spacer()
                            if let devices {
                                Text("\(devices) Provisioned Devices").foregroundStyle(.secondary)
                            } else if message == nil {
                                ProgressView()
                            }
                        }
                        .padding(.vertical, 12)
                        Divider()
                        ViewThatFits(in: .horizontal) {
                            HStack { Spacer(); actions }
                            VStack(alignment: .trailing) { actions }.frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        .padding(.vertical, 8)
                    }
                }
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .navigationTitle(team.name)
            .navigationBarTitleDisplayMode(.inline)
            .task { if devices == nil, team.kind != .appStoreConnect { await countDevices() } }
        }
    }

    @ViewBuilder private var actions: some View {
        Button { Task { await downloadProfiles() } } label: {
            if isDownloading { ProgressView() } else { Text("Download Manual Profiles") }
        }
        .buttonStyle(.bordered)
        .disabled(isDownloading)
        NavigationLink("Manage Certificates…") { CertificateList(username: username, team: team) }
            .buttonStyle(.bordered)
    }

    private func countDevices() async {
        guard let runtime = MacEngine.shared.runtime else { return }
        do {
            let found: XcodeAccounts.Count = try await XcodeAccounts.run("devices", account: username, [team.id], in: runtime)
            devices = found.count
        } catch {
            message = error.localizedDescription
        }
    }

    private func downloadProfiles() async {
        guard let runtime = MacEngine.shared.runtime else { return }
        isDownloading = true
        defer { isDownloading = false }
        do {
            let _: XcodeAccounts.Done = try await XcodeAccounts.run("download", account: username, [team.id], in: runtime)
            message = "Manual profiles are up to date."
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: Certificates

private struct CertificateList: View {
    let username: String
    let team: XcodeTeam

    @State private var list: XcodeCertificateList?
    @State private var failure: String?
    @State private var isWorking = false
    @State private var revoking: XcodeCertificate?

    var body: some View {
        WithPerceptionTracking {
            Page {
                if let list {
                    let groups = Dictionary(grouping: list.items.sorted { $0.issued > $1.issued }, by: \.typeName)
                    ForEach(groups.keys.sorted(), id: \.self) { type in WithPerceptionTracking {
                        Text(type).font(.headline)
                        Card {
                            ForEach(groups[type] ?? []) { certificate in WithPerceptionTracking {
                                if certificate != groups[type]?.first { Divider() }
                                row(certificate)
 } }
                        }
 } }
                    if list.items.isEmpty { Text("No Certificates").foregroundStyle(.secondary) }
                    if let warning = list.warning { Text(warning).font(.footnote).foregroundStyle(.secondary) }
                    if let failure { Text(failure).font(.footnote).foregroundStyle(.red).textSelection(.enabled) }
                } else {
                    Loading(failure: failure) { Task { await load() } }
                }
            }
            .navigationTitle("Certificates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isWorking {
                    ProgressView()
                } else if let types = list?.creationTypes, !types.isEmpty {
                    Menu("Create Certificate", systemImage: "plus") {
                        ForEach(types) { type in
                            Button(type.name) { change("create", [team.id, type.id]) }
                        }
                    }
                }
            }
            .confirmationDialog(
                "Revoke this certificate?", isPresented: Binding { revoking != nil } set: { if !$0 { revoking = nil } },
                titleVisibility: .visible, presenting: revoking
            ) { certificate in
                Button("Revoke", role: .destructive) { change("revoke", [team.id, certificate.type, certificate.id]) }
            } message: { _ in
                Text("Anything signed with it stops being trusted. This can’t be undone.")
            }
            .task { if list == nil { await load() } }
        }
    }

    private func row(_ certificate: XcodeCertificate) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(certificate.machine.isEmpty ? certificate.name : certificate.machine)
                Text("Expires \(certificate.expires.formatted(date: .abbreviated, time: .omitted))\(certificate.installed ? " · In macOS" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if certificate.canRevoke {
                Button("Revoke", role: .destructive) { revoking = certificate }
                    .buttonStyle(.borderless)
                    .disabled(isWorking)
            }
        }
        .padding(.vertical, 10)
    }

    private func load() async {
        guard let runtime = MacEngine.shared.runtime else { return }
        failure = nil
        do {
            list = try await XcodeAccounts.run("certificates", account: username, [team.id], in: runtime)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func change(_ command: String, _ arguments: [String]) {
        Task {
            guard let runtime = MacEngine.shared.runtime else { return }
            isWorking = true
            defer { isWorking = false }
            do {
                let _: XcodeAccounts.Done = try await XcodeAccounts.run(command, account: username, arguments, in: runtime)
                await load()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

// MARK: GitHub

/// The GitHub account, laid out as the Apple Accounts above it are.
private struct GitHubRow: View {
    private let github = GitHub.shared
    @State private var showsSignIn = false
    @State private var confirmsSignOut = false

    var body: some View {
        WithPerceptionTracking {
            Card {
                if let user = github.user {
                    HStack(spacing: 12) {
                        Avatar(name: user.login, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user.login)
                            Text("Signed in").font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        Spacer()
                        Button("Sign Out…", role: .destructive) { confirmsSignOut = true }
                            .buttonStyle(.bordered)
                            .confirmationDialog("Sign out of GitHub?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                                Button("Sign Out", role: .destructive) { github.signOut() }
                            }
                    }
                    .padding(.vertical, 10)
                } else {
                    Button { presentingDialog { showsSignIn = true } } label: {
                        Label("Sign In…", systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(.rect)
                    }
                }
            }
            .fullScreenCover(isPresented: $showsSignIn) { WithPerceptionTracking { DialogContainer { GitHubSignInDialog() } } }
        }
    }
}

// MARK: Pieces

private struct Page<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(20)
            }
        }
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) { content }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
        }
    }
}

private struct Row<Leading: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let leading: Leading

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 12) {
                leading
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
    }
}

private struct Header<Picture: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let picture: Picture

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 6) {
                picture
                Text(title).font(.title3.bold())
                Text(detail).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct Avatar: View {
    let name: String
    let size: CGFloat
    var isSquare = false

    var body: some View {
        WithPerceptionTracking {
            Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined())
                .font(.system(size: size * 0.38, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(isSquare ? Color.red.gradient : Color.gray.gradient, in: .rect(cornerRadius: isSquare ? size * 0.2 : size / 2))
                .accessibilityHidden(true)
        }
    }
}

private struct Loading: View {
    let failure: String?
    let retry: () -> Void

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 10) {
                if let failure {
                    Text(failure).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("Try Again", action: retry).buttonStyle(.bordered)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }
}

// MARK: Before Xcode

private struct DownloadAccountCard: View {
    private let engine = MacEngine.shared
    private let installer = XcodeInstaller.shared
    @AppStorage("appleAccount") private var account = ""
    @State private var isSignedIn = false
    @State private var showsDialog = false

    var body: some View {
        WithPerceptionTracking {
            SettingsCard(
                symbol: "person.crop.circle",
                title: "Apple Account",
                status: isSignedIn ? "Signed in" : "Not signed in",
                isDone: isSignedIn,
                description: description
            ) {
                if isSignedIn {
                    Button(role: .destructive) { signOut() } label: { Text("Sign Out").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                } else {
                    Button { presentingDialog { showsDialog = true } } label: {
                        Text("Sign In…").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FlatProminentButtonStyle())
                    .disabled(engine.state != .running || (installer.isBusy && !installer.isSignInOnly))
                }
            } secondary: {
                EmptyView()
            }
            .fullScreenCover(isPresented: $showsDialog, onDismiss: { Task { await refresh() } }) { WithPerceptionTracking {
                DialogContainer { XcodeDialog(signIn: .download) }
 } }
            .task(id: engine.state) { await refresh() }
            .task(id: installer.isBusy) { await refresh() }
        }
    }

    private var description: String {
        if isSignedIn, !account.isEmpty { return "\(account) is used to download Xcode from Apple." }
        if engine.state != .running { return "Used to download Xcode. macOS has to be running to sign in." }
        return "Used to download Xcode from Apple. Teams and certificates appear here once Xcode is installed."
    }

    private func refresh() async {
        guard let runtime = engine.runtime else { return }
        isSignedIn = (try? await runtime.xcodeDownloadSession(as: MacEngine.user)) != nil
    }

    private func signOut() {
        Task {
            try? await engine.runtime?.setXcodeDownloadSession(nil, as: MacEngine.user)
            await refresh()
        }
    }
}
