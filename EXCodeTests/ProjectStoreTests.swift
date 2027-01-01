import XCTest
@testable import EXCode

@MainActor
final class ProjectStoreTests: XCTestCase {
    private var root: URL!
    private var documents: URL { root.appending(path: "Documents", directoryHint: .isDirectory) }
    private var storage: URL { root.appending(path: "library.json") }

    override func setUp() async throws {
        root = .temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func store() -> ProjectStore { ProjectStore(documents: documents, storage: storage) }

    private func folder(_ path: String, under base: URL? = nil) throws -> URL {
        let url = (base ?? documents).appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testRecentsPersistAndRemovingKeepsFiles() throws {
        let inside = try folder("Inside")
        let outside = try folder("Outside", under: root)
        XCTAssertEqual(store().projects.map(\.name), ["Inside"])

        try store().open(inside)
        try store().open(outside)
        let reopened = store()
        XCTAssertEqual(reopened.projects.filter(\.isRecent).map(\.name), ["Outside", "Inside"])

        try reopened.removeFromRecents(try XCTUnwrap(reopened.projects.first { $0.name == "Outside" }))
        XCTAssertEqual(store().projects.map(\.name), ["Inside"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    func testRenameMovesTheFolderAndKeepsItRecent() throws {
        let url = try folder("Original")
        _ = try folder("Taken")
        let subject = store()
        let project = try subject.open(url)
        XCTAssertThrowsError(try subject.rename(project, to: "Taken"))
        XCTAssertThrowsError(try subject.rename(project, to: "../Escape"))

        try subject.rename(project, to: "  Renamed ")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(store().projects.filter(\.isRecent).map(\.name), ["Renamed"])
    }

    func testRenameRenamesTheXcodeProjectAndItsSchemes() throws {
        let url = try folder("Repo")
        let schemes = try folder("Repo/Old.xcodeproj/xcshareddata/xcschemes")
        try Data(#"ReferencedContainer = "container:Old.xcodeproj""#.utf8)
            .write(to: schemes.appending(path: "Old.xcscheme"))

        let subject = store()
        try subject.rename(try subject.open(url), to: "New")

        XCTAssertEqual(store().projects.map(\.name), ["New"])
        XCTAssertEqual(store().projects.map(\.location).first?.hasSuffix("/Repo"), true)
        let scheme = url.appending(path: "New.xcodeproj/xcshareddata/xcschemes/Old.xcscheme")
        XCTAssertEqual(try String(contentsOf: scheme, encoding: .utf8), #"ReferencedContainer = "container:New.xcodeproj""#)
    }

    func testRenamingAFileKeepsItsExtension() throws {
        try Data().write(to: documents.appending(path: "script.swift"))
        let subject = store()
        try subject.rename(try XCTUnwrap(subject.projects.first), to: "tool")
        XCTAssertTrue(FileManager.default.fileExists(atPath: documents.appending(path: "tool.swift").path))
    }

    func testDeleteRemovesOnlyThatProject() throws {
        let doomed = try folder("Doomed")
        let kept = try folder("Kept")
        let subject = store()
        try subject.delete(try XCTUnwrap(subject.projects.first { $0.name == "Doomed" }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: doomed.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
    }

    func testDeleteRefusesFoldersThatHoldProjects() throws {
        _ = try folder("Kept")
        let subject = store()
        let everything = try subject.open(documents)
        XCTAssertThrowsError(try subject.delete(everything))
        XCTAssertThrowsError(try subject.delete(try subject.open(root)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: documents.appending(path: "Kept").path))
    }

    func testCloudFolderProjectsAreListedAndRemembered() throws {
        let cloud = try folder("Cloud", under: root)
        let project = try folder("Synced", under: cloud)
        func cloudStore() -> ProjectStore { ProjectStore(documents: documents, storage: storage, cloudDocuments: cloud) }

        try cloudStore().open(project)
        let listed = try XCTUnwrap(cloudStore().projects.first)
        XCTAssertEqual(listed.location, "iCloud Drive/EXCode/Synced")
        XCTAssertTrue(listed.isInCloud && listed.isRecent && !listed.isOnDevice)
    }

    func testDeviceProvidesAnICloudFolder() async {
        let subject = store()
        await subject.connectToCloud()
        XCTAssertNotNil(subject.cloudDocuments, "Check that iCloud Drive is on for this device")
    }

    func testAppDetails() {
        var details = ProjectDetails(template: .app(.iOS), productName: "My App_2", organization: "com.example")
        XCTAssertEqual(details.bundleIdentifier, "com.example.My-App-2")
        XCTAssertTrue(details.isValid)
        for (name, organization) in [("", "com.example"), ("a/b", "com.example"), ("App", ""), ("App", "com..x")] {
            details = ProjectDetails(template: .app(.iOS), productName: name, organization: organization)
            XCTAssertFalse(details.isValid, "\(name) \(organization)")
        }
    }

    func testEveryTemplateIsCreatedAndListed() throws {
        let templates = TemplatePlatform.allCases.flatMap(ProjectTemplate.choices)
            + ProjectTemplate.packageChoices + [.commandLineTool]
        for (index, template) in templates.enumerated() {
            let details = ProjectDetails(template: template, productName: "Item\(index)")
            _ = try ProjectGenerator.create(details, in: documents)
            XCTAssertThrowsError(try ProjectGenerator.create(details, in: documents))
        }
        XCTAssertEqual(Set(store().projects.map(\.name)), Set(templates.indices.map { "Item\($0)" }))
    }

    func testURLValidation() {
        XCTAssertNotNil(RepositoryCloner.remoteURL(from: "https://github.com/octocat/Hello-World.git"))
        for bad in ["", "github.com/a/b", "git@github.com:a/b.git", "https://github.com", "https://x.com/.."] {
            XCTAssertNil(RepositoryCloner.remoteURL(from: bad), bad)
        }
    }

    func testListsRemoteBranches() async throws {
        let remote = try XCTUnwrap(URL(string: "https://github.com/octocat/Hello-World.git"))
        let branches = try await RepositoryCloner.branches(of: remote)
        XCTAssertEqual(branches.defaultName, "master")
        XCTAssertTrue(branches.names.contains("test"))
        XCTAssertTrue(branches.names.contains("master"))
    }

    func testClonesPublicRepository() async throws {
        let remote = try XCTUnwrap(URL(string: "https://github.com/octocat/Hello-World.git"))
        let parent = documents.appending(path: "Repositories", directoryHint: .isDirectory)
        let cloned = try await RepositoryCloner.clone(from: remote, into: parent, branch: "test")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloned.appending(path: "CONTRIBUTING.md").path))
        XCTAssertEqual(store().projects.map(\.location), ["Repositories/Hello-World"])
        XCTAssertEqual(store().projects.first?.isRepository, true)

        do {
            _ = try await RepositoryCloner.clone(from: remote, into: parent, branch: "")
            XCTFail("Cloning over an existing folder should fail")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloned.path))
    }
}
