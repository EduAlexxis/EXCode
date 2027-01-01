import Foundation
import libgit2

/// What the editor needs from Git, over libgit2. Each call opens the repository anew.
nonisolated struct GitRepository: Sendable {
    struct Failure: LocalizedError {
        let errorDescription: String?
        var needsSignIn = false
    }

    struct Change: Identifiable, Hashable, Sendable {
        enum Kind: String, Sendable {
            case added = "A", modified = "M", deleted = "D", renamed = "R", conflicted = "!"
        }
        let path: String
        let kind: Kind
        var id: String { path }
    }

    struct Summary: Sendable {
        var branch: String
        var changes: [Change]
        var local: [String]
        /// Branches only the server has.
        var remote: [String]
        var remoteURL: String?
        /// Commits waiting to be pushed and pulled, as of the last fetch.
        var ahead = 0
        var behind = 0
        var lastCommit: String?
    }

    struct DiffLine: Sendable {
        /// "+", "-", " " for context, "H" for where a block starts, "F" for the file that follows.
        let origin: Character
        let text: String
    }

    struct Commit: Identifiable, Hashable, Sendable {
        let id: String
        let message: String
        let author: String
        let date: Date
        var title: String { String(message.prefix { $0 != "\n" }) }
    }

    struct Credential: Codable, Sendable {
        var user: String
        var token: String
    }

    let folder: URL

    // MARK: Reading

    /// Nil when the folder isn't in a repository.
    @concurrent
    func summary() async throws -> Summary? {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }
        var repo: OpaquePointer?
        guard git_repository_open_ext(&repo, folder.path, 0, nil) == 0, let repo else { return nil }
        defer { git_repository_free(repo) }

        var summary = Summary(branch: "main", changes: [], local: [], remote: [])
        summary.changes = try changes(in: repo)

        var head: OpaquePointer?
        if git_repository_head(&head, repo) == 0, let head {
            defer { git_reference_free(head) }
            if git_reference_is_branch(head) == 1 {
                summary.branch = String(cString: git_reference_shorthand(head))
            } else if let oid = git_reference_target(head) {
                summary.branch = String(Self.text(oid).prefix(7))
            }
            var upstream: OpaquePointer?
            if git_branch_upstream(&upstream, head) == 0, let upstream {
                defer { git_reference_free(upstream) }
                var ahead = 0, behind = 0
                if let mine = git_reference_target(head), let theirs = git_reference_target(upstream),
                   git_graph_ahead_behind(&ahead, &behind, repo, mine, theirs) == 0 {
                    summary.ahead = ahead
                    summary.behind = behind
                }
            }
            var commit: OpaquePointer?
            if let oid = git_reference_target(head), git_commit_lookup(&commit, repo, oid) == 0, let commit {
                defer { git_commit_free(commit) }
                summary.lastCommit = git_commit_summary(commit).map { String(cString: $0) }
            }
        } else {
            // Before the first commit HEAD still names the branch to be.
            let text = try? String(contentsOf: URL(filePath: String(cString: git_repository_path(repo))).appending(path: "HEAD"), encoding: .utf8)
            summary.branch = text?.split(separator: "/").last.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? "main"
        }

        var iterator: OpaquePointer?
        if git_branch_iterator_new(&iterator, repo, GIT_BRANCH_ALL) == 0, let iterator {
            defer { git_branch_iterator_free(iterator) }
            var reference: OpaquePointer?
            var type = GIT_BRANCH_LOCAL
            var remotes: [String] = []
            while git_branch_next(&reference, &type, iterator) == 0, let found = reference {
                defer { git_reference_free(found) }
                var name: UnsafePointer<CChar>?
                guard git_branch_name(&name, found) == 0, let name else { continue }
                let branch = String(cString: name)
                if type == GIT_BRANCH_LOCAL { summary.local.append(branch) }
                else if !branch.hasSuffix("/HEAD") { remotes.append(branch) }
            }
            summary.remote = remotes.filter { !summary.local.contains(Self.local($0)) }.sorted()
            summary.local.sort()
        }

        var remote: OpaquePointer?
        if git_remote_lookup(&remote, repo, "origin") == 0, let remote {
            defer { git_remote_free(remote) }
            summary.remoteURL = git_remote_url(remote).map { String(cString: $0) }
        }
        return summary
    }

    private func changes(in repo: OpaquePointer) throws -> [Change] {
        var options = git_status_options()
        git_status_options_init(&options, UInt32(GIT_STATUS_OPTIONS_VERSION))
        options.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.rawValue
        var list: OpaquePointer?
        try Self.check(git_status_list_new(&list, repo, &options))
        defer { git_status_list_free(list) }
        var changes: [Change] = []
        for index in 0..<git_status_list_entrycount(list) {
            guard let entry = git_status_byindex(list, index)?.pointee else { continue }
            let status = entry.status.rawValue
            guard let delta = entry.index_to_workdir ?? entry.head_to_index,
                  let path = delta.pointee.new_file.path else { continue }
            func has(_ flags: git_status_t...) -> Bool { flags.contains { status & $0.rawValue != 0 } }
            let kind: Change.Kind =
                has(GIT_STATUS_CONFLICTED) ? .conflicted
                : has(GIT_STATUS_INDEX_NEW, GIT_STATUS_WT_NEW) ? .added
                : has(GIT_STATUS_INDEX_DELETED, GIT_STATUS_WT_DELETED) ? .deleted
                : has(GIT_STATUS_INDEX_RENAMED, GIT_STATUS_WT_RENAMED) ? .renamed
                : .modified
            changes.append(Change(path: String(cString: path), kind: kind))
        }
        return changes
    }

    /// How a file differs from the last commit.
    @concurrent
    func diff(of path: String) async throws -> [DiffLine] {
        var lines: [DiffLine] = []
        try withRepository { repo in
            var head: OpaquePointer?
            defer { git_object_free(head) }
            // There is no tree before the first commit.
            _ = git_revparse_single(&head, repo, "HEAD^{tree}")
            var options = git_diff_options()
            git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION))
            options.flags = GIT_DIFF_INCLUDE_UNTRACKED.rawValue | GIT_DIFF_RECURSE_UNTRACKED_DIRS.rawValue
                | GIT_DIFF_SHOW_UNTRACKED_CONTENT.rawValue | GIT_DIFF_DISABLE_PATHSPEC_MATCH.rawValue
            try Self.withPaths([path]) { paths in
                options.pathspec = paths
                var diff: OpaquePointer?
                try Self.check(git_diff_tree_to_workdir_with_index(&diff, repo, head, &options))
                defer { git_diff_free(diff) }
                lines = try Self.lines(of: diff, namingFiles: false)
            }
        }
        return lines
    }

    /// The commits that led to where the branch is, newest first.
    @concurrent
    func history(limit: Int = 300) async throws -> [Commit] {
        var commits: [Commit] = []
        try withRepository { repo in
            var walker: OpaquePointer?
            try Self.check(git_revwalk_new(&walker, repo))
            defer { git_revwalk_free(walker) }
            git_revwalk_sorting(walker, GIT_SORT_TOPOLOGICAL.rawValue | GIT_SORT_TIME.rawValue)
            // Nothing to walk before the first commit.
            guard git_revwalk_push_head(walker) == 0 else { return }
            var oid = git_oid()
            while commits.count < limit, git_revwalk_next(&oid, walker) == 0 {
                var commit: OpaquePointer?
                try Self.check(git_commit_lookup(&commit, repo, &oid))
                defer { git_commit_free(commit) }
                commits.append(Commit(
                    id: Self.text(&oid),
                    message: git_commit_message(commit).map { String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "",
                    author: git_commit_author(commit).map { String(cString: $0.pointee.name) } ?? "",
                    date: Date(timeIntervalSince1970: TimeInterval(git_commit_time(commit)))
                ))
            }
        }
        return commits
    }

    /// What a commit changed, compared with the one before it.
    @concurrent
    func changes(of commitID: String) async throws -> [DiffLine] {
        var lines: [DiffLine] = []
        try withRepository { repo in
            var oid = git_oid()
            try Self.check(git_oid_fromstr(&oid, commitID))
            var commit: OpaquePointer?
            try Self.check(git_commit_lookup(&commit, repo, &oid))
            defer { git_commit_free(commit) }
            var tree: OpaquePointer?
            try Self.check(git_commit_tree(&tree, commit))
            defer { git_tree_free(tree) }
            var before: OpaquePointer?
            defer { git_tree_free(before) }
            var parent: OpaquePointer?
            defer { git_commit_free(parent) }
            if git_commit_parent(&parent, commit, 0) == 0 {
                try Self.check(git_commit_tree(&before, parent))
            }
            var diff: OpaquePointer?
            try Self.check(git_diff_tree_to_tree(&diff, repo, before, tree, nil))
            defer { git_diff_free(diff) }
            lines = try Self.lines(of: diff, namingFiles: true)
        }
        return lines
    }

    /// A diff as lines of text, each file's optionally headed by its path.
    private static func lines(of diff: OpaquePointer?, namingFiles: Bool) throws -> [DiffLine] {
        final class Collector {
            var found: [DiffLine] = []
            var namingFiles = false
        }
        let collector = Collector()
        collector.namingFiles = namingFiles
        try check(git_diff_print(diff, GIT_DIFF_FORMAT_PATCH, { delta, _, line, payload in
            let collector = Unmanaged<Collector>.fromOpaque(payload!).takeUnretainedValue()
            guard let line = line?.pointee, collector.found.count < 3000 else { return 0 }
            let origin = Character(UnicodeScalar(UInt8(bitPattern: line.origin)))
            if origin == "F" {
                if collector.namingFiles, let path = delta?.pointee.new_file.path {
                    collector.found.append(DiffLine(origin: "F", text: String(cString: path)))
                }
                return 0
            }
            guard let content = line.content else { return 0 }
            let data = Data(bytes: content, count: line.content_len)
            collector.found.append(DiffLine(origin: origin, text: String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .newlines)))
            return 0
        }, Unmanaged.passUnretained(collector).toOpaque()))
        return tidied(collector.found)
    }

    /// Without Git's "No newline at end of file" notes, and the lines it then lists as both removed and added.
    private static func tidied(_ lines: [DiffLine]) -> [DiffLine] {
        var result: [DiffLine] = []
        for line in lines where !"<>=".contains(line.origin) {
            if line.origin == "+", let last = result.last, last.origin == "-", last.text == line.text {
                result[result.count - 1] = DiffLine(origin: " ", text: line.text)
            } else {
                result.append(line)
            }
        }
        return result
    }

    // MARK: Changing

    /// Puts a file back as the last commit has it; a file that commit doesn't have is deleted.
    @concurrent
    func discard(_ path: String) async throws {
        try withRepository { repo in
            var tree: OpaquePointer?
            defer { git_object_free(tree) }
            var entry: OpaquePointer?
            defer { git_tree_entry_free(entry) }
            if git_revparse_single(&tree, repo, "HEAD^{tree}") == 0, git_tree_entry_bypath(&entry, tree, path) == 0 {
                var options = git_checkout_options()
                git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
                options.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue | GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH.rawValue
                try Self.withPaths([path]) { paths in
                    options.paths = paths
                    try Self.check(git_checkout_head(repo, &options))
                }
            } else {
                let root = URL(filePath: String(cString: git_repository_workdir(repo)))
                try FileManager.default.removeItem(at: root.appending(path: path))
                var index: OpaquePointer?
                try Self.check(git_repository_index(&index, repo))
                defer { git_index_free(index) }
                git_index_remove_bypath(index, path)
                try Self.check(git_index_write(index))
            }
        }
    }

    @concurrent
    func initialize() async throws {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }
        var options = git_repository_init_options()
        git_repository_init_options_init(&options, UInt32(GIT_REPOSITORY_INIT_OPTIONS_VERSION))
        options.flags = GIT_REPOSITORY_INIT_MKPATH.rawValue
        // libgit2 would otherwise call the first branch "master".
        var repo: OpaquePointer?
        let result = "main".withCString { branch in
            options.initial_head = branch
            return git_repository_init_ext(&repo, folder.path, &options)
        }
        try Self.check(result)
        git_repository_free(repo)
    }

    /// What a project keeps to itself: clutter, built things, and files that hold keys.
    static let ignored = """
        .DS_Store
        xcuserdata/
        DerivedData/
        build/
        .build/
        *.ipa
        .env
        *.p12
        *.p8
        *.mobileprovision

        """

    /// Gets a folder ready to be sent to a server: a repository with at least one commit. One that has commits is left
    /// as it is. A `.gitignore` the project already has is left alone too.
    @concurrent
    func prepareForPublishing(name: String, email: String) async throws {
        if try await summary() == nil { try await initialize() }
        guard try await summary()?.lastCommit == nil else { return }
        let ignoreFile = folder.appending(path: ".gitignore")
        if !FileManager.default.fileExists(atPath: ignoreFile.path) {
            try Data(Self.ignored.utf8).write(to: ignoreFile)
        }
        let changes = try await summary()?.changes ?? []
        guard !changes.isEmpty else { throw Failure(errorDescription: "There are no files to upload yet.") }
        try await commit(changes, message: "Initial commit", name: name, email: email)
    }

    /// Commits exactly the given files, whatever had been staged before.
    @concurrent
    func commit(_ changes: [Change], message: String, name: String, email: String) async throws {
        try withRepository { repo in
            var index: OpaquePointer?
            try Self.check(git_repository_index(&index, repo))
            defer { git_index_free(index) }

            var parent: OpaquePointer?
            var head = git_oid()
            if git_reference_name_to_id(&head, repo, "HEAD") == 0 {
                try Self.check(git_commit_lookup(&parent, repo, &head))
                var tree: OpaquePointer?
                try Self.check(git_commit_tree(&tree, parent))
                defer { git_tree_free(tree) }
                try Self.check(git_index_read_tree(index, tree))
            } else {
                try Self.check(git_index_clear(index))
            }
            defer { git_commit_free(parent) }

            let root = URL(filePath: String(cString: git_repository_workdir(repo)))
            for change in changes {
                if (try? FileManager.default.attributesOfItem(atPath: root.appending(path: change.path).path)) != nil {
                    try Self.check(git_index_add_bypath(index, change.path))
                } else {
                    try Self.check(git_index_remove_bypath(index, change.path))
                }
            }
            try Self.check(git_index_write(index))
            var treeID = git_oid()
            try Self.check(git_index_write_tree(&treeID, index))
            var tree: OpaquePointer?
            try Self.check(git_tree_lookup(&tree, repo, &treeID))
            defer { git_tree_free(tree) }

            var signature: UnsafeMutablePointer<git_signature>?
            try Self.check(git_signature_now(&signature, name, email))
            defer { git_signature_free(signature) }

            var commit = git_oid()
            var parents: [OpaquePointer?] = parent.map { [$0] } ?? []
            let count = parents.count
            try parents.withUnsafeMutableBufferPointer { buffer in
                try Self.check(git_commit_create(&commit, repo, "HEAD", signature, signature, "UTF-8",
                                                 message, tree, count, buffer.baseAddress))
            }
        }
    }

    /// Switches to a local branch, or makes one that follows a server's.
    @concurrent
    func switchBranch(to branch: String, fromServer: Bool) async throws {
        try withRepository { repo in
            let name = fromServer ? Self.local(branch) : branch
            if fromServer {
                var object: OpaquePointer?
                try Self.check(git_revparse_single(&object, repo, "refs/remotes/\(branch)"))
                defer { git_object_free(object) }
                var reference: OpaquePointer?
                try Self.check(git_branch_create(&reference, repo, name, object, 0))
                defer { git_reference_free(reference) }
                try Self.check(git_branch_set_upstream(reference, branch))
            }
            try Self.checkout("refs/heads/\(name)", in: repo)
            try Self.check(git_repository_set_head(repo, "refs/heads/\(name)"))
        }
    }

    /// Starts a branch where HEAD is and switches to it; uncommitted changes come along.
    @concurrent
    func createBranch(_ name: String) async throws {
        try withRepository { repo in
            var object: OpaquePointer?
            try Self.check(git_revparse_single(&object, repo, "HEAD"))
            defer { git_object_free(object) }
            var reference: OpaquePointer?
            try Self.check(git_branch_create(&reference, repo, name, object, 0))
            git_reference_free(reference)
            try Self.check(git_repository_set_head(repo, "refs/heads/\(name)"))
        }
    }

    // MARK: Server

    /// Makes `folder` a copy of a repository that wants a sign-in.
    @concurrent
    func clone(from url: URL, credential: Credential) async throws {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }
        let session = Session(credential)
        var options = git_clone_options()
        git_clone_options_init(&options, UInt32(GIT_CLONE_OPTIONS_VERSION))
        session.install(&options.fetch_opts.callbacks)
        var repo: OpaquePointer?
        let result = withExtendedLifetime(session) { git_clone(&repo, url.absoluteString, folder.path, &options) }
        try Self.check(result, session)
        git_repository_free(repo)
    }

    @concurrent
    func addRemote(_ url: URL) async throws {
        try withRepository { repo in
            var remote: OpaquePointer?
            try Self.check(git_remote_create(&remote, repo, "origin", url.absoluteString))
            git_remote_free(remote)
        }
    }

    @concurrent
    func fetch(_ credential: Credential?) async throws {
        try withRepository { try Self.fetch($0, credential) }
    }

    /// Only moves forward: merging two lines of work isn't supported.
    @concurrent
    func pull(_ credential: Credential?) async throws {
        try withRepository { repo in
            try Self.fetch(repo, credential)
            var head: OpaquePointer?
            try Self.check(git_repository_head(&head, repo))
            defer { git_reference_free(head) }
            var upstream: OpaquePointer?
            guard git_branch_upstream(&upstream, head) == 0, let upstream else {
                throw Failure(errorDescription: "This branch doesn’t follow one on the server yet. Push it first.")
            }
            defer { git_reference_free(upstream) }
            guard let mine = git_reference_target(head), let theirs = git_reference_target(upstream) else { return }
            var ahead = 0, behind = 0
            try Self.check(git_graph_ahead_behind(&ahead, &behind, repo, mine, theirs))
            if behind == 0 { return }
            guard ahead == 0 else {
                throw Failure(errorDescription: "You and the server both have new commits. EXCode can’t merge them yet.")
            }
            var oid = theirs.pointee
            var commit: OpaquePointer?
            try Self.check(git_commit_lookup(&commit, repo, &oid))
            defer { git_commit_free(commit) }
            var options = git_checkout_options()
            git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
            options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
            try Self.check(git_checkout_tree(repo, commit, &options))
            var moved: OpaquePointer?
            try Self.check(git_reference_set_target(&moved, head, &oid, "pull: fast-forward"))
            git_reference_free(moved)
        }
    }

    @concurrent
    func push(_ credential: Credential?) async throws {
        try withRepository { repo in
            var head: OpaquePointer?
            try Self.check(git_repository_head(&head, repo))
            defer { git_reference_free(head) }
            let branch = String(cString: git_reference_shorthand(head))
            var remote: OpaquePointer?
            guard git_remote_lookup(&remote, repo, "origin") == 0, let remote else {
                throw Failure(errorDescription: "This repository has no server to push to.")
            }
            defer { git_remote_free(remote) }

            let session = Session(credential)
            var options = git_push_options()
            git_push_options_init(&options, UInt32(GIT_PUSH_OPTIONS_VERSION))
            session.install(&options.callbacks)
            var specification: UnsafeMutablePointer<CChar>? = strdup("refs/heads/\(branch):refs/heads/\(branch)")
            defer { free(specification) }
            let result = withUnsafeMutablePointer(to: &specification) { pointer in
                var list = git_strarray(strings: pointer, count: 1)
                return withExtendedLifetime(session) { git_remote_push(remote, &list, &options) }
            }
            try Self.check(result, session)
            if let rejection = session.rejection {
                throw Failure(errorDescription: "The server refused the push: \(rejection)")
            }
            var upstream: OpaquePointer?
            if git_branch_upstream(&upstream, head) == 0 { git_reference_free(upstream) }
            else { git_branch_set_upstream(head, "origin/\(branch)") }
        }
    }

    // MARK: Helpers

    /// The server of an address that a saved token may be sent to, which has to be an encrypted one.
    static func secureHost(of address: String) -> String? {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https" else { return nil }
        return url.host()
    }

    /// What the callbacks of one conversation with a server share.
    private final class Session {
        let credential: Credential?
        var attempts = 0
        var rejection: String?

        init(_ credential: Credential?) { self.credential = credential }

        func install(_ callbacks: inout git_remote_callbacks) {
            callbacks.payload = Unmanaged.passUnretained(self).toOpaque()
            callbacks.credentials = { output, url, _, _, payload in
                let session = Unmanaged<Session>.fromOpaque(payload!).takeUnretainedValue()
                session.attempts += 1
                // A refused token would otherwise be offered for ever.
                guard session.attempts == 1, let credential = session.credential,
                      // The address asked for may not be the one shown: a repository's settings can send a push
                      // or a redirect elsewhere.
                      let url, let host = GitRepository.secureHost(of: String(cString: url)),
                      GitCredentials.load(for: host)?.token == credential.token
                else { return GIT_EAUTH.rawValue }
                return git_credential_userpass_plaintext_new(output, credential.user, credential.token)
            }
            callbacks.push_update_reference = { _, status, payload in
                if let status {
                    Unmanaged<Session>.fromOpaque(payload!).takeUnretainedValue().rejection = String(cString: status)
                }
                return 0
            }
        }
    }

    private static func fetch(_ repo: OpaquePointer, _ credential: Credential?) throws {
        var remote: OpaquePointer?
        guard git_remote_lookup(&remote, repo, "origin") == 0, let remote else {
            throw Failure(errorDescription: "This repository has no server to fetch from.")
        }
        defer { git_remote_free(remote) }
        let session = Session(credential)
        var options = git_fetch_options()
        git_fetch_options_init(&options, UInt32(GIT_FETCH_OPTIONS_VERSION))
        session.install(&options.callbacks)
        try withExtendedLifetime(session) { try check(git_remote_fetch(remote, nil, &options, nil), session) }
    }

    private static func checkout(_ reference: String, in repo: OpaquePointer) throws {
        var object: OpaquePointer?
        try check(git_revparse_single(&object, repo, reference))
        defer { git_object_free(object) }
        var options = git_checkout_options()
        git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        try check(git_checkout_tree(repo, object, &options))
    }

    private static func withPaths(_ paths: [String], _ body: (git_strarray) throws -> Void) throws {
        var pointers: [UnsafeMutablePointer<CChar>?] = paths.map { strdup($0) }
        defer { pointers.forEach { free($0) } }
        try pointers.withUnsafeMutableBufferPointer { buffer in
            try body(git_strarray(strings: buffer.baseAddress, count: buffer.count))
        }
    }

    private func withRepository(_ body: (OpaquePointer) throws -> Void) throws {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }
        var repo: OpaquePointer?
        try Self.check(git_repository_open_ext(&repo, folder.path, 0, nil))
        defer { git_repository_free(repo) }
        try body(repo!)
    }

    private static func check(_ result: Int32, _ session: Session? = nil) throws {
        guard result < 0 else { return }
        let message = git_error_last().map { String(cString: $0.pointee.message) } ?? "Git failed (\(result))."
        let signIn = result == GIT_EAUTH.rawValue
            || session != nil && ["401", "403", "authentication"].contains { message.localizedCaseInsensitiveContains($0) }
        throw Failure(errorDescription: signIn ? "The server wants you to sign in." : message, needsSignIn: signIn)
    }

    private static func text(_ oid: UnsafePointer<git_oid>) -> String {
        String(cString: git_oid_tostr_s(oid))
    }

    /// "origin/feature" is "feature" here.
    private static func local(_ remoteBranch: String) -> String {
        remoteBranch.split(separator: "/").dropFirst().joined(separator: "/")
    }
}
