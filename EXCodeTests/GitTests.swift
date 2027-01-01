import XCTest
@testable import EXCode

final class GitTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = .temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, _ name: String, in folder: URL) throws {
        try Data(text.utf8).write(to: folder.appending(path: name))
    }

    private func commit(_ repository: GitRepository, _ message: String) async throws {
        let summary = try await repository.summary()
        try await repository.commit(try XCTUnwrap(summary).changes, message: message, name: "Test", email: "test@example.com")
    }

    /// A bare repository standing in for the server.
    private func server() throws -> URL {
        let url = root.appending(path: "server.git", directoryHint: .isDirectory)
        for path in ["objects/pack", "objects/info", "refs/heads", "refs/tags"] {
            try FileManager.default.createDirectory(at: url.appending(path: path), withIntermediateDirectories: true)
        }
        try write("ref: refs/heads/main\n", "HEAD", in: url)
        try write("[core]\n\trepositoryformatversion = 0\n\tbare = true\n", "config", in: url)
        return url
    }

    private func copy(_ name: String, of server: URL) async throws -> GitRepository {
        let repository = GitRepository(folder: root.appending(path: name, directoryHint: .isDirectory))
        try await repository.initialize()
        let config = repository.folder.appending(path: ".git/config")
        let remote = "[remote \"origin\"]\n\turl = \(server.path)\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n"
        try Data((try String(contentsOf: config, encoding: .utf8) + remote).utf8).write(to: config)
        return repository
    }

    func testNotARepository() async throws {
        let summary = try await GitRepository(folder: root).summary()
        XCTAssertNil(summary)
    }

    func testCommitsOnlyTheChosenFilesAndSwitchesBranches() async throws {
        let repository = GitRepository(folder: root)
        try await repository.initialize()
        try write("a", "a.txt", in: root)
        try write("b", "b.txt", in: root)
        var summary = try await repository.summary()
        XCTAssertEqual(summary?.branch, "main")
        XCTAssertEqual(summary?.changes.map(\.kind), [.added, .added])

        let chosen = try XCTUnwrap(summary).changes.filter { $0.path == "a.txt" }
        try await repository.commit(chosen, message: "First", name: "Test", email: "test@example.com")
        summary = try await repository.summary()
        XCTAssertEqual(summary?.changes.map(\.path), ["b.txt"])
        XCTAssertEqual(summary?.lastCommit, "First")

        try await repository.createBranch("other")
        try write("changed", "a.txt", in: root)
        try await commit(repository, "Second")
        try await repository.switchBranch(to: "main", fromServer: false)
        XCTAssertEqual(try String(contentsOf: root.appending(path: "a.txt"), encoding: .utf8), "a")

        try FileManager.default.removeItem(at: root.appending(path: "a.txt"))
        summary = try await repository.summary()
        XCTAssertEqual(summary?.changes.map(\.kind), [.deleted])
        try await commit(repository, "Third")
        summary = try await repository.summary()
        XCTAssertEqual(summary?.changes, [])
        XCTAssertEqual(summary?.local, ["main", "other"])
    }

    func testPushesAndPulls() async throws {
        let server = try server()
        let first = try await copy("first", of: server)
        try write("one", "file.txt", in: first.folder)
        try await commit(first, "One")
        try await first.push(nil)

        let second = try await copy("second", of: server)
        try await second.fetch(nil)
        var summary = try await second.summary()
        XCTAssertEqual(summary?.remote, ["origin/main"])
        try await second.switchBranch(to: "origin/main", fromServer: true)

        try write("two", "file.txt", in: first.folder)
        try await commit(first, "Two")
        summary = try await first.summary()
        XCTAssertEqual(summary?.ahead, 1)
        try await first.push(nil)

        try await second.fetch(nil)
        summary = try await second.summary()
        XCTAssertEqual(summary?.behind, 1)
        try await second.pull(nil)
        XCTAssertEqual(try String(contentsOf: second.folder.appending(path: "file.txt"), encoding: .utf8), "two")
        summary = try await second.summary()
        XCTAssertEqual(summary?.changes, [])

        // Both sides move on: nothing is merged or overwritten.
        try write("theirs", "file.txt", in: first.folder)
        try await commit(first, "Theirs")
        try await first.push(nil)
        try write("mine", "file.txt", in: second.folder)
        try await commit(second, "Mine")
        do {
            try await second.pull(nil)
            XCTFail("Pulled over local commits")
        } catch {}
        do {
            try await second.push(nil)
            XCTFail("Pushed over the server's commits")
        } catch {}
    }

    func testShowsAndDiscardsChanges() async throws {
        let repository = GitRepository(folder: root)
        try await repository.initialize()
        try write("one\ntwo\n", "a.txt", in: root)
        try await commit(repository, "First")
        try write("one\nchanged\n", "a.txt", in: root)
        try write("new\n", "b.txt", in: root)

        let lines = try await repository.diff(of: "a.txt")
        XCTAssertEqual(lines.filter { $0.origin == "-" }.map(\.text), ["two"])
        XCTAssertEqual(lines.filter { $0.origin == "+" }.map(\.text), ["changed"])
        let added = try await repository.diff(of: "b.txt")
        XCTAssertEqual(added.filter { $0.origin == "+" }.map(\.text), ["new"])

        try await repository.discard("a.txt")
        try await repository.discard("b.txt")
        XCTAssertEqual(try String(contentsOf: root.appending(path: "a.txt"), encoding: .utf8), "one\ntwo\n")
        let summary = try await repository.summary()
        XCTAssertEqual(summary?.changes, [])
    }

    func testListsPastCommitsAndWhatTheyChanged() async throws {
        let repository = GitRepository(folder: root)
        try await repository.initialize()
        var history = try await repository.history()
        XCTAssertEqual(history, [])

        try write("one\n", "a.txt", in: root)
        try await commit(repository, "First")
        try write("two\n", "a.txt", in: root)
        try await commit(repository, "Second")

        history = try await repository.history()
        XCTAssertEqual(history.map(\.title), ["Second", "First"])
        XCTAssertEqual(history.first?.author, "Test")
        let second = try await repository.changes(of: history[0].id)
        XCTAssertEqual(second.filter { $0.origin == "F" }.map(\.text), ["a.txt"])
        XCTAssertEqual(second.filter { $0.origin == "+" }.map(\.text), ["two"])
        XCTAssertEqual(second.filter { $0.origin == "-" }.map(\.text), ["one"])
        let first = try await repository.changes(of: history[1].id)
        XCTAssertEqual(first.filter { $0.origin == "+" }.map(\.text), ["one"])
    }

    func testAMissingFinalNewlineIsNotAChange() async throws {
        let repository = GitRepository(folder: root)
        try await repository.initialize()
        try write("one\n}", "a.txt", in: root)
        try await commit(repository, "First")
        try write("one\n}\ntwo", "a.txt", in: root)

        let lines = try await repository.diff(of: "a.txt")
        XCTAssertEqual(lines.filter { $0.origin != "H" }.map { "\($0.origin)\($0.text)" }, [" one", " }", "+two"])
    }
}
