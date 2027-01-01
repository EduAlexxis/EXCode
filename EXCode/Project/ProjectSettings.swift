import UIKit

/// The app target's name, icon, identifier and version, read from and written to the Xcode project.
struct ProjectSettings {
    struct Values: Equatable {
        var displayName = ""
        var bundleID = ""
        var version = ""
        var build = ""
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    let folder: URL
    let targetName: String
    private(set) var values = Values()
    let file: URL
    /// The app target's configurations, and settings as written for them and for the whole project.
    let configurations: [String]
    let settings: [String: Any]
    private let otherConfigurations: [(id: String, bundleID: String)]
    let plist: URL?

    private static var keys: [(path: WritableKeyPath<Values, String>, setting: String, plist: String)] { [
        (\.displayName, "INFOPLIST_KEY_CFBundleDisplayName", "CFBundleDisplayName"),
        (\.bundleID, "PRODUCT_BUNDLE_IDENTIFIER", "CFBundleIdentifier"),
        (\.version, "MARKETING_VERSION", "CFBundleShortVersionString"),
        (\.build, "CURRENT_PROJECT_VERSION", "CFBundleVersion"),
    ] }

    init(projectURL: URL) throws {
        folder = projectURL.pathExtension == "xcodeproj" ? projectURL.deletingLastPathComponent() : projectURL
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard let name = contents.sorted().first(where: { $0.hasSuffix(".xcodeproj") }) else {
            throw Failure(errorDescription: "This folder has no Xcode project.")
        }
        file = folder.appending(path: name).appending(path: "project.pbxproj")
        guard let root = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any],
              let objects = root["objects"] as? [String: [String: Any]]
        else { throw Failure(errorDescription: "The project file couldn’t be read.") }

        func configurationIDs(of object: [String: Any]) -> [String] {
            (object["buildConfigurationList"] as? String).flatMap { objects[$0]?["buildConfigurations"] as? [String] } ?? []
        }
        let targets = objects.values.filter { $0["isa"] as? String == "PBXNativeTarget" }
        guard let app = targets.filter({ $0["productType"] as? String == "com.apple.product-type.application" })
            .min(by: { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") })
        else { throw Failure(errorDescription: "This project has no app target.") }
        targetName = app["name"] as? String ?? ""
        configurations = configurationIDs(of: app)

        let project = objects.values.first { $0["isa"] as? String == "PBXProject" }
        func settings(of ids: [String]) -> [String: Any] {
            let chosen = ids.first { objects[$0]?["name"] as? String == "Debug" } ?? ids.first
            return chosen.flatMap { objects[$0]?["buildSettings"] as? [String: Any] } ?? [:]
        }
        self.settings = settings(of: project.map(configurationIDs) ?? []).merging(settings(of: configurations)) { $1 }
        otherConfigurations = targets.flatMap(configurationIDs).filter { [configurations] in !configurations.contains($0) }
            .compactMap { id in
                ((objects[id]?["buildSettings"] as? [String: Any])?["PRODUCT_BUNDLE_IDENTIFIER"] as? String).map { (id, $0) }
            }
        plist = (self.settings["INFOPLIST_FILE"] as? String).map { [folder] in
            folder.appending(path: $0.replacingOccurrences(of: "$(SRCROOT)/", with: ""))
        }

        let information = plist.flatMap { NSDictionary(contentsOf: $0) as? [String: Any] } ?? [:]
        for key in Self.keys {
            let written = (information[key.plist] as? String).flatMap { $0.contains("$(") ? nil : $0 }
            values[keyPath: key.path] = written ?? self.settings[key.setting] as? String ?? ""
        }
    }

    mutating func save(_ new: Values) throws {
        let bundle = new.bundleID
        guard bundle.wholeMatch(of: /[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/) != nil || bundle == values.bundleID else {
            throw Failure(errorDescription: "A bundle identifier looks like com.name.app: letters, numbers, dashes and dots.")
        }
        var text = try String(contentsOf: file, encoding: .utf8)
        var information = plist.flatMap { NSMutableDictionary(contentsOf: $0) }
        var changesPlist = false
        for key in Self.keys where new[keyPath: key.path] != values[keyPath: key.path] {
            let value = new[keyPath: key.path]
            for id in configurations { text = try Self.set(key.setting, to: value, in: id, of: text) }
            // Extensions are named after their app and have to follow it.
            if key.setting == "PRODUCT_BUNDLE_IDENTIFIER" && !values.bundleID.isEmpty {
                for other in otherConfigurations where other.bundleID.hasPrefix(values.bundleID + ".") {
                    let renamed = value + other.bundleID.dropFirst(values.bundleID.count)
                    text = try Self.set(key.setting, to: renamed, in: other.id, of: text)
                }
            }
            // What an Info.plist spells out wins over the build setting.
            let generated = settings["GENERATE_INFOPLIST_FILE"] as? String == "YES"
            if let written = information?[key.plist] as? String, !written.contains("$(") {
                information?[key.plist] = value
                changesPlist = true
            } else if !generated, information != nil, information?[key.plist] == nil, key.plist == "CFBundleDisplayName" {
                information?[key.plist] = value
                changesPlist = true
            }
        }
        try Data(text.utf8).write(to: file, options: .atomic)
        if changesPlist, let plist, let information {
            try information.write(to: plist)
        }
        information = nil
        values = new
    }

    /// Changes one line of one configuration, leaving the rest of the file as it was.
    static func set(_ key: String, to value: String, in configuration: String, of text: String,
                    removing: Bool = false) throws -> String {
        let id = NSRegularExpression.escapedPattern(for: configuration)
        let block = try Regex("(?m)^[ \\t]*\(id)(?: /\\*[^*]*\\*/)? = \\{")
        guard let start = text.firstMatch(of: block)?.range.upperBound,
              let opening = text.range(of: "buildSettings = {", range: start..<text.endIndex)
        else { throw Failure(errorDescription: "The project file has an unexpected layout.") }
        // The brace that closes buildSettings.
        var depth = 1
        var quoted = false
        var index = opening.upperBound
        while index < text.endIndex {
            let character = text[index]
            if quoted && character == "\\" { index = text.index(after: index) }
            else if character == "\"" { quoted.toggle() }
            else if !quoted && character == "{" { depth += 1 }
            else if !quoted && character == "}" {
                depth -= 1
                if depth == 0 { break }
            }
            index = text.index(after: index)
        }
        let plain = !value.isEmpty && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._/".contains($0)) }
        let written = plain ? value : "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
        let name = key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") } ? key : "\"\(key)\""
        var body = String(text[opening.upperBound..<index])
        let line = try Regex("(^|\\s)\"?\(NSRegularExpression.escapedPattern(for: key))\"? = (\"(?:\\\\.|[^\"\\\\])*\"|[^;]*);")
        if let match = body.firstMatch(of: line) {
            let before = match.output[1].substring ?? ""
            body.replaceSubrange(match.range, with: removing ? "\(before)" : "\(before)\(name) = \(written);")
        } else if !removing {
            body = " \(name) = \(written);" + body
        }
        return String(text[..<opening.upperBound]) + body + String(text[index...])
    }

    // MARK: Icon

    private var iconName: String { settings["ASSETCATALOG_COMPILER_APPICON_NAME"] as? String ?? "AppIcon" }

    /// Icon Composer icons take the place of asset catalog ones, and aren't edited here.
    var usesIconComposer: Bool { Assets.find("\(iconName).icon", in: folder) != nil }

    var icon: UIImage? {
        guard let set = Assets.find("\(iconName).appiconset", in: folder) else { return nil }
        let images = (try? FileManager.default.contentsOfDirectory(at: set, includingPropertiesForKeys: nil)) ?? []
        return images.sorted { $0.path < $1.path }.lazy
            .compactMap { $0.lastPathComponent == "Contents.json" ? nil : UIImage(contentsOfFile: $0.path) }.first
    }

    /// Makes a picture the app's icon, cropped square from its middle.
    func setIcon(_ image: UIImage) throws {
        guard let catalog = Assets.catalog(in: folder) else { throw Failure(errorDescription: "The project has no asset catalog.") }
        let set = Assets.find("\(iconName).appiconset", in: folder) ?? catalog.appending(path: "\(iconName).appiconset")
        try? FileManager.default.removeItem(at: set)
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let side: CGFloat = 1024
        let data = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { _ in
            let scale = side / min(image.size.width, image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2,
                                  width: size.width, height: size.height))
        }
        try data.write(to: set.appending(path: "icon.png"))
        try Assets.write(#"{"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}"#, into: set)
    }
}

/// The project's asset catalog.
enum Assets {
    static func find(_ name: String, in folder: URL) -> URL? {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        var visited = 0
        while let url = walker?.nextObject() as? URL, visited < 3000 {
            visited += 1
            if url.lastPathComponent == name { return url }
            if ["node_modules", "Pods", "DerivedData", "build"].contains(url.lastPathComponent) { walker?.skipDescendants() }
        }
        return nil
    }

    static func catalog(in folder: URL) -> URL? {
        find("Assets.xcassets", in: folder)
    }

    static func write(_ contents: String, into folder: URL) throws {
        try Data(contents.utf8).write(to: folder.appending(path: "Contents.json"))
    }

    /// Adds a picture under a free name, which is what `Image("…")` then takes.
    @discardableResult
    static func add(_ image: UIImage, named: String = "Image", to catalog: URL) throws -> String {
        var name = named
        var number = 2
        while FileManager.default.fileExists(atPath: catalog.appending(path: "\(name).imageset").path) {
            name = "\(named) \(number)"
            number += 1
        }
        // Redrawn so that the photo's rotation is part of the pixels.
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let data = UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in image.draw(at: .zero) }
        let set = catalog.appending(path: "\(name).imageset")
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        try data.write(to: set.appending(path: "image.png"))
        try write(#"{"images":[{"filename":"image.png","idiom":"universal"}],"info":{"author":"xcode","version":1}}"#, into: set)
        return name
    }
}
