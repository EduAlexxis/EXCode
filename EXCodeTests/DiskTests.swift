import SwiptermDarwin
import XCTest
@testable import EXCode

/// Boots macOS on disks of its own, apart from the one in use. Needs the certificate imported into EXCode.
final class DiskTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = try XCTUnwrap(AppGroup.container).appending(path: "Library/Caches/dt", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var support: URL {
        directory.appending(path: "Library/Application Support", directoryHint: .isDirectory)
    }

    /// Boots the disk in `directory` and checks that EXCode can reach its files, which building relies on.
    private func check(image: URL, writing: Bool) async throws {
        let certificate = try XCTUnwrap(SigningCertificate.load())
        let launcher = try XCTUnwrap(DarwinExtensionLauncher(failed: { print("DISK launcher: \($0)") }))
        let runtime = try await MacEngine.boot(in: directory, image: image, certificate: certificate, launcher: launcher)
        do {
            if writing {
                try await runtime.fileSystem.writeFile("/Users/dev/marker", contents: Data("kept".utf8))
            }
            let home = try await runtime.fileSystem.hostURL(for: "/Users/dev", writable: true)
            XCTAssertEqual(try String(contentsOf: home.appending(path: "marker"), encoding: .utf8), "kept")
        } catch {
            try await runtime.shutdown()
            throw error
        }
        try await runtime.shutdown()
    }

    private func image() async throws -> URL {
        try XCTSkipIf(SigningCertificate.load() == nil, "No certificate imported.")
        return try await SystemImage.url(in: try XCTUnwrap(AppGroup.container)) {}
    }

    func testNewDiskCanBeReached() async throws {
        let image = try await image()
        try await MacEngine.makeData(in: directory, image: image)
        try await check(image: image, writing: true)
    }

    func testDiskImageOfEarlierVersionsIsConverted() async throws {
        let image = try await image()
        // As 1.0.3 and before made it, with a file of the person's on it.
        let data = support.appending(path: "Data")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        _ = try await DarwinDataVolume.create(at: data, format: .apfs)
        try await DarwinDataVolume(url: data).createUser(
            name: "dev", realName: "dev", userID: 501, groupID: 20, shell: "/bin/zsh", password: nil,
            administrator: true, systemImage: image
        )
        try Data().write(to: support.appending(path: "user-created"))
        do {
            try await check(image: image, writing: true)
            XCTFail("A disk image was expected to be out of reach.")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .ENOTSUP)
        }

        try await MacEngine.makeData(in: directory, image: image)
        var isFolder: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: data.path, isDirectory: &isFolder))
        XCTAssertTrue(isFolder.boolValue)
        for leftover in ["Data.old", "Data.new", "Data.tar.gz"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: support.appending(path: leftover).path), leftover)
        }
        try await check(image: image, writing: false)
    }
}
