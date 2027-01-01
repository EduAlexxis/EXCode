import Perception
import Security
import SwiftUI

/// Changes, commits and branches of the project's repository.
struct GitView: View {
    let folder: URL
    /// Called after files were put back, so the editor can read them again.
    var didChange: () -> Void = {}

    @State private var summary: GitRepository.Summary?
    @State private var isLoaded = false
    /// Files left out of the next commit.
    @State private var excluded: Set<String> = []
    /// The file whose changes are on screen.
    @State private var viewing: GitRepository.Change?
    @State private var lines: [GitRepository.DiffLine] = []
    @State private var discarding: GitRepository.Change?
    @State private var showsHistory = false
    @State private var history: [GitRepository.Commit] = []
    /// The commit whose changes are on screen.
    @State private var opened: GitRepository.Commit?
    @State private var message = ""
    @State private var activity: String?
    @State private var failure: String?
    @State private var showsBranchName = false
    @State private var branchName = ""
    @State private var showsSignIn = false
    @State private var user = ""
    @State private var token = ""
    @State private var showsIdentity = false
    @AppStorage(GitIdentity.nameKey) private var name = ""
    @State private var isPublishing = false
    @State private var showsGitHubSignIn = false

    private var repository: GitRepository { GitRepository(folder: folder) }
    private var host: String? { summary?.remoteURL.flatMap { URL(string: $0)?.host() } }

    var body: some View {
        WithPerceptionTracking {
            Group {
                if let summary {
                    content(summary)
                } else if isLoaded {
                    if let activity {
                        ProgressView(activity)
                    } else if isPublishing {
                        PublishToGitHub(folder: folder, publish: publish) { isPublishing = false }
                            .padding(12)
                            .buttonStyle(.plain)
                    } else {
                        UnavailableView {
                            Label("Not a Git Repository", systemImage: "arrow.triangle.branch")
                        } actions: {
                            Button("Create GitHub Repository") { askToPublish() }
                                .buttonStyle(FlatProminentButtonStyle())
                            Button("Only on This Device") { run("Starting…") { try await repository.initialize() } }
                                .frame(minHeight: 44)
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task { await load() }
            // Here rather than on the content, which a folder without a repository doesn't have.
            .fullScreenCover(isPresented: $showsGitHubSignIn) { WithPerceptionTracking { DialogContainer { GitHubSignInDialog() } } }
            .alert("Discard Changes?", isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                   presenting: discarding) { change in
                Button("Cancel", role: .cancel) {}
                Button("Discard", role: .destructive) {
                    viewing = nil
                    run("Discarding…") {
                        try await repository.discard(change.path)
                        await MainActor.run { didChange() }
                    }
                }
            } message: { change in
                Text(change.kind == .added
                     ? "“\(change.path)” was never committed, so it will be deleted. This can’t be undone."
                     : "“\(change.path)” goes back to the last commit. Your changes to it are lost.")
            }
            .alert("Git", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
            .alert("New Branch", isPresented: $showsBranchName) {
                TextField("Name", text: $branchName).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Create") { run("Creating…") { try await repository.createBranch(branchName) } }
            }
            .alert("Sign In to \(host ?? "Server")", isPresented: $showsSignIn) {
                TextField("User name", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Access token", text: $token)
                Button("Cancel", role: .cancel) { token = "" }
                Button("Save") {
                    if let host { GitCredentials.save(.init(user: user, token: token), for: host) }
                    token = ""
                }
            } message: {
                Text("Use an access token, not your password. It’s kept in the keychain. Then try again.")
            }
            .alert("What’s Your Name?", isPresented: $showsIdentity) {
                TextField("Name", text: $name).autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Commit") {
                    if let summary { commit(summary) }
                }
            } message: {
                Text("It goes into your commits. You’re only asked once; change it in Settings under General.")
            }
        }
    }

    private func content(_ summary: GitRepository.Summary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // A diff gets the room to itself.
            if viewing == nil && opened == nil {
                header(summary)
                IconTabs(items: [(false, "Changes", "plusminus"), (true, "History", "clock")], selection: $showsHistory)
            }
            if isPublishing {
                PublishToGitHub(folder: folder, publish: publish) { isPublishing = false }
                Spacer(minLength: 0)
            } else if showsHistory {
                if let opened { commitView(opened) } else { historyList }
            } else if let viewing {
                changesView(viewing)
            } else if summary.changes.isEmpty {
                UnavailableView(
                    "No Changes", systemImage: "checkmark.circle",
                    description: Text(summary.lastCommit.map { "Last commit: \($0)" } ?? "Nothing to commit.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(summary.changes) { change in WithPerceptionTracking { row(change) } }
                    }
                }
                .background(Color(.systemBackground), in: .rect(cornerRadius: 14))
                commitBar(summary)
            }
        }
        .padding(12)
        .buttonStyle(.plain)
    }

    private func askToPublish() {
        if GitHub.shared.user == nil { presentingDialog { showsGitHubSignIn = true } } else { isPublishing = true }
    }

    private func publish(_ name: String, isPrivate: Bool) {
        isPublishing = false
        let author = GitIdentity.name(typed: self.name)
        let email = GitIdentity.address(for: author)
        run("Publishing…") {
            // First, so that nothing is made on GitHub for a folder that can't be sent there.
            try await repository.prepareForPublishing(name: author, email: email)
            let made = try await GitHub.shared.createRepository(named: name, isPrivate: isPrivate)
            try await repository.addRemote(made.clone_url)
            try await repository.push(GitCredentials.load(for: GitHub.host))
        }
    }

    private func header(_ summary: GitRepository.Summary) -> some View {
        HStack(spacing: 16) {
            Menu {
                ForEach(summary.local, id: \.self) { branch in
                    Button {
                        run("Switching…") { try await repository.switchBranch(to: branch, fromServer: false) }
                    } label: {
                        if branch == summary.branch { Label(branch, systemImage: "checkmark") } else { Text(branch) }
                    }
                }
                if !summary.remote.isEmpty {
                    Section("On the Server") {
                        ForEach(summary.remote, id: \.self) { branch in
                            Button(branch) { run("Switching…") { try await repository.switchBranch(to: branch, fromServer: true) } }
                        }
                    }
                }
                Button("New Branch…", systemImage: "plus") {
                    branchName = ""
                    showsBranchName = true
                }
            } label: {
                Label(summary.branch, systemImage: "arrow.triangle.branch")
                    .font(.headline)
                    .lineLimit(1)
                    .frame(minHeight: 44)
            }
            Spacer(minLength: 0)
            if let activity {
                ProgressView()
                Text(activity).font(.caption).foregroundStyle(.secondary)
            } else if summary.remoteURL == nil {
                Button("Create GitHub Repository", systemImage: "square.and.arrow.up") { askToPublish() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(minHeight: 44)
            } else {
                server("Fetch", "arrow.clockwise", count: 0) { try await repository.fetch($0) }
                server("Pull", "arrow.down", count: summary.behind) { try await repository.pull($0) }
                server("Push", "arrow.up", count: summary.ahead) { try await repository.push($0) }
                Menu {
                    Button("Sign In…", systemImage: "key") {
                        if host == GitHub.host { return presentingDialog { showsGitHubSignIn = true } }
                        user = host.flatMap { GitCredentials.load(for: $0)?.user } ?? ""
                        showsSignIn = true
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect)
                }
                .accessibilityLabel("Server options")
            }
        }
    }

    private func server(
        _ title: String, _ symbol: String, count: Int,
        action: @escaping @Sendable (GitRepository.Credential?) async throws -> Void
    ) -> some View {
        Button {
            let credential = host.flatMap { GitCredentials.load(for: $0) }
            run("\(title)ing…") { try await action(credential) }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                Text(count > 0 ? "\(title) \(count)" : title).font(.caption2)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .foregroundStyle(.tint)
    }

    private func row(_ change: GitRepository.Change) -> some View {
        let isIncluded = !excluded.contains(change.path)
        return HStack(spacing: 4) {
            Button {
                if isIncluded { excluded.insert(change.path) } else { excluded.remove(change.path) }
            } label: {
                Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isIncluded ? Color.accentColor : .secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel(isIncluded ? "Leave out of commit" : "Include in commit")
            Button { show(change) } label: {
                HStack(spacing: 10) {
                    Text(change.path).font(.subheadline).lineLimit(1).truncationMode(.head)
                    Spacer(minLength: 0)
                    Text(change.kind.rawValue)
                        .font(.system(.footnote, design: .monospaced).bold())
                        .foregroundStyle(change.kind == .added ? Color.green : change.kind == .deleted ? .red : .orange)
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.trailing, 12)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
        }
        .contextMenu {
            Button("Discard Changes", systemImage: "arrow.uturn.backward", role: .destructive) { discarding = change }
        }
    }

    private func show(_ change: GitRepository.Change) {
        lines = []
        viewing = change
        Task {
            do { lines = try await repository.diff(of: change.path) } catch { failure = error.localizedDescription }
        }
    }

    private func changesView(_ change: GitRepository.Change) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button { viewing = nil } label: {
                    Label("Changes", systemImage: "chevron.backward").frame(minHeight: 44)
                }
                Text(change.path).font(.subheadline).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
                Button("Discard", role: .destructive) { discarding = change }
                    .foregroundStyle(.red)
                    .frame(minHeight: 44)
            }
            diffLines
        }
    }

    private var diffLines: some View {
        // How many lines each file gained and lost.
        var counts: [Int: (added: Int, removed: Int)] = [:]
        var file = 0
        for (index, line) in lines.enumerated() {
            if line.origin == "F" { file = index }
            if line.origin == "+" { counts[file, default: (0, 0)].added += 1 }
            if line.origin == "-" { counts[file, default: (0, 0)].removed += 1 }
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in WithPerceptionTracking {
                    switch line.origin {
                    case "F": fileHeading(line.text, counts[index])
                    case "H": blockHeading(line.text)
                    default: codeLine(line)
                    }
 } }
            }
            .padding(.bottom, 8)
        }
        .background(Color(.systemBackground))
        .clipShape(.rect(cornerRadius: 14))
    }

    private func fileHeading(_ path: String, _ count: (added: Int, removed: Int)?) -> some View {
        HStack(spacing: 8) {
            Text(path).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            if let count {
                if count.added > 0 { Text("+\(count.added)").foregroundStyle(.green) }
                if count.removed > 0 { Text("−\(count.removed)").foregroundStyle(.red) }
            }
        }
        .font(.footnote.weight(.semibold))
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(.tertiarySystemBackground), in: Rectangle())
    }

    /// "@@ -5,6 +7,8 @@" says the block starts at line 7 of the new file.
    private func blockHeading(_ text: String) -> some View {
        let start = text.firstMatch(of: /\+(\d+)/).map { "Line \($0.1)" } ?? text
        return Text(start)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
    }

    private func codeLine(_ line: GitRepository.DiffLine) -> some View {
        let color: Color = line.origin == "+" ? .green : line.origin == "-" ? .red : .clear
        return HStack(alignment: .top, spacing: 8) {
            Text(line.origin == "+" ? "+" : line.origin == "-" ? "−" : " ").foregroundStyle(color)
            Text(line.text).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(.footnote, design: .monospaced))
        .foregroundStyle(line.origin == "B" ? Color.secondary : .primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        // Square edges, so neighbouring lines make one band.
        .background(color.opacity(0.18), in: Rectangle())
    }

    // MARK: History

    @ViewBuilder private var historyList: some View {
        if history.isEmpty {
            UnavailableView("No Commits Yet", systemImage: "clock")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(history) { commit in WithPerceptionTracking {
                        Button { show(commit) } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(commit.title).font(.subheadline).lineLimit(1)
                                    Text("\(commit.author) · \(commit.date.formatted(date: .abbreviated, time: .shortened)) · \(commit.id.prefix(7))")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 52)
                            .contentShape(.rect)
                        }
                        Divider().padding(.leading, 14)
 } }
                }
            }
            .background(Color(.systemBackground), in: .rect(cornerRadius: 14))
        }
    }

    private func show(_ commit: GitRepository.Commit) {
        lines = []
        opened = commit
        Task {
            do { lines = try await repository.changes(of: commit.id) } catch { failure = error.localizedDescription }
        }
    }

    private func commitView(_ commit: GitRepository.Commit) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button { opened = nil } label: {
                    Image(systemName: "chevron.backward").frame(width: 36, height: 44).contentShape(.rect)
                }
                .accessibilityLabel("Back to History")
                VStack(alignment: .leading, spacing: 2) {
                    Text(commit.message).font(.subheadline.weight(.semibold)).lineLimit(3).textSelection(.enabled)
                    Text("\(commit.author) · \(commit.date.formatted(date: .abbreviated, time: .shortened)) · \(commit.id.prefix(7))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            diffLines
        }
    }

    private func commitBar(_ summary: GitRepository.Summary) -> some View {
        let chosen = summary.changes.filter { !excluded.contains($0.path) }
        return HStack(spacing: 10) {
            TextField("Commit message", text: $message)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
            Button("Commit \(chosen.count)") { commit(summary) }
            .buttonStyle(FlatProminentButtonStyle())
            .disabled(chosen.isEmpty || message.trimmingCharacters(in: .whitespaces).isEmpty || activity != nil)
        }
    }

    private func commit(_ summary: GitRepository.Summary) {
        let author = GitIdentity.name(typed: name)
        guard !author.isEmpty else {
            showsIdentity = true
            return
        }
        let chosen = summary.changes.filter { !excluded.contains($0.path) }
        let text = message
        run("Committing…") {
            try await repository.commit(chosen, message: text, name: author, email: GitIdentity.address(for: author))
            await MainActor.run { message = "" }
        }
    }

    private func load() async {
        do {
            summary = try await repository.summary()
            history = summary == nil ? [] : try await repository.history()
        } catch {
            failure = error.localizedDescription
        }
        isLoaded = true
    }

    private func run(_ label: String, _ action: @escaping @Sendable () async throws -> Void) {
        guard activity == nil else { return }
        activity = label
        Task {
            var thrown: (any Error)?
            do {
                try await action()
            } catch {
                thrown = error
            }
            // Another branch has another past.
            opened = nil
            await load()
            activity = nil
            if let thrown { await report(thrown) }
        }
    }
}

extension GitView {
    /// GitHub has its own sign-in, with a code, so it is never asked for a token by hand.
    fileprivate func report(_ error: any Error) async {
        let needsSignIn = (error as? GitRepository.Failure)?.needsSignIn == true
        let isGitHub = host == GitHub.host
        if needsSignIn, isGitHub, await GitHub.shared.checkSignIn() {
            // The sign-in is good, so it is this repository that is closed to it.
            failure = "GitHub didn’t allow this. Check that your account can change this repository."
        } else if (isGitHub && needsSignIn) || (error is GitHub.Failure && GitHub.shared.user == nil) {
            presentingDialog { showsGitHubSignIn = true }
        } else if needsSignIn, host != nil {
            showsSignIn = true
        } else {
            failure = error.localizedDescription
        }
    }
}

/// The repository as a pop-up over the editor.
struct GitDialog: View {
    let folder: URL

    var body: some View {
        WithPerceptionTracking {
            // Diffs are worth the extra room an iPad has.
            DialogCard(title: "Source Control", isLarge: UIDevice.current.isActualPad) { GitView(folder: folder) }
        }
    }
}

/// Access tokens for Git servers, one per host, in the keychain.
enum GitCredentials {
    private static func query(_ host: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.edualexxis.EXCode.git",
         kSecAttrAccount as String: host]
    }

    static func load(for host: String) -> GitRepository.Credential? {
        var request = query(host)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data
        else { return nil }
        return try? JSONDecoder().decode(GitRepository.Credential.self, from: data)
    }

    static func save(_ credential: GitRepository.Credential, for host: String) {
        SecItemDelete(query(host) as CFDictionary)
        guard !credential.token.isEmpty, let data = try? JSONEncoder().encode(credential) else { return }
        var item = query(host)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
