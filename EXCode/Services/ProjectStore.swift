import Perception
import SwiftUI

/// Remembers recent projects and reads the ones stored in the app's Documents folder.
@MainActor @Perceptible
final class ProjectStore {
    private struct Record: Codable {
        /// Set for items inside Documents, whose absolute path can change between installs.
        var relativePath: String?
        /// Set for items in the app's iCloud Drive folder.
        var cloudPath: String?
        /// Set for items elsewhere.
        var bookmark: Data?
        var opened: Date
    }

    private struct Library: Codable {
        var records: [Record] = []
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private(set) var projects: [Project] = []
    let documents: URL
    /// The app's folder in iCloud Drive; `nil` until found, or when iCloud is off.
    private(set) var cloudDocuments: URL?
    var repositories: URL { documents.appending(path: "Repositories", directoryHint: .isDirectory) }
    /// Where packaged apps are saved, apart from any project. It isn't a project itself.
    nonisolated static let ipaFolderName = "Ipas"

    private let storage: URL
    private var library = Library()

    init(
        documents: URL = .documentsDirectory,
        storage: URL = .applicationSupportDirectory.appending(path: "library.json"),
        cloudDocuments: URL? = nil
    ) {
        self.documents = documents
        self.cloudDocuments = cloudDocuments
        self.storage = storage
        if let data = try? Data(contentsOf: storage) {
            if let saved = try? JSONDecoder().decode(Library.self, from: data) {
                library = saved
            } else {
                // Keep an unreadable file instead of overwriting it on the next save.
                try? FileManager.default.moveItem(at: storage, to: storage.appendingPathExtension("unreadable"))
            }
        }
        reload()
    }

    // MARK: Reading

    func connectToCloud() async {
        cloudDocuments = await Self.findCloudDocuments()
        reload()
    }

    /// Apple requires this lookup off the main thread.
    @concurrent
    nonisolated private static func findCloudDocuments() async -> URL? {
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else { return nil }
        let documents = container.appending(path: "Documents", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        return documents
    }

    func reload() {
        var found: [String: Project] = [:]
        for record in library.records {
            guard let url = resolve(record), let project = describe(url, opened: record.opened) else { continue }
            found[project.id] = project
        }
        for url in localItems() {
            guard found[key(for: url)] == nil, let project = describe(url, opened: nil) else { continue }
            found[project.id] = project
        }
        projects = found.values.sorted { $0.date > $1.date }
    }

    private func localItems() -> [URL] {
        func children(_ folder: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }
        let excluded = [key(for: repositories), key(for: documents.appending(path: "Inbox")),
                        key(for: documents.appending(path: Self.ipaFolderName))]
        return children(documents).filter { !excluded.contains(key(for: $0)) } + children(repositories)
            + (cloudDocuments.map(children) ?? [])
    }

    private func resolve(_ record: Record) -> URL? {
        if let path = record.relativePath { return documents.appending(path: path) }
        if let path = record.cloudPath { return cloudDocuments?.appending(path: path) }
        guard let bookmark = record.bookmark else { return nil }
        var isStale = false
        return try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
    }

    private func describe(_ url: URL, opened: Date?) -> Project? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .isUbiquitousItemKey])
        guard let values, FileManager.default.fileExists(atPath: url.path) else { return nil }

        let isDirectory = values.isDirectory == true
        let contents = isDirectory ? ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []) : []
        let xcodeProject = xcodeProject(in: contents)
        let fileType = url.pathExtension.lowercased()

        let kind: Project.Kind = if contents.contains("Package.swift") || ["swift", "swiftpm", "playground"].contains(fileType) {
            .swift
        } else if fileType == "json" {
            .data
        } else if ["db", "sqlite", "sqlite3"].contains(fileType) {
            .database
        } else {
            .code
        }

        let id = key(for: url)
        let inside = relativePath(of: url)
        let inCloudFolder = cloudPath(of: url)
        let isInCloud = inCloudFolder != nil || values.isUbiquitousItem == true || url.path.contains("/Mobile Documents/")
        let device = "On My \(UIDevice.current.model)"

        let location: String
        if let inside {
            location = inside.hasPrefix("Repositories/") ? inside : "\(device)/\(inside)"
        } else if let inCloudFolder {
            location = "iCloud Drive/EXCode/\(inCloudFolder)"
        } else if isInCloud {
            location = "iCloud Drive/" + tail(of: url, after: "com~apple~CloudDocs/")
        } else if url.path.contains("/File Provider Storage/") {
            location = "\(device)/" + tail(of: url, after: "File Provider Storage/")
        } else {
            location = "\(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)"
        }

        let defaultName = xcodeProject.map { ($0 as NSString).deletingPathExtension }
            ?? (isDirectory && !["swiftpm", "playground"].contains(fileType) ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent)

        return Project(
            id: id,
            url: url,
            name: defaultName,
            location: location,
            date: opened ?? values.contentModificationDate ?? .distantPast,
            kind: kind,
            isRecent: opened != nil,
            isOnDevice: !isInCloud && (inside != nil || url.path.contains("/File Provider Storage/")),
            isInCloud: isInCloud,
            isRepository: contents.contains(".git")
        )
    }

    private func tail(of url: URL, after marker: String) -> String {
        url.path.range(of: marker).map { String(url.path[$0.upperBound...]) } ?? url.lastPathComponent
    }

    // MARK: Paths

    private func canonicalPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.resolvingSymlinksInPath().path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private func relativePath(of url: URL) -> String? { path(of: url, inside: documents) }

    private func cloudPath(of url: URL) -> String? { cloudDocuments.flatMap { path(of: url, inside: $0) } }

    private func path(of url: URL, inside folder: URL) -> String? {
        let root = canonicalPath(folder) + "/"
        let path = canonicalPath(url)
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : nil
    }

    /// Stable across installs for items inside Documents.
    private func key(for url: URL) -> String {
        relativePath(of: url).map { "documents:\($0)" }
            ?? cloudPath(of: url).map { "icloud:\($0)" }
            ?? canonicalPath(url)
    }

    // MARK: Changes

    /// Adds the item to Recents, or moves it to the top.
    @discardableResult
    func open(_ url: URL) throws -> Project {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let inside = relativePath(of: url)
        let inCloudFolder = cloudPath(of: url)
        let record = Record(
            relativePath: inside,
            cloudPath: inCloudFolder,
            bookmark: inside == nil && inCloudFolder == nil ? try url.bookmarkData() : nil,
            opened: .now
        )
        let id = key(for: url)
        library.records.removeAll { resolve($0).map(key(for:)) == id }
        library.records.insert(record, at: 0)
        try save()
        reload()
        guard let project = projects.first(where: { $0.id == id }) else {
            throw Failure(errorDescription: "“\(url.lastPathComponent)” couldn’t be read.")
        }
        return project
    }

    func removeFromRecents(_ project: Project) throws {
        library.records.removeAll { resolve($0).map(key(for:)) == project.id }
        try save()
        reload()
    }

    /// Renames what the shown name comes from: the `.xcodeproj` if the folder has one,
    /// otherwise the file or folder itself.
    func rename(_ project: Project, to newName: String) throws {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != project.name else { return }
        guard !name.contains("/"), !name.hasPrefix(".") else {
            throw Failure(errorDescription: "Names can’t contain “/” or start with a period.")
        }

        let url = project.url
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let contents = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        if let xcodeProject = xcodeProject(in: contents) {
            let renamed = name.hasSuffix(".xcodeproj") ? name : "\(name).xcodeproj"
            try move(url.appending(path: xcodeProject), to: url.appending(path: renamed))
            updateSchemes(in: url.appending(path: renamed), from: xcodeProject, to: renamed)
        } else {
            try checkNotProtected(url, action: "renamed")
            // Files and packages keep their extension; ordinary folders have none to keep.
            let keepsExtension = !url.hasDirectoryPath || ["swiftpm", "playground"].contains(url.pathExtension)
            let suffix = keepsExtension && !url.pathExtension.isEmpty ? ".\(url.pathExtension)" : ""
            let fileName = name.hasSuffix(suffix) ? name : name + suffix
            let destination = url.deletingLastPathComponent()
                .appending(path: fileName, directoryHint: url.hasDirectoryPath ? .isDirectory : .notDirectory)
            // Found before the move, while the old path still resolves.
            let index = library.records.firstIndex { resolve($0).map(key(for:)) == project.id }
            try move(url, to: destination)
            if let index {
                if let relative = relativePath(of: destination) {
                    library.records[index].relativePath = relative
                } else if let cloud = cloudPath(of: destination) {
                    library.records[index].cloudPath = cloud
                } else if let bookmark = try? destination.bookmarkData() {
                    // If this fails, the old bookmark still follows the renamed item.
                    library.records[index].bookmark = bookmark
                }
                try save()
            }
        }
        reload()
    }

    private func xcodeProject(in contents: [String]) -> String? {
        contents.sorted().first { $0.hasSuffix(".xcodeproj") }
    }

    private func move(_ source: URL, to destination: URL) throws {
        guard !FileManager.default.fileExists(atPath: destination.path)
            || source.lastPathComponent.lowercased() == destination.lastPathComponent.lowercased()
        else { throw Failure(errorDescription: "“\(destination.lastPathComponent)” already exists.") }

        var coordinationError: NSError?
        var moveError: Error?
        NSFileCoordinator().coordinate(
            writingItemAt: source, options: .forMoving,
            writingItemAt: destination, options: .forReplacing,
            error: &coordinationError
        ) { from, to in
            do { try FileManager.default.moveItem(at: from, to: to) } catch { moveError = error }
        }
        if let error = coordinationError ?? moveError { throw error }
    }

    /// Shared schemes refer to their project by file name.
    private func updateSchemes(in project: URL, from old: String, to new: String) {
        let folder = project.appending(path: "xcshareddata/xcschemes")
        let schemes = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for scheme in schemes where scheme.pathExtension == "xcscheme" {
            guard let text = try? String(contentsOf: scheme, encoding: .utf8) else { continue }
            try? text.replacingOccurrences(of: "container:\(old)\"", with: "container:\(new)\"")
                .write(to: scheme, atomically: true, encoding: .utf8)
        }
    }

    private func checkNotProtected(_ url: URL, action: String) throws {
        let target = canonicalPath(url)
        guard !([documents, repositories] + [cloudDocuments].compactMap { $0 }).map(canonicalPath).contains(where: { $0 == target || $0.hasPrefix(target + "/") }) else {
            throw Failure(errorDescription: "This folder holds your other projects, so it can’t be \(action) here.")
        }
    }

    /// Permanently deletes the project's files.
    func delete(_ project: Project) throws {
        try checkNotProtected(project.url, action: "deleted")

        let scoped = project.url.startAccessingSecurityScopedResource()
        defer { if scoped { project.url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var removalError: Error?
        NSFileCoordinator().coordinate(writingItemAt: project.url, options: .forDeleting, error: &coordinationError) {
            do { try FileManager.default.removeItem(at: $0) } catch { removalError = error }
        }
        if let error = coordinationError ?? removalError { throw error }

        library.records.removeAll { resolve($0).map(key(for:)) == project.id }
        try save()
        reload()
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(library).write(to: storage, options: .atomic)
    }
}
