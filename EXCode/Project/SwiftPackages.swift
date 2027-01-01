import Foundation
import SwiptermDarwin

/// The Swift packages an Xcode project's app depends on, read from and written into its project file.
/// Only the lines that change are touched, so the file stays as Xcode wrote it.
struct SwiftPackages {
    struct Package: Identifiable, Equatable {
        let id: String
        let location: String
        /// The version or branch asked for, in words.
        let requirement: String
        let products: [String]
        var name: String {
            let last = location.split(separator: "/").last.map(String.init) ?? location
            return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
        }
    }

    /// What a repository offers, found before adding it.
    struct Found {
        let url: String
        /// The newest released version; nil when there are none and the branch is followed instead.
        let version: String?
        let branch: String
        let products: [String]
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private let file: URL

    init(projectURL: URL) throws {
        let folder = projectURL.pathExtension == "xcodeproj" ? projectURL.deletingLastPathComponent() : projectURL
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard let name = contents.sorted().first(where: { $0.hasSuffix(".xcodeproj") }) else {
            throw Failure(errorDescription: "Packages can only be added to an Xcode project.")
        }
        file = folder.appending(path: name).appending(path: "project.pbxproj")
    }

    private func objects() throws -> [String: [String: Any]] {
        guard let root = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any],
              let objects = root["objects"] as? [String: [String: Any]]
        else { throw Failure(errorDescription: "The project file couldn’t be read.") }
        return objects
    }

    static func appTarget(in objects: [String: [String: Any]]) throws -> (id: String, object: [String: Any]) {
        let targets = objects.filter { $0.value["isa"] as? String == "PBXNativeTarget" }
        guard let app = targets.filter({ $0.value["productType"] as? String == "com.apple.product-type.application" })
            .min(by: { ($0.value["name"] as? String ?? "") < ($1.value["name"] as? String ?? "") })
        else { throw Failure(errorDescription: "This project has no app target.") }
        return (app.key, app.value)
    }

    func list() throws -> [Package] {
        let objects = try objects()
        let products = objects.values.filter { $0["isa"] as? String == "XCSwiftPackageProductDependency" }
        return objects.compactMap { id, object in
            let kind = object["isa"] as? String
            guard kind == "XCRemoteSwiftPackageReference" || kind == "XCLocalSwiftPackageReference" else { return nil }
            let requirement = object["requirement"] as? [String: Any] ?? [:]
            let words = switch requirement["kind"] as? String {
            case "upToNextMajorVersion", "upToNextMinorVersion": "from \(requirement["minimumVersion"] ?? "")"
            case "exactVersion": "version \(requirement["version"] ?? "")"
            case "branch": "branch \(requirement["branch"] ?? "")"
            case "revision": "a revision"
            case "versionRange": "\(requirement["minimumVersion"] ?? "") to \(requirement["maximumVersion"] ?? "")"
            default: "local folder"
            }
            return Package(
                id: id, location: object["repositoryURL"] as? String ?? object["relativePath"] as? String ?? "",
                requirement: words,
                products: products.filter { $0["package"] as? String == id }.compactMap { $0["productName"] as? String }.sorted()
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Editing

    func add(_ found: Found, products: [String]) throws {
        let objects = try objects()
        guard !objects.values.contains(where: { Self.same($0["repositoryURL"] as? String ?? "", found.url) }) else {
            throw Failure(errorDescription: "This package is already in the project.")
        }
        let target = try Self.appTarget(in: objects)
        guard let project = objects.first(where: { $0.value["isa"] as? String == "PBXProject" })?.key else {
            throw Failure(errorDescription: "The project file couldn’t be read.")
        }
        var text = try String(contentsOf: file, encoding: .utf8)
        var added: [String] = []

        let package = Self.identifier()
        let requirement = found.version.map { "kind = upToNextMajorVersion; minimumVersion = \(Self.quoted($0));" }
            ?? "kind = branch; branch = \(Self.quoted(found.branch));"
        added.append("\(package) = {isa = XCRemoteSwiftPackageReference; repositoryURL = \(Self.quoted(found.url)); requirement = {\(requirement)}; };")

        var frameworks = (target.object["buildPhases"] as? [String] ?? [])
            .first { objects[$0]?["isa"] as? String == "PBXFrameworksBuildPhase" }
        if frameworks == nil {
            let phase = Self.identifier()
            added.append("\(phase) = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };")
            frameworks = phase
        }

        var dependencies: [String] = [], files: [String] = []
        for product in products {
            let dependency = Self.identifier(), buildFile = Self.identifier()
            added.append("\(dependency) = {isa = XCSwiftPackageProductDependency; package = \(package); productName = \(Self.quoted(product)); };")
            added.append("\(buildFile) = {isa = PBXBuildFile; productRef = \(dependency); };")
            dependencies.append(dependency)
            files.append(buildFile)
        }

        guard let start = text.range(of: "objects = {") else {
            throw Failure(errorDescription: "The project file has an unexpected layout.")
        }
        text.insert(contentsOf: "\n" + added.joined(separator: "\n"), at: start.upperBound)
        text = try Self.append([package], to: "packageReferences", of: project, in: text)
        text = try Self.append(dependencies, to: "packageProductDependencies", of: target.id, in: text)
        if (target.object["buildPhases"] as? [String])?.contains(frameworks!) != true {
            text = try Self.append([frameworks!], to: "buildPhases", of: target.id, in: text)
        }
        text = try Self.append(files, to: "files", of: frameworks!, in: text)
        try write(text)
    }

    func remove(_ package: Package) throws {
        let objects = try objects()
        let dependencies = objects.filter {
            $0.value["isa"] as? String == "XCSwiftPackageProductDependency" && $0.value["package"] as? String == package.id
        }.map(\.key)
        let files = objects.filter { dependencies.contains($0.value["productRef"] as? String ?? "") }.map(\.key)
        var text = try String(contentsOf: file, encoding: .utf8)
        for id in [package.id] + dependencies + files {
            if let block = Self.block(of: id, in: text) {
                var end = text.index(after: block.closing)
                if end < text.endIndex && text[end] == ";" { end = text.index(after: end) }
                if end < text.endIndex && text[end] == "\n" { end = text.index(after: end) }
                text.removeSubrange(block.start..<end)
            }
            // And where it's listed.
            text = text.replacingOccurrences(of: "[ \\t]*\(id)(?: /\\*[^\\n]*?\\*/)?,[ \\t]*\\n?", with: "",
                                             options: .regularExpression)
        }
        try write(text)
    }

    /// Never leaves behind a project file that can't be read.
    private func write(_ text: String) throws {
        _ = try PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil)
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    static func identifier() -> String {
        (0..<12).map { _ in String(format: "%02X", UInt8.random(in: 0...255)) }.joined()
    }

    static func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func same(_ one: String, _ other: String) -> Bool {
        func plain(_ url: String) -> String {
            var url = url.lowercased()
            while url.hasSuffix("/") { url.removeLast() }
            return url.hasSuffix(".git") ? String(url.dropLast(4)) : url
        }
        return plain(one) == plain(other)
    }

    /// Where the object `id` is written, and the brace that closes it.
    static func block(of id: String, in text: String) -> (start: String.Index, opening: String.Index, closing: String.Index)? {
        guard let pattern = try? Regex("(?m)^[ \\t]*\(NSRegularExpression.escapedPattern(for: id))(?: /\\*[^\\n]*?\\*/)? = \\{"),
              let match = text.firstMatch(of: pattern)
        else { return nil }
        var depth = 1
        var quoted = false
        var index = match.range.upperBound
        while index < text.endIndex {
            let character = text[index]
            if quoted && character == "\\" { index = text.index(after: index) }
            else if character == "\"" { quoted.toggle() }
            else if !quoted && character == "{" { depth += 1 }
            else if !quoted && character == "}" {
                depth -= 1
                if depth == 0 { return (match.range.lowerBound, match.range.upperBound, index) }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// Adds to a list of an object, making the list if the object has none.
    static func append(_ values: [String], to key: String, of id: String, in text: String) throws -> String {
        guard let block = block(of: id, in: text) else { throw Failure(errorDescription: "The project file has an unexpected layout.") }
        var text = text
        let items = values.map { "\($0), " }.joined()
        if let list = text.range(of: "\\b\(key) = \\(", options: .regularExpression, range: block.opening..<block.closing) {
            text.insert(contentsOf: items, at: list.upperBound)
        } else {
            text.insert(contentsOf: " \(key) = (\(items));", at: block.opening)
        }
        return text
    }

    // MARK: Looking up

    /// Asks the repository for its newest version and what that version offers.
    @MainActor
    static func find(_ address: String) async throws -> Found {
        var url = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !url.contains("://") && !url.hasPrefix("git@") { url = "https://" + url }
        guard url.hasPrefix("https://"), URL(string: url)?.host() != nil else {
            throw Failure(errorDescription: "Enter the repository’s https address, like github.com/owner/name.")
        }

        await MacEngine.shared.startIfSetUp()
        while MacEngine.shared.state == .starting { try await Task.sleep(for: .milliseconds(300)) }
        guard let runtime = MacEngine.shared.runtime, try await !runtime.installedXcodes().isEmpty else {
            throw Failure(errorDescription: "Set up macOS and Xcode in Settings first.")
        }
        var environment = try await Builder.environment(in: runtime)
        environment["GIT_TERMINAL_PROMPT"] = "0"
        let folder = "\(environment["TMPDIR"]!)/package-\(UUID().uuidString)"

        func shell(_ script: String, _ arguments: [String]) async throws -> String {
            let said = try await runtime.run(
                "/bin/sh", arguments: ["-c", "{ \(script); } 2>&1; echo \"EXIT $?\"", "sh"] + arguments,
                as: MacEngine.user, environment: environment
            )
            guard let end = said.range(of: "EXIT ", options: .backwards), said[end.upperBound...].hasPrefix("0") else {
                let reason = said.split(separator: "\n").last { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") }
                throw Failure(errorDescription: reason.map(String.init) ?? "The repository couldn’t be read.")
            }
            return String(said[..<end.lowerBound])
        }

        let references = try await shell("/usr/bin/xcrun git ls-remote --symref \"$1\"", [url])
        var newest: (tag: String, parts: [Int])?
        var branch = "main"
        for line in references.split(separator: "\n") {
            if line.hasPrefix("ref: refs/heads/"), line.hasSuffix("HEAD") {
                branch = String(line.dropFirst("ref: refs/heads/".count).prefix { $0 != "\t" })
            }
            guard let tag = line.split(separator: "\t").last, tag.hasPrefix("refs/tags/") else { continue }
            let name = String(tag.dropFirst("refs/tags/".count))
            // Releases only: no betas, and no other kinds of tag.
            guard let match = name.wholeMatch(of: /v?(\d+)\.(\d+)\.(\d+)/),
                  let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3) else { continue }
            let parts = [major, minor, patch]
            if newest.map({ $0.parts.lexicographicallyPrecedes(parts) }) ?? true { newest = (name, parts) }
        }

        let described: String
        do {
            described = try await shell(
                "/usr/bin/xcrun git clone --quiet --depth 1 --branch \"$2\" \"$1\" \"$3\" >/dev/null && "
                    + "/usr/bin/xcrun swift package --disable-sandbox --package-path \"$3\" dump-package",
                [url, newest?.tag ?? branch, folder]
            )
        } catch {
            _ = try? await runtime.run("/bin/rm", arguments: ["-rf", folder], as: "root")
            throw error
        }
        _ = try? await runtime.run("/bin/rm", arguments: ["-rf", folder], as: "root")

        let json = try JSONSerialization.jsonObject(with: Data(described.drop { $0 != "{" }.utf8)) as? [String: Any]
        let products = (json?["products"] as? [[String: Any]] ?? [])
            .filter { ($0["type"] as? [String: Any])?["library"] != nil }
            .compactMap { $0["name"] as? String }
        guard !products.isEmpty else { throw Failure(errorDescription: "This package has no library to add.") }
        return Found(url: url, version: newest.map { $0.parts.map(String.init).joined(separator: ".") },
                     branch: branch, products: products)
    }
}
