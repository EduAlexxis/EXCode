import XCTest
@testable import EXCode

@MainActor
final class EditorTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = .temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func app() throws -> EditorModel {
        let details = ProjectDetails(template: .app(.iOS), productName: "Demo")
        return EditorModel(projectURL: try ProjectGenerator.create(details, in: root))
    }

    func testOpensTheSourceFolderAtTheMainFile() throws {
        let model = try app()
        XCTAssertEqual(model.root?.lastPathComponent, "Demo")
        XCTAssertEqual(model.rows.map(\.name), ["Demo", "Assets.xcassets", "ContentView.swift", "DemoApp.swift"])
        XCTAssertEqual(model.active?.name, "DemoApp.swift")
    }

    func testEditsAreSaved() throws {
        let file = try XCTUnwrap(try app().active)
        file.textView?.text = "// changed\n"
        file.save()
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), "// changed\n")
        XCTAssertFalse(file.isDirty)
    }

    func testDoesNotOverwriteChangesMadeElsewhere() throws {
        let model = try app()
        let file = try XCTUnwrap(model.active)
        file.textView?.text = "mine"
        try Data("theirs".utf8).write(to: file.url)
        file.save()
        XCTAssertTrue(file.hasConflict)
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), "theirs")
        model.close(file)
        XCTAssertEqual(model.files.count, 1, "A tab with unsaved edits stays open")

        file.save(overwriting: true)
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), "mine")
    }

    func testBinaryFilesAreNeverWritten() throws {
        let url = root.appending(path: "image.bin")
        try Data([0, 1, 2, 255]).write(to: url)
        let file = EditorFile(url: url)
        XCTAssertNil(file.textView)
        file.save(overwriting: true)
        XCTAssertEqual(try Data(contentsOf: url), Data([0, 1, 2, 255]))
    }

    func testNewFilesDoNotReplaceExistingOnes() throws {
        let model = try app()
        try model.create("Model.swift", isDirectory: false)
        XCTAssertEqual(model.active?.name, "Model.swift")
        XCTAssertThrowsError(try model.create("ContentView.swift", isDirectory: false))
        XCTAssertThrowsError(try model.create("../Escape.swift", isDirectory: false))
    }

    func testHighlightingSkipsKeywordsInsideStringsAndComments() {
        let tokens = SyntaxHighlighter.tokens(in: "let a = \"var\" // struct")
        XCTAssertEqual(tokens.map(\.group), [3, 1, 0])
    }

    func testFileActionsKeepOpenTabsUpToDate() throws {
        let model = try app()
        let source = try XCTUnwrap(model.root)
        let view = source.appending(path: "ContentView.swift")
        model.open(view)

        try model.rename(view, to: "Home.swift")
        let home = source.appending(path: "Home.swift")
        XCTAssertEqual(model.active?.name, "Home.swift")
        XCTAssertFalse(FileManager.default.fileExists(atPath: view.path))
        XCTAssertThrowsError(try model.rename(home, to: "DemoApp.swift"))

        try model.duplicate(home)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appending(path: "Home copy.swift").path))

        try model.create("Screens", isDirectory: true)
        let screens = try XCTUnwrap(model.folders.first { $0.lastPathComponent == "Screens" })
        try model.move(home, into: screens)
        XCTAssertTrue(FileManager.default.fileExists(atPath: screens.appending(path: "Home.swift").path))

        try model.delete(screens)
        XCTAssertFalse(FileManager.default.fileExists(atPath: screens.path))
        XCTAssertFalse(model.files.contains { $0.name == "Home.swift" })
    }

    func testSearchesInsideFiles() async throws {
        let model = try app()
        let found = await EditorModel.matches(of: "hello, world", in: try XCTUnwrap(model.root))
        XCTAssertEqual(found.map(\.url.lastPathComponent), ["ContentView.swift"])
        XCTAssertGreaterThan(found.first?.line ?? 0, 1)
    }

    func testReadsCompilerProblems() {
        let error = Builder.shared.problem(in: "/tmp/App/View.swift:12:7: error: cannot find 'x' in scope")
        XCTAssertEqual(error?.isError, true)
        XCTAssertEqual(error?.line, 12)
        XCTAssertEqual(error?.file?.lastPathComponent, "View.swift")
        XCTAssertEqual(Builder.shared.problem(in: "/tmp/a.swift:1:1: warning: unused")?.isError, false)
        XCTAssertNil(Builder.shared.problem(in: "CompileSwift normal arm64"))
    }

    func testChangesProjectSettings() throws {
        let project = try XCTUnwrap(try app().root).deletingLastPathComponent()
        var settings = try ProjectSettings(projectURL: project)
        XCTAssertEqual(settings.values.version, "1.0")
        var values = settings.values
        values.displayName = "My \"Best\" App"
        values.bundleID = "com.example.renamed"
        values.version = "2.1"
        values.build = "7"
        try settings.save(values)
        XCTAssertEqual(try ProjectSettings(projectURL: project).values, values)
        values.bundleID = "not an id"
        XCTAssertThrowsError(try settings.save(values))
    }

    func testAddsImagesAndSetsTheIcon() throws {
        let model = try app()
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        XCTAssertEqual(try model.addAsset(picture), "Image")
        XCTAssertEqual(try model.addAsset(picture), "Image 2")

        let settings = try ProjectSettings(projectURL: try XCTUnwrap(model.root).deletingLastPathComponent())
        XCTAssertNil(settings.icon)
        try settings.setIcon(picture)
        XCTAssertEqual(settings.icon?.size, CGSize(width: 1024, height: 1024))
    }

    func testAppliesAFix() throws {
        let code = CodeTextView(text: "// é\nlet x = 1\n", highlights: false)
        let fix = Builder.Fix(title: "Use var", edits: [.init(offset: 6, length: 3, text: "var")])
        code.apply(fix, for: Builder.Problem(isError: false, message: "", fixes: [fix], checked: code.text))
        XCTAssertEqual(code.text, "// é\nvar x = 1\n")
    }

    @MainActor
    func testTogglingCommentsOverLinesAndBack() {
        let original = "func f() {\n    let a = 1\n\n    // old\n}\n"
        let view = CodeTextView(text: original, highlights: true)
        view.selectedRange = (original as NSString).range(of: "let a = 1\n\n    // old")
        view.toggleComment()
        XCTAssertEqual(view.text, "func f() {\n    // let a = 1\n\n    // // old\n}\n")
        view.toggleComment()
        XCTAssertEqual(view.text, original)
    }

    @MainActor
    func testCommentingTheCursorsLineAndFindingItsName() {
        let view = CodeTextView(text: "let é = 1\n    value()", highlights: true)
        view.selectedRange = NSRange(location: 17, length: 0)
        // Offsets are in bytes, and é takes two.
        XCTAssertEqual(view.nameOffset, 15)
        view.toggleComment()
        XCTAssertEqual(view.text, "let é = 1\n    // value()")
        XCTAssertEqual(view.selectedRange.location, 20)
    }
}

final class OneTimeCodeTests: XCTestCase {
    func testFindsTheCodeCodexPrints() {
        let output = "2. Enter this one-time code \u{1B}[90m(expires in 15 minutes)\u{1B}[0m\r\n   \u{1B}[94mWYSW-CG7SU\u{1B}[0m\r\n"
        XCTAssertEqual(MacTerminal.oneTimeCode(in: output), "WYSW-CG7SU")
    }

    func testIgnoresOtherText() {
        XCTAssertNil(MacTerminal.oneTimeCode(in: "Open https://auth.openai.com/codex/device to continue"))
        XCTAssertNil(MacTerminal.oneTimeCode(in: "Build number ABCD-1234"))
    }
}

final class SignInRelayTests: XCTestCase {
    func testReadsWhereASignInComesBack() throws {
        let link = try XCTUnwrap(URL(string: "https://auth.openai.com/oauth/authorize?redirect_uri=http%3A%2F%2F127.0.0.1%3A1455%2Fauth%2Fcallback&state=a"))
        let callback = try XCTUnwrap(SignInRelay.callback(of: link))
        XCTAssertEqual(callback.port, 1455)
        XCTAssertEqual(callback.path, "/auth/callback")
        XCTAssertNil(SignInRelay.callback(of: try XCTUnwrap(URL(string: "https://example.com/login?redirect_uri=https%3A%2F%2Fexample.com%2Fdone"))))
    }

    func testForwardsOnlyTheCallback() {
        let target = SignInRelay.target(of: "GET /auth/callback?code=1 HTTP/1.1\r\nHost: localhost\r\n", port: 1455, path: "/auth/callback")
        XCTAssertEqual(target?.absoluteString, "http://127.0.0.1:1455/auth/callback?code=1")
        XCTAssertNil(SignInRelay.target(of: "GET /favicon.ico HTTP/1.1\r\n", port: 1455, path: "/auth/callback"))
        XCTAssertNil(SignInRelay.target(of: "POST /auth/callback HTTP/1.1\r\n", port: 1455, path: "/auth/callback"))
    }
}

@MainActor
final class GitIdentityTests: XCTestCase {
    func testCommitsAreSignedWithTheGitHubAccountsAddress() {
        let account = GitHub.User(id: 42, login: "octo", name: nil, avatar_url: nil)
        XCTAssertEqual(GitIdentity.address(for: "Octo Cat", account: account), "42+octo@users.noreply.github.com")
        XCTAssertEqual(GitIdentity.address(for: "Octo Cat", account: nil), "octocat@localhost")
    }
}

@MainActor
final class SettingsSearchTests: XCTestCase {
    func testFindsASettingByAnyOfItsWords() {
        XCTAssertEqual(SettingsEntry.matching("breakpoint").map(\.title), ["Advanced Debugger"])
        XCTAssertEqual(SettingsEntry.matching("dark").first?.category, .appearance)
        XCTAssertTrue(SettingsEntry.matching("").isEmpty)
        XCTAssertTrue(SettingsEntry.matching("zebra").isEmpty)
    }
}

@MainActor
final class CommitNameTests: XCTestCase {
    func testTakesTheGitHubNameUnlessOneWasTyped() {
        let account = GitHub.User(id: 1, login: "octo", name: nil, avatar_url: nil)
        XCTAssertEqual(GitIdentity.name(typed: " Ann ", account: account), "Ann")
        XCTAssertEqual(GitIdentity.name(typed: "", account: account), "octo")
        XCTAssertEqual(GitIdentity.name(typed: "", account: nil), "")
    }
}

@MainActor
final class TypingTests: XCTestCase {
    func testClosesAPairAndStepsOverIt() {
        let view = CodeTextView(text: "", highlights: true)
        XCTAssertTrue(view.typePair("(", at: NSRange(location: 0, length: 0)))
        XCTAssertEqual(view.text, "()")
        XCTAssertEqual(view.selectedRange.location, 1)
        XCTAssertTrue(view.typePair(")", at: view.selectedRange))
        XCTAssertEqual(view.text, "()")
        XCTAssertEqual(view.selectedRange.location, 2)
    }

    func testTrimsTheEndsOfLines() {
        let view = CodeTextView(text: "let a = 1   \n\t\nlet b  \n", highlights: true)
        view.trimTrailingSpace()
        XCTAssertEqual(view.text, "let a = 1\n\nlet b\n")
    }
}

final class XcodeGuideTests: XCTestCase {
    @MainActor func testGuideNamesEveryBuildCommand() {
        let script = XcodeGuide.script(for: ".claude/CLAUDE.md")
        for command in BuildCommands.actions.keys { XCTAssertTrue(script.contains("`\(command)`"), command) }
    }
}

final class PublishTests: XCTestCase {
    func testFirstUploadLeavesKeysBehind() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for file in ["App.swift", ".env", "signing.p12"] { try Data("x".utf8).write(to: folder.appending(path: file)) }

        let repository = GitRepository(folder: folder)
        try await repository.prepareForPublishing(name: "Test", email: "test@localhost")
        let summary = try await repository.summary()
        XCTAssertEqual(summary?.lastCommit, "Initial commit")
        XCTAssertEqual(summary?.changes.count, 0)
        let history = try await repository.history()
        let added = try await repository.changes(of: history[0].id).map { "\($0)" }.joined()
        XCTAssertTrue(added.contains("App.swift"))
        XCTAssertFalse(added.contains("signing.p12"))
    }
}

final class LinkedRepositoryTests: XCTestCase {
    func testMatchesTheExactRepository() {
        let config = "[remote \"origin\"]\n\turl = https://github.com/Someone/App.git\n"
        XCTAssertTrue(GitHubRepositoriesView.links(config, to: "someone/app"))
        XCTAssertFalse(GitHubRepositoriesView.links(config, to: "someone/ap"))
        XCTAssertFalse(GitHubRepositoriesView.links(config, to: "other/app"))
    }
}

final class TokenDestinationTests: XCTestCase {
    func testTokensOnlyGoToEncryptedAddresses() {
        XCTAssertEqual(GitRepository.secureHost(of: "https://github.com/a/b.git"), "github.com")
        XCTAssertEqual(GitRepository.secureHost(of: "https://github.com@example.com/a/b.git"), "example.com")
        XCTAssertNil(GitRepository.secureHost(of: "http://github.com/a/b.git"))
        XCTAssertNil(GitRepository.secureHost(of: "git@github.com:a/b.git"))
    }
}

@MainActor
final class CodeKeyboardTests: XCTestCase {
    func testKeysTypeShiftAndDelete() {
        let textView = CodeTextView(text: "", highlights: false)
        let keyboard = CodeKeyboard(textView: textView)
        keyboard.press(.shift)
        keyboard.press(.character("a", shifted: "A"))
        keyboard.press(.character("1", shifted: "!"))
        keyboard.press(.pair("()"))
        XCTAssertEqual(textView.text, "A1()")
        XCTAssertEqual(textView.selectedRange.location, 3)
        keyboard.press(.delete)
        XCTAssertEqual(textView.text, "A1)")
    }
}
