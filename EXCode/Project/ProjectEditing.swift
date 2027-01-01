import Foundation

/// The rest of what Xcode's target editor changes: any build setting, Info.plist entries, capabilities and frameworks.
/// Each change is written at once. Read the project again afterwards.
extension ProjectSettings {
    private func objects() throws -> [String: [String: Any]] {
        guard let root = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any],
              let objects = root["objects"] as? [String: [String: Any]]
        else { throw Failure(errorDescription: "The project file couldn’t be read.") }
        return objects
    }

    /// Never leaves behind a project file that can't be read.
    private func write(_ text: String) throws {
        _ = try PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil)
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    // MARK: Build settings

    struct Configuration: Identifiable, Hashable {
        let id: String
        let name: String
    }

    func appConfigurations() -> [Configuration] {
        let objects = (try? objects()) ?? [:]
        return configurations.compactMap { id in (objects[id]?["name"] as? String).map { Configuration(id: id, name: $0) } }
    }

    private static func words(_ value: Any) -> String {
        (value as? [Any])?.map { "\($0)" }.joined(separator: " ") ?? "\(value)"
    }

    /// Every setting written for the app, the project's own included, as one configuration ends up with them.
    func buildSettings(in configuration: String) -> [String: String] {
        guard let objects = try? objects(), let name = objects[configuration]?["name"] as? String else { return [:] }
        var found: [String: Any] = [:]
        if let project = objects.values.first(where: { $0["isa"] as? String == "PBXProject" }),
           let list = project["buildConfigurationList"] as? String,
           let ids = objects[list]?["buildConfigurations"] as? [String],
           let same = ids.first(where: { objects[$0]?["name"] as? String == name }) {
            found = objects[same]?["buildSettings"] as? [String: Any] ?? [:]
        }
        found.merge(objects[configuration]?["buildSettings"] as? [String: Any] ?? [:]) { $1 }
        return found.mapValues(Self.words)
    }

    /// Writes a setting into the app's configurations, all of them unless one is named. Nil takes it out.
    func setBuildSetting(_ key: String, to value: String?, in configuration: String? = nil) throws {
        var text = try String(contentsOf: file, encoding: .utf8)
        for id in configuration.map({ [$0] }) ?? configurations {
            text = try Self.set(key, to: value ?? "", in: id, of: text, removing: value == nil)
        }
        try write(text)
    }

    private func setting(_ key: String) -> String? { settings[key].map(Self.words) }

    // MARK: Info.plist

    private var generatesPlist: Bool { setting("GENERATE_INFOPLIST_FILE") == "YES" }

    private var plistContents: [String: Any] {
        plist.flatMap { NSDictionary(contentsOf: $0) as? [String: Any] } ?? [:]
    }

    func info(_ key: String) -> Any? {
        plistContents[key] ?? (generatesPlist ? setting("INFOPLIST_KEY_\(key)") : nil)
    }

    /// The entries of the project's own Info.plist file.
    func customInfo() -> [(key: String, value: String)] {
        plistContents.map { ($0.key, Self.describe($0.value)) }.sorted { $0.key < $1.key }
    }

    private static func describe(_ value: Any) -> String {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): number.boolValue ? "YES" : "NO"
        case let list as [Any]: list.map(describe).joined(separator: ", ")
        case is [String: Any]: "(dictionary)"
        default: "\(value)"
        }
    }

    /// A permission message goes into the build settings when Xcode writes the Info.plist itself, and into the
    /// project's Info.plist file otherwise. Nil takes the entry out.
    func setInfo(_ key: String, to value: Any?) throws {
        let isGeneratable = key.hasSuffix("UsageDescription") || key == "CFBundleDisplayName"
        if generatesPlist && isGeneratable && plistContents[key] == nil {
            try setBuildSetting("INFOPLIST_KEY_\(key)", to: value as? String)
            return
        }
        if setting("INFOPLIST_KEY_\(key)") != nil { try setBuildSetting("INFOPLIST_KEY_\(key)", to: nil) }
        try editPlist(plist, setting: "INFOPLIST_FILE", name: "\(targetName)-Info.plist") { $0[key] = value }
    }

    /// Changes a property list the build reads, making it and pointing the build at it first if there is none.
    private func editPlist(_ existing: URL?, setting: String, name: String, change: (inout [String: Any]) -> Void) throws {
        let url = existing ?? folder.appending(path: name)
        var contents = NSDictionary(contentsOf: url) as? [String: Any] ?? [:]
        change(&contents)
        // Nothing to take out of a file that isn't there.
        if existing == nil && contents.isEmpty { return }
        let data = try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
        if existing == nil { try setBuildSetting(setting, to: name) }
    }

    // MARK: Orientations

    static let orientations = [
        ("Portrait", "UIInterfaceOrientationPortrait"), ("Upside Down", "UIInterfaceOrientationPortraitUpsideDown"),
        ("Landscape Left", "UIInterfaceOrientationLandscapeLeft"), ("Landscape Right", "UIInterfaceOrientationLandscapeRight"),
    ]

    func orientations(iPad: Bool) -> Set<String> {
        let key = "UISupportedInterfaceOrientations"
        if let list = (iPad ? plistContents["\(key)~ipad"] : nil) ?? plistContents[key], let list = list as? [String] {
            return Set(list)
        }
        let written = setting("INFOPLIST_KEY_\(key)_\(iPad ? "iPad" : "iPhone")") ?? setting("INFOPLIST_KEY_\(key)") ?? ""
        return Set(written.split(separator: " ").map(String.init))
    }

    func setOrientations(_ chosen: Set<String>, iPad: Bool) throws {
        let key = "UISupportedInterfaceOrientations"
        let ordered = Self.orientations.map(\.1).filter(chosen.contains)
        if plistContents[key] != nil || plistContents["\(key)~ipad"] != nil {
            try editPlist(plist, setting: "INFOPLIST_FILE", name: "") { contents in
                if contents["\(key)~ipad"] == nil { contents["\(key)~ipad"] = contents[key] }
                contents[iPad ? "\(key)~ipad" : key] = ordered
            }
            return
        }
        // Each kind of device gets its own, so the other keeps what it had.
        let other = orientations(iPad: !iPad)
        let otherOrdered = Self.orientations.map(\.1).filter(other.contains)
        try setBuildSetting("INFOPLIST_KEY_\(key)", to: nil)
        try setBuildSetting("INFOPLIST_KEY_\(key)_\(iPad ? "iPad" : "iPhone")", to: ordered.joined(separator: " "))
        try setBuildSetting("INFOPLIST_KEY_\(key)_\(iPad ? "iPhone" : "iPad")", to: otherOrdered.joined(separator: " "))
    }

    // MARK: Capabilities

    private var entitlementsFile: URL? {
        setting("CODE_SIGN_ENTITLEMENTS").map { folder.appending(path: $0.replacingOccurrences(of: "$(SRCROOT)/", with: "")) }
    }

    var entitlements: [String: Any] {
        entitlementsFile.flatMap { NSDictionary(contentsOf: $0) as? [String: Any] } ?? [:]
    }

    func setEntitlements(_ values: [String: Any?]) throws {
        try editPlist(entitlementsFile, setting: "CODE_SIGN_ENTITLEMENTS", name: "\(targetName).entitlements") { contents in
            for (key, value) in values { contents[key] = value }
        }
    }

    var backgroundModes: Set<String> { Set(plistContents["UIBackgroundModes"] as? [String] ?? []) }

    func setBackgroundModes(_ modes: Set<String>) throws {
        try setInfo("UIBackgroundModes", to: modes.isEmpty ? nil : modes.sorted())
    }

    // MARK: Frameworks

    struct Framework: Identifiable, Hashable {
        /// The build file that links it.
        let id: String
        let name: String
        let reference: String
        let isSystem: Bool
        var isEmbedded: Bool
    }

    private func buildPhase(_ isa: String, in objects: [String: [String: Any]], where matches: ([String: Any]) -> Bool = { _ in true }) throws -> String? {
        let target = try SwiftPackages.appTarget(in: objects)
        return (target.object["buildPhases"] as? [String] ?? []).first { id in
            objects[id].map { $0["isa"] as? String == isa && matches($0) } ?? false
        }
    }

    private static func isEmbedPhase(_ phase: [String: Any]) -> Bool { "\(phase["dstSubfolderSpec"] ?? "")" == "10" }

    func frameworks() throws -> [Framework] {
        let objects = try objects()
        func files(of phase: String?) -> [String] { phase.flatMap { objects[$0]?["files"] as? [String] } ?? [] }
        let embedded = Set(files(of: try buildPhase("PBXCopyFilesBuildPhase", in: objects, where: Self.isEmbedPhase))
            .compactMap { objects[$0]?["fileRef"] as? String })
        return files(of: try buildPhase("PBXFrameworksBuildPhase", in: objects)).compactMap { id in
            guard let reference = objects[id]?["fileRef"] as? String, let file = objects[reference],
                  let path = file["path"] as? String else { return nil }
            return Framework(id: id, name: (path as NSString).lastPathComponent, reference: reference,
                             isSystem: file["sourceTree"] as? String == "SDKROOT", isEmbedded: embedded.contains(reference))
        }.sorted { $0.name < $1.name }
    }

    /// Links a framework: one of the system's, by name, or one inside the project folder, by its path there.
    func addFramework(_ nameOrPath: String, isSystem: Bool, embed: Bool) throws {
        let objects = try objects()
        let name = (nameOrPath as NSString).lastPathComponent
        guard try !frameworks().contains(where: { $0.name == name }) else {
            throw Failure(errorDescription: "\(name) is already in the project.")
        }
        let target = try SwiftPackages.appTarget(in: objects)
        guard let project = objects.values.first(where: { $0["isa"] as? String == "PBXProject" }),
              let mainGroup = project["mainGroup"] as? String
        else { throw Failure(errorDescription: "The project file couldn’t be read.") }

        var added: [String] = []
        let reference = SwiftPackages.identifier(), buildFile = SwiftPackages.identifier()
        let path = isSystem ? "System/Library/Frameworks/\(name)" : nameOrPath
        let kind = name.hasSuffix(".xcframework") ? "wrapper.xcframework"
            : name.hasSuffix(".a") ? "archive.ar" : "wrapper.framework"
        added.append("\(reference) = {isa = PBXFileReference; lastKnownFileType = \(kind); name = \(SwiftPackages.quoted(name)); path = \(SwiftPackages.quoted(path)); sourceTree = \(isSystem ? "SDKROOT" : "SOURCE_ROOT"); };")
        added.append("\(buildFile) = {isa = PBXBuildFile; fileRef = \(reference); };")

        var newPhases: [String] = []
        func phase(_ existing: String?, _ text: (String) -> String) -> String {
            if let existing { return existing }
            let id = SwiftPackages.identifier()
            added.append(text(id))
            newPhases.append(id)
            return id
        }
        let linking = phase(try buildPhase("PBXFrameworksBuildPhase", in: objects)) {
            "\($0) = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };"
        }
        var embedding: (phase: String, file: String)?
        if embed && !isSystem {
            let file = SwiftPackages.identifier()
            added.append("\(file) = {isa = PBXBuildFile; fileRef = \(reference); settings = {ATTRIBUTES = (CodeSignOnCopy, RemoveHeadersOnCopy, ); }; };")
            let copying = phase(try buildPhase("PBXCopyFilesBuildPhase", in: objects, where: Self.isEmbedPhase)) {
                "\($0) = {isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = \"\"; dstSubfolderSpec = 10; files = (); name = \"Embed Frameworks\"; runOnlyForDeploymentPostprocessing = 0; };"
            }
            embedding = (copying, file)
        }

        var text = try String(contentsOf: self.file, encoding: .utf8)
        guard let start = text.range(of: "objects = {") else {
            throw Failure(errorDescription: "The project file has an unexpected layout.")
        }
        text.insert(contentsOf: "\n" + added.joined(separator: "\n"), at: start.upperBound)
        if !newPhases.isEmpty { text = try SwiftPackages.append(newPhases, to: "buildPhases", of: target.id, in: text) }
        text = try SwiftPackages.append([buildFile], to: "files", of: linking, in: text)
        if let embedding { text = try SwiftPackages.append([embedding.file], to: "files", of: embedding.phase, in: text) }
        text = try SwiftPackages.append([reference], to: "children", of: mainGroup, in: text)
        // A framework of the project's own has to be found when linking.
        if !isSystem {
            let directory = (nameOrPath as NSString).deletingLastPathComponent
            let search = directory.isEmpty ? "$(PROJECT_DIR)" : "$(PROJECT_DIR)/\(directory)"
            try write(text)
            var paths = setting("FRAMEWORK_SEARCH_PATHS") ?? "$(inherited)"
            if !paths.contains(search) { paths += " \"\(search)\"" }
            try setBuildSetting("FRAMEWORK_SEARCH_PATHS", to: paths)
            return
        }
        try write(text)
    }

    func removeFramework(_ framework: Framework) throws {
        let objects = try objects()
        let files = objects.filter { $0.value["fileRef"] as? String == framework.reference }.map(\.key)
        var text = try String(contentsOf: file, encoding: .utf8)
        for id in files + [framework.reference] {
            if let block = SwiftPackages.block(of: id, in: text) {
                var end = text.index(after: block.closing)
                if end < text.endIndex && text[end] == ";" { end = text.index(after: end) }
                if end < text.endIndex && text[end] == "\n" { end = text.index(after: end) }
                text.removeSubrange(block.start..<end)
            }
            text = text.replacingOccurrences(of: "[ \\t]*\(id)(?: /\\*[^\\n]*?\\*/)?,[ \\t]*\\n?", with: "",
                                             options: .regularExpression)
        }
        try write(text)
    }

    /// Frameworks and libraries lying in the project folder.
    func localFrameworks() -> [String] {
        let walker = FileManager.default.enumerator(atPath: folder.path)
        var found: [String] = []
        var visited = 0
        while let path = walker?.nextObject() as? String, visited < 3000 {
            visited += 1
            let name = (path as NSString).lastPathComponent
            if [".build", "build", "DerivedData", ".git", "Pods"].contains(name) { walker?.skipDescendants() }
            if [".framework", ".xcframework", ".a"].contains(where: name.hasSuffix) {
                found.append(path)
                walker?.skipDescendants()
            }
        }
        return found.sorted()
    }
}
