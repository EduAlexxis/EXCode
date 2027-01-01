import Perception
import SwiftUI

/// One open tab. Owns its text view so undo, scroll position and cursor survive tab switches.
@MainActor @Perceptible
final class EditorFile: NSObject, Identifiable, UITextViewDelegate {
    let url: URL
    nonisolated var id: URL { url }
    var name: String { url.lastPathComponent }

    /// `nil` when the file isn't UTF-8 text; it is then never written.
    @PerceptionIgnored private(set) var textView: CodeTextView?
    private(set) var line = 1
    private(set) var column = 1
    /// Set when the file changed elsewhere while there are unsaved edits.
    var hasConflict = false
    var saveError: String?

    @PerceptionIgnored private var savedText = ""
    @PerceptionIgnored private var saveTask: Task<Void, Never>?
    @PerceptionIgnored private var checkTask: Task<Void, Never>?

    init(url: URL) {
        self.url = url
        super.init()
        guard let text = Self.read(url) else { return }
        savedText = text
        textView = CodeTextView(text: text, highlights: url.pathExtension == "swift")
        textView?.delegate = self
        textView?.fileURL = url
    }

    var isDirty: Bool { textView.map { $0.text != savedText } ?? false }

    private static func read(_ url: URL) -> String? {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size < 2_000_000, let data = try? Data(contentsOf: url), !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Writes unsaved edits, unless someone else changed the file in the meantime.
    func save(overwriting: Bool = false) {
        saveTask?.cancel()
        guard let textView, isDirty else { return }
        if Preferences.isOn(EditorPreferences.trimsSpace, otherwise: false) {
            textView.trimTrailingSpace()
            saveTask?.cancel()
        }
        // A missing file was deleted elsewhere; don't bring it back without asking.
        if !overwriting, Self.read(url) != savedText {
            hasConflict = true
            return
        }
        let text = textView.text ?? ""
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) {
            do { try Data(text.utf8).write(to: $0, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError {
            saveError = error.localizedDescription
        } else {
            savedText = text
            hasConflict = false
            CompletionService.shared.saved(url, text: text)
        }
    }

    /// Takes the version on disk, discarding edits.
    func reload() {
        saveTask?.cancel()
        guard let textView, let text = Self.read(url) else { return }
        savedText = text
        hasConflict = false
        guard textView.text != text else { return }
        textView.text = text
        textView.undoManager?.removeAllActions()
        textView.highlight()
    }

    /// Asks the compiler about the file as it stands, once typing pauses.
    func check() {
        checkTask?.cancel()
        guard url.pathExtension == "swift", textView != nil,
              Preferences.isOn(EditorPreferences.showsLiveIssues) else { return }
        checkTask = Task { [weak self] in
            // Long enough that completion, which is asked sooner, goes first.
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled, let text = textView?.text else { return }
            guard let found = await CompletionService.shared.diagnostics(in: url, text: text),
                  !Task.isCancelled, textView?.text == text
            else { return }
            Builder.shared.setLive(found, for: url)
        }
    }

    // MARK: UITextViewDelegate

    func textViewDidChange(_ textView: UITextView) {
        self.textView?.highlight()
        self.textView?.suggest()
        check()
        saveTask?.cancel()
        guard Preferences.isOn(Preferences.autosaves) else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { self?.save() }
        }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        let before = (textView.text as NSString).substring(to: textView.selectedRange.location)
        let lines = before.split(separator: "\n", omittingEmptySubsequences: false)
        line = lines.count
        column = (lines.last?.count ?? 0) + 1
        self.textView?.hideFixes()
        self.textView?.hideCompletionsIfLeft()
    }

    func textView(
        _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard url.pathExtension == "swift", let code = self.textView else { return nil }
        let jump = UIAction(title: "Jump to Definition", image: UIImage(systemName: "arrow.turn.up.right")) { _ in
            code.selectedRange = range
            code.jumpToDefinition()
        }
        return UIMenu(children: suggestedActions + [jump])
    }

    /// Keeps the current indentation on a new line, one level deeper after an opening brace.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        self.textView?.moveBreakpoints(replacing: range, with: text)
        if self.textView?.typePair(text, at: range) == true { return false }
        guard text == "\n" else { return true }
        // Return takes the highlighted suggestion, as in Xcode.
        if let code = self.textView, !code.completions.isHidden {
            code.completions.accept()
            return false
        }
        let source = textView.text as NSString
        let lineStart = source.lineRange(for: NSRange(location: range.location, length: 0)).location
        let before = source.substring(with: NSRange(location: lineStart, length: range.location - lineStart))
        var indent = String(before.prefix { $0 == " " || $0 == "\t" })
        let opens = before.trimmingCharacters(in: .whitespaces).hasSuffix("{")
        if opens { indent += EditorPreferences.indent }
        // Between a pair of braces the closing one goes to its own line.
        if opens, range.location < source.length, source.substring(with: NSRange(location: range.location, length: 1)) == "}" {
            let outer = String(indent.dropLast(EditorPreferences.indent.count))
            textView.insertText("\n" + indent + "\n" + outer)
            textView.selectedRange = NSRange(location: range.location + 1 + (indent as NSString).length, length: 0)
            return false
        }
        guard !indent.isEmpty else { return true }
        textView.insertText("\n" + indent)
        return false
    }
}

struct FileItem: Identifiable, Hashable {
    let url: URL
    let isDirectory: Bool
    var depth = 0
    nonisolated var id: URL { url }
    var name: String { url.lastPathComponent }
}

/// The open project: its file tree and tabs.
@MainActor @Perceptible
final class EditorModel {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// The folder shown at the top of the file list; `nil` for a single-file project.
    let root: URL?
    private(set) var files: [EditorFile] = [] {
        didSet { rememberTabs() }
    }
    var activeID: URL? {
        didSet { rememberTabs() }
    }
    /// Why something asked for couldn't be done.
    var notice: String?
    @PerceptionIgnored private var tabsKey: String?
    var expanded: Set<URL> = []
    /// Bumped to make the tree read the disk again.
    private(set) var revision = 0

    var active: EditorFile? { files.first { $0.id == activeID } }

    private static let skipped: Set<String> = ["node_modules", "Pods", "DerivedData", ".build", "build"]

    init(projectURL: URL) {
        if (try? projectURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            // A project that only wraps one source folder opens at that folder.
            let visible = Self.children(of: projectURL)
            root = visible.count == 1 && visible[0].isDirectory ? visible[0].url : projectURL
            expanded = [root!]
            let key = "tabs.\(projectURL.lastPathComponent)"
            if !restoreTabs(key), let first = initialFile() { open(first) }
            tabsKey = key
            rememberTabs()
        } else {
            root = nil
            open(projectURL)
        }
    }

    /// Visible entries: folders first. Xcode's own project bundles are left out.
    private static func children(of folder: URL) -> [FileItem] {
        let showsHidden = Preferences.isOn(Preferences.showsHiddenFiles, otherwise: false)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: showsHidden ? [] : .skipsHiddenFiles)) ?? []
        return urls
            // Git's own folder and Finder's notes are nothing to edit.
            .filter { !["xcodeproj", "xcworkspace"].contains($0.pathExtension) && ![".git", ".DS_Store"].contains($0.lastPathComponent) }
            .map { FileItem(url: $0, isDirectory: (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true) }
            .sorted {
                $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    /// The rows of the tree, honouring which folders are expanded.
    var rows: [FileItem] {
        _ = revision
        guard let root else { return files.map { FileItem(url: $0.url, isDirectory: false) } }
        var rows: [FileItem] = []
        func add(_ item: FileItem) {
            rows.append(item)
            guard item.isDirectory, expanded.contains(item.url) else { return }
            for var child in Self.children(of: item.url) {
                child.depth = item.depth + 1
                add(child)
            }
        }
        add(FileItem(url: root, isDirectory: true))
        return rows
    }

    func search(_ text: String) -> [FileItem] {
        guard let root else { return rows }
        var found: [FileItem] = []
        var queue = [root]
        var visited = 0
        while !queue.isEmpty, found.count < 100, visited < 2000 {
            visited += 1
            for item in Self.children(of: queue.removeFirst()) {
                if item.isDirectory {
                    if !Self.skipped.contains(item.name) { queue.append(item.url) }
                } else if item.name.localizedStandardContains(text) {
                    found.append(item)
                }
            }
        }
        return found
    }

    /// The `@main` file if there is one, otherwise the first Swift file.
    private func initialFile() -> URL? {
        let swift = search(".swift").map(\.url).filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Package.swift" }
        return swift.first { (try? String(contentsOf: $0, encoding: .utf8))?.contains("@main") == true }
            ?? swift.first
    }

    func open(_ url: URL) {
        var replaced: EditorFile?
        if !files.contains(where: { $0.url == url }) {
            // Not while tabs are being brought back, which happens before there is a key to remember them by.
            if tabsKey != nil, Preferences.isOn(Preferences.reusesTab, otherwise: false) { replaced = active }
            let file = EditorFile(url: url)
            file.textView?.onJump = { [weak self] in self?.jumpToDefinition() }
            files.append(file)
        }
        activeID = url
        if let replaced {
            // Stays if it can't be saved.
            close(replaced)
            activeID = url
        }
    }

    // Kept relative to the project, whose own place on disk moves when the app is installed again.
    private func rememberTabs() {
        guard let tabsKey, let root else { return }
        let base = root.standardizedFileURL.path + "/"
        func relative(_ url: URL) -> String? {
            let path = url.standardizedFileURL.path
            return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
        }
        UserDefaults.standard.set(
            ["open": files.compactMap { relative($0.url) }, "active": [activeID.flatMap(relative) ?? ""]], forKey: tabsKey
        )
    }

    private func restoreTabs(_ key: String) -> Bool {
        guard Preferences.isOn(Preferences.restoresTabs), let root,
              let saved = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]]
        else { return false }
        for path in saved["open"] ?? [] {
            let url = root.appending(path: path, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: url.path) { open(url) }
        }
        if let active = saved["active"]?.first,
           let file = files.first(where: { $0.url.standardizedFileURL.path.hasSuffix("/" + active) }) {
            activeID = file.id
        }
        return !files.isEmpty
    }

    /// Goes to where the name at the cursor is declared.
    func jumpToDefinition() {
        guard let file = active, let code = file.textView else { return }
        let text = code.text ?? ""
        guard let offset = code.nameOffset else {
            notice = "Put the cursor on a name first."
            return
        }
        Task {
            switch await CompletionService.shared.definition(in: file.url, text: text, offset: offset) {
            case let .found(url, offset):
                let same = url.standardizedFileURL.path == file.url.standardizedFileURL.path
                let target = same ? file.url : url
                open(target)
                guard let view = active?.textView else { return }
                let before = String(decoding: Array(view.text.utf8).prefix(offset), as: UTF8.self)
                let lines = before.split(separator: "\n", omittingEmptySubsequences: false)
                view.go(toLine: lines.count, column: (lines.last?.utf16.count ?? 0) + 1)
            case let .elsewhere(module):
                notice = module.isEmpty ? "No definition found here." : "It’s declared in \(module), which has no source here."
            case .unavailable:
                notice = "This needs macOS running with Xcode installed."
            }
        }
    }

    func select(_ item: FileItem) {
        guard item.isDirectory else { return open(item.url) }
        if expanded.remove(item.url) == nil { expanded.insert(item.url) }
    }

    func close(_ file: EditorFile) {
        file.save()
        // Keep the tab while there is something left to resolve.
        guard !file.isDirty, let index = files.firstIndex(of: file) else {
            activeID = file.id
            return
        }
        files.remove(at: index)
        if activeID == file.id { activeID = files.isEmpty ? nil : files[min(index, files.count - 1)].id }
    }

    func saveAll() { files.forEach { $0.save() } }

    /// Picks up changes made in other apps.
    func refresh() {
        revision += 1
        for file in files where !file.isDirty { file.reload() }
    }

    /// Where New File and New Folder put things: next to the active file.
    var creationFolder: URL? {
        guard let root else { return nil }
        return active.map { $0.url.deletingLastPathComponent() } ?? root
    }

    func create(_ name: String, isDirectory: Bool) throws {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard let folder = creationFolder, !name.isEmpty else { return }
        try check(name)
        let url = folder.appending(path: name, directoryHint: isDirectory ? .isDirectory : .notDirectory)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw Failure(errorDescription: "“\(name)” already exists.")
        }
        if isDirectory {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } else {
            try Data().write(to: url, options: .withoutOverwriting)
        }
        revision += 1
        expanded.insert(folder)
        if !isDirectory { open(url) }
    }

    // MARK: Importing

    /// Copies files from elsewhere into the folder new files go to, never over one that is there.
    func importFiles(_ urls: [URL]) throws {
        guard let folder = creationFolder else { return }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try check(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: folder.appending(path: url.lastPathComponent))
        }
        expanded.insert(folder)
        revision += 1
    }

    /// Puts a picture in the asset catalog and returns its name there.
    func addAsset(_ image: UIImage) throws -> String {
        guard let root, let catalog = Assets.catalog(in: root) else {
            throw Failure(errorDescription: "The project has no asset catalog.")
        }
        let name = try Assets.add(image, to: catalog)
        expanded.insert(catalog)
        revision += 1
        return name
    }

    // MARK: File actions

    /// Folders something can be moved into, the top one first.
    var folders: [URL] {
        guard let root else { return [] }
        var found = [root]
        var index = 0
        while index < found.count, found.count < 200 {
            found += Self.children(of: found[index]).filter { $0.isDirectory && !Self.skipped.contains($0.name) }.map(\.url)
            index += 1
        }
        return found
    }

    func rename(_ url: URL, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != url.lastPathComponent else { return }
        try check(name)
        try relocate(url, to: url.deletingLastPathComponent().appending(path: name))
    }

    func move(_ url: URL, into folder: URL) throws {
        try relocate(url, to: folder.appending(path: url.lastPathComponent))
        expanded.insert(folder)
    }

    func duplicate(_ url: URL) throws {
        save(within: url)
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ending = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
        var copy = folder.appending(path: "\(base) copy\(ending)")
        var number = 2
        while FileManager.default.fileExists(atPath: copy.path) {
            copy = folder.appending(path: "\(base) copy \(number)\(ending)")
            number += 1
        }
        try FileManager.default.copyItem(at: url, to: copy)
        revision += 1
    }

    func delete(_ url: URL) throws {
        save(within: url)
        try FileManager.default.removeItem(at: url)
        files.removeAll { Self.contains(url, $0.url) }
        if !files.contains(where: { $0.id == activeID }) { activeID = files.last?.id }
        revision += 1
    }

    /// Moves a file or folder, and reopens the tabs that were on it under the new place.
    private func relocate(_ url: URL, to target: URL) throws {
        guard !Self.contains(url, target.deletingLastPathComponent()) else {
            throw Failure(errorDescription: "A folder can’t be moved into itself.")
        }
        guard !FileManager.default.fileExists(atPath: target.path) else {
            throw Failure(errorDescription: "“\(target.lastPathComponent)” already exists there.")
        }
        save(within: url)
        try FileManager.default.moveItem(at: url, to: target)
        let old = url.standardizedFileURL.path
        func moved(_ item: URL) -> URL {
            let rest = String(item.standardizedFileURL.path.dropFirst(old.count))
            return rest.isEmpty ? target : target.appending(path: String(rest.drop { $0 == "/" }))
        }
        let active = activeID
        files = files.map { Self.contains(url, $0.url) ? EditorFile(url: moved($0.url)) : $0 }
        if let active, Self.contains(url, active) { activeID = moved(active) }
        expanded = Set(expanded.map { Self.contains(url, $0) ? moved($0) : $0 })
        revision += 1
    }

    /// Writes what is unsaved, and stops if that isn't possible.
    private func save(within url: URL) {
        files.filter { Self.contains(url, $0.url) }.forEach { $0.save() }
    }

    private static func contains(_ folder: URL, _ item: URL) -> Bool {
        let folder = folder.standardizedFileURL.path, item = item.standardizedFileURL.path
        return item == folder || item.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    private func check(_ name: String) throws {
        guard !name.contains("/"), !name.hasPrefix(".") else {
            throw Failure(errorDescription: "Names can’t contain “/” or start with a period.")
        }
    }

    // MARK: Searching and jumping

    struct Match: Identifiable, Hashable, Sendable {
        let url: URL
        let line: Int
        let column: Int
        let text: String
        var id: String { "\(url.path):\(line)" }
    }

    /// Lines in the project's text files that contain `query`, ignoring case.
    @concurrent
    nonisolated static func matches(of query: String, in root: URL) async -> [Match] {
        var found: [Match] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        var visited = 0
        while let url = walker?.nextObject() as? URL, found.count < 200, visited < 3000, !Task.isCancelled {
            if ["node_modules", "Pods", "DerivedData", "build"].contains(url.lastPathComponent)
                || ["xcodeproj", "xcworkspace", "xcassets"].contains(url.pathExtension) {
                walker?.skipDescendants()
                continue
            }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true, (values?.fileSize ?? 0) < 1_000_000 else { continue }
            visited += 1
            guard let data = try? Data(contentsOf: url), !data.contains(0),
                  let text = String(data: data, encoding: .utf8) else { continue }
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                guard let range = line.range(of: query, options: .caseInsensitive) else { continue }
                found.append(Match(
                    url: url, line: index + 1, column: line.distance(from: line.startIndex, to: range.lowerBound) + 1,
                    text: String(line.trimmingCharacters(in: .whitespaces).prefix(120))
                ))
                if found.count >= 200 { break }
            }
        }
        return found
    }

    /// Opens a file with the cursor at a line and column, both counted from one.
    func open(_ url: URL, line: Int, column: Int) {
        // The tree spells paths its own way; an already open tab must be found under any spelling.
        let existing = files.first { $0.url.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() }
        open(existing?.url ?? url)
        let file = active
        Task {
            // A new tab's text view needs a moment to be on screen before it can scroll.
            try? await Task.sleep(for: .milliseconds(150))
            file?.textView?.go(toLine: line, column: column)
        }
    }

    /// The checked-out branch, read from `.git/HEAD`.
    static func branch(at folder: URL) -> String? {
        guard let head = try? String(contentsOf: folder.appending(path: ".git/HEAD"), encoding: .utf8) else { return nil }
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.hasPrefix("ref: refs/heads/") ? String(line.dropFirst("ref: refs/heads/".count)) : String(line.prefix(7))
    }
}
