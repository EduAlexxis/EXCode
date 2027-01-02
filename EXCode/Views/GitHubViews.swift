import Perception
import SwiftUI

/// The GitHub account in Settings: a card saying who is signed in, with the way in or out.
struct GitHubCard: View {
    private let github = GitHub.shared
    @State private var showsSignIn = false
    @State private var confirmsSignOut = false

    var body: some View {
        WithPerceptionTracking {
            SettingsCard(
                symbol: "person.crop.square",
                title: "GitHub",
                status: github.user.map { "Signed in as \($0.login)" } ?? "Not signed in",
                isDone: github.user != nil,
                description: "Clone your repositories, private ones too, and push your work."
            ) {
                if github.user == nil {
                    Button { presentingDialog { showsSignIn = true } } label: { Text("Sign In…").frame(maxWidth: .infinity) }
                        .buttonStyle(FlatProminentButtonStyle())
                } else {
                    Button("Sign Out…", role: .destructive) { confirmsSignOut = true }
                        .buttonStyle(.bordered)
                        .confirmationDialog("Sign out of GitHub?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                            Button("Sign Out", role: .destructive) { github.signOut() }
                        }
                }
            } secondary: {
                EmptyView()
            }
            .fullScreenCover(isPresented: $showsSignIn) { WithPerceptionTracking { DialogContainer { GitHubSignInDialog() } } }
        }
    }
}

/// Signing in is done on GitHub: EXCode shows a code to approve there, so it never sees the password.
struct GitHubSignInDialog: View {
    @Environment(\.closeDialog) private var close
    @State private var showsBrowser = false
    @State private var code: GitHub.DeviceCode?
    @State private var copied = false
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        WithPerceptionTracking {
            DialogCard(title: "Sign In to GitHub", isSmall: true) {
                VStack(spacing: 16) {
                    if let failure {
                        Text(failure).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
                        Button("Try Again") { attempt += 1 }.buttonStyle(FlatProminentButtonStyle())
                    } else if let code {
                        Text("Enter this code on GitHub and approve EXCode.")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Text(code.user_code)
                            .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(maxWidth: .infinity, minHeight: 64)
                            .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
                        Button {
                            UIPasteboard.general.string = code.user_code
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy Code", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        Button("Open GitHub") {
                            // Ready to paste on the page it opens.
                            UIPasteboard.general.string = code.user_code
                            copied = true
                            showsBrowser = true
                        }
                        .buttonStyle(FlatProminentButtonStyle())
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Waiting for your approval…").font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        ProgressView("Getting a code…").frame(minHeight: 160)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            // Closing the pop-up stops the asking.
            .task(id: attempt) { await signIn() }
            .sheet(isPresented: $showsBrowser) { WithPerceptionTracking {
                if let code {
                    SafariView(url: code.verification_uri) { showsBrowser = false }
                        .ignoresSafeArea()
                }
            } }
        }
    }

    private func signIn() async {
        code = nil
        copied = false
        failure = nil
        do {
            let new = try await GitHub.shared.deviceCode()
            code = new
            AppLog.write("GitHub sign-in: waiting for approval")
            try await GitHub.shared.signIn(with: new)
            AppLog.write("GitHub sign-in: done")
            if showsBrowser {
                showsBrowser = false
                // The browser has to be gone before the pop-up under it can close.
                try? await Task.sleep(for: .milliseconds(500))
            }
            close()
        } catch {
            if !Task.isCancelled {
                AppLog.write("GitHub sign-in failed: \(AppLog.describe(error))")
                showsBrowser = false
                failure = error.localizedDescription
            }
        }
    }
}

/// The Repositories section of the project browser: what's on GitHub, a tap away from being on the device.
struct GitHubRepositoriesView: View {
    let search: String
    /// Opens the project in this folder.
    let open: (URL) -> Void

    private let github = GitHub.shared
    @Environment(ProjectStore.self) private var store
    @State private var showsSignIn = false
    @State private var cloning: Int?
    @State private var failure: String?

    private var shown: [GitHub.Repository] {
        (github.repositories ?? []).filter {
            search.isEmpty || $0.full_name.localizedStandardContains(search) || $0.description?.localizedStandardContains(search) == true
        }
    }

    var body: some View {
        WithPerceptionTracking {
            Group {
                if github.user == nil {
                    UnavailableView {
                        Label("Your GitHub Repositories", systemImage: "arrow.triangle.branch")
                    } description: {
                        Text("Sign in to see them here and clone them with a tap.")
                    } actions: {
                        Button("Sign In to GitHub") { presentingDialog { showsSignIn = true } }
                            .buttonStyle(FlatProminentButtonStyle())
                    }
                } else if github.repositories == nil {
                    if let problem = github.failure {
                        UnavailableView {
                            Label("Couldn’t Reach GitHub", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(problem)
                        } actions: {
                            Button("Try Again") { Task { await github.loadRepositories() } }
                        }
                    } else {
                        ProgressView()
                    }
                } else {
                    List(shown) { repository in WithPerceptionTracking { row(repository) } }
                        .listStyle(.plain)
                        .refreshable { await github.loadRepositories() }
                        .overlay {
                            if shown.isEmpty { UnavailableView.search(text: search) }
                        }
                }
            }
            .task(id: github.user?.login) {
                // Each time it comes up, as repositories are made and pushed to elsewhere too.
                await github.loadRepositories()
            }
            .fullScreenCover(isPresented: $showsSignIn) { WithPerceptionTracking { DialogContainer { GitHubSignInDialog() } } }
            .alert("Couldn’t Clone", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    /// Where a clone of the repository lands.
    private func folder(of repository: GitHub.Repository) -> URL {
        store.repositories.appending(path: repository.name, directoryHint: .isDirectory)
    }

    /// The folder on this device that is linked to the repository: a project of the user's own, or a clone.
    private func local(_ repository: GitHub.Repository) -> URL? {
        // The clone's folder is looked at too, as another owner's repository of the same name may be what's in it.
        (store.projects.map(\.url) + [folder(of: repository)]).first { url in
            let folder = url.pathExtension == "xcodeproj" ? url.deletingLastPathComponent() : url
            // Projects kept outside the app have to be asked for.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let config = try? String(contentsOf: folder.appending(path: ".git/config"), encoding: .utf8)
            return config.map { Self.links($0, to: repository.full_name) } ?? false
        }
    }

    /// Whether a repository's Git settings name `owner/name` on GitHub as a server.
    nonisolated static func links(_ config: String, to fullName: String) -> Bool {
        config.split(whereSeparator: \.isNewline).contains { line in
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0] == "url" else { return false }
            var address = parts[1].lowercased()
            if address.hasSuffix("/") { address.removeLast() }
            if address.hasSuffix(".git") { address.removeLast(4) }
            let name = fullName.lowercased()
            return address.hasSuffix("github.com/\(name)") || address.hasSuffix("github.com:\(name)")
        }
    }

    private func row(_ repository: GitHub.Repository) -> some View {
        let here = local(repository)
        let isHere = here != nil
        return Button {
            if let here { open(here) } else { clone(repository) }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: repository.isPrivate ? "lock" : repository.fork ? "arrow.triangle.branch" : "book.closed")
                    .frame(width: 26)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(repository.full_name).font(.body.weight(.medium))
                    if let description = repository.description, !description.isEmpty {
                        Text(description).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    HStack(spacing: 10) {
                        if let language = repository.language { Text(language) }
                        if let pushed = repository.pushed_at { Text(pushed, format: .relative(presentation: .named)) }
                    }
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                if cloning == repository.id {
                    ProgressView()
                } else {
                    Text(isHere ? "Open" : "Clone")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 30)
                        .background(.tertiaryFill, in: .capsule)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(cloning != nil)
    }

    private func clone(_ repository: GitHub.Repository) {
        cloning = repository.id
        Task {
            do {
                let folder = try await RepositoryCloner.clone(from: repository.clone_url, into: store.repositories, branch: "")
                store.reload()
                open(folder)
            } catch {
                failure = error.localizedDescription
            }
            cloning = nil
        }
    }
}

/// Puts a project that has no server yet on GitHub.
struct PublishToGitHub: View {
    let folder: URL
    let publish: (_ name: String, _ isPrivate: Bool) -> Void
    let cancel: () -> Void

    @State private var name = ""
    @State private var isPrivate = true

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 10) {
                TextField("Repository name", text: $name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
                Toggle("Private", isOn: $isPrivate)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
                HStack {
                    Button("Cancel", action: cancel).buttonStyle(.bordered)
                    Spacer()
                    Button("Create") { publish(name, isPrivate) }
                        .buttonStyle(.borderedProminent)
                        .disabled(name.isEmpty)
                }
            }
            .onAppear {
                name = String(folder.lastPathComponent.map { $0.isLetter || $0.isNumber || "-_.".contains($0) ? $0 : "-" })
            }
        }
    }
}
