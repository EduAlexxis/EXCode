import Compression
import CryptoKit
import Foundation
import SwiptermDarwin
import SwiptermDarwinSystem

/// The read-only base system of the macOS container. Builds made from source carry it; builds that are given out
/// don't, and fetch it the first time from where SwiptermKit publishes it.
nonisolated enum SystemImage {
    // The release that swipterm-darwin-system's Package.swift names. Update both together with SwiptermKit.
    private static let release = "binary.6b449734a8b2"
    private static let checksum = "4a4bc0f62f30f99762fe4b6f03798f3f6093f1ed16fae99147937187b813845c"
    private static let archive = URL(string: "https://github.com/swipt-automation/swipterm-darwin-system/releases/download/\(release)/LibSwiptermDarwinSystem.xcframework.zip")!
    private static let entry = "LibSwiptermDarwinSystem.xcframework/ios-arm64/LibSwiptermDarwinSystem.framework/darwin-system.apfs"

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// The image, downloading it first when there is none.
    static func url(in directory: URL, progress: @Sendable @escaping () -> Void) async throws -> URL {
        if let bundled = DarwinSystem.imageURL { return bundled }
        let folder = directory.appending(path: "Library/Application Support/SystemImage", directoryHint: .isDirectory)
        let image = folder.appending(path: "\(release).apfs")
        if FileManager.default.fileExists(atPath: image.path) { return image }
        progress()
        try await download(to: image)
        return image
    }

    static func download(to image: URL) async throws {
        let (zip, response) = try await URLSession.shared.download(from: archive)
        defer { try? FileManager.default.removeItem(at: zip) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(errorDescription: "Couldn’t download macOS. Check the connection and try again.")
        }
        guard try digest(of: zip) == checksum else {
            throw Failure(errorDescription: "The macOS download is damaged. Try again.")
        }
        let folder = image.deletingLastPathComponent()
        // Images of earlier releases go.
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Under another name until whole, so that a half written one is never taken for it.
        let partial = image.appendingPathExtension("part")
        try extract(entry, from: zip, to: partial)
        try FileManager.default.moveItem(at: partial, to: image)
        var url = image
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private static func digest(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// One deflated file out of a zip, as iOS has no unzip of its own.
    private static func extract(_ name: String, from zip: URL, to destination: URL) throws {
        let damaged = Failure(errorDescription: "The macOS download couldn’t be unpacked.")
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        func number(_ offset: Int, _ bytes: Int) throws -> Int {
            guard offset >= 0, offset + bytes <= data.count else { throw damaged }
            return (0..<bytes).reduce(0) { $0 | Int(data[offset + $1]) << (8 * $1) }
        }
        // The list of files is found from the record at the end.
        guard let end = data.range(of: Data([0x50, 0x4B, 0x05, 0x06]), options: .backwards)?.lowerBound else { throw damaged }
        var at = try number(end + 16, 4)
        for _ in 0..<(try number(end + 10, 2)) {
            let nameLength = try number(at + 28, 2)
            guard at + 46 + nameLength <= data.count else { throw damaged }
            if String(decoding: data[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self) == name {
                guard try number(at + 10, 2) == 8 else { throw damaged }
                let size = try number(at + 20, 4), local = try number(at + 42, 4)
                let start = local + 30 + (try number(local + 26, 2)) + (try number(local + 28, 2))
                guard start + size <= data.count else { throw damaged }
                var offset = start
                let input = try InputFilter(.decompress, using: .zlib) { count -> Data? in
                    let next = data[offset..<min(offset + count, start + size)]
                    offset += next.count
                    return next
                }
                guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw damaged }
                let output = try FileHandle(forWritingTo: destination)
                defer { try? output.close() }
                while let chunk = try input.readData(ofLength: 1 << 20), !chunk.isEmpty { try output.write(contentsOf: chunk) }
                return
            }
            at += 46 + nameLength + (try number(at + 30, 2)) + (try number(at + 32, 2))
        }
        throw damaged
    }
}
