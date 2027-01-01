import Foundation

enum TemplatePlatform: String, CaseIterable, Identifiable {
    case iOS, tvOS, multiplatform

    var id: Self { self }

    var title: String {
        switch self {
        case .iOS: "iOS"
        case .tvOS: "tvOS"
        case .multiplatform: "Multiplatform"
        }
    }
}

enum PackageType: CaseIterable {
    case library, empty, buildToolPlugin, commandPlugin, macro
}

/// Everything EXCode can create. Only listed templates are generated.
enum ProjectTemplate: Hashable {
    case app(TemplatePlatform)
    case appPlayground
    case framework(TemplatePlatform)
    case staticLibrary(TemplatePlatform)
    case commandLineTool
    case package(PackageType)

    static func choices(for platform: TemplatePlatform) -> [ProjectTemplate] {
        switch platform {
        case .iOS: [.app(platform), .appPlayground, .framework(platform), .staticLibrary(platform)]
        case .tvOS: [.app(platform), .framework(platform), .staticLibrary(platform)]
        case .multiplatform: [.app(platform), .framework(platform)]
        }
    }

    static var packageChoices: [ProjectTemplate] { PackageType.allCases.map(ProjectTemplate.package) }

    var title: String {
        switch self {
        case .app: "App"
        case .appPlayground: "App Playground"
        case .framework: "Framework"
        case .staticLibrary: "Static Library"
        case .commandLineTool: "Command Line Tool"
        case .package(.library): "Library"
        case .package(.empty): "Empty"
        case .package(.buildToolPlugin): "Build Tool Plug-in"
        case .package(.commandPlugin): "Command Plug-in"
        case .package(.macro): "Swift Macro"
        }
    }

    var symbol: String {
        switch self {
        case .app: "macwindow"
        case .appPlayground: "swift"
        case .framework: "shippingbox"
        case .staticLibrary: "building.columns"
        case .commandLineTool: "terminal"
        case .package(.library): "building.columns"
        case .package(.empty): "square.dashed"
        case .package(.buildToolPlugin), .package(.commandPlugin): "puzzlepiece.extension"
        case .package(.macro): "gearshape"
        }
    }

    var defaultName: String {
        switch self {
        case .app, .appPlayground: "MyApp"
        case .framework: "MyFramework"
        case .staticLibrary: "MyLibrary"
        case .commandLineTool: "MyTool"
        case .package: "MyPackage"
        }
    }

    var needsIdentifier: Bool {
        switch self {
        case .package: false
        default: true
        }
    }
}

/// The values entered in the new project dialog.
struct ProjectDetails {
    var template: ProjectTemplate
    var productName: String
    var organization = "com.example"

    var name: String { productName.trimmingCharacters(in: .whitespaces) }

    var bundleIdentifier: String {
        "\(organization).\(name.replacing(/[^A-Za-z0-9\-]/, with: "-"))"
    }

    /// The name as a Swift identifier.
    var typeName: String {
        let letters = name.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        return letters.first?.isNumber == true ? "_" + letters : letters
    }

    var isValid: Bool {
        // A package name becomes module names, so it must be an identifier already.
        if case .package = template { return name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil }
        return name.contains(where: { $0.isLetter || $0.isNumber })
            && !name.hasPrefix(".") && !name.contains(where: { "/\"\\$".contains($0) || $0.isNewline })
            && (!template.needsIdentifier || organization.wholeMatch(of: /[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)*/) != nil)
    }
}
