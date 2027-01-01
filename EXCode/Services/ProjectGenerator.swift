import Perception
import Foundation

/// Writes new projects to disk.
enum ProjectGenerator {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// What an Xcode target builds.
    private struct Product {
        var type: String
        var fileType: String
        var fileName: String
        var platformSettings: String
        var targetSettings: String
    }

    /// Returns the new folder. Never writes over something that already exists.
    static func create(_ details: ProjectDetails, in parent: URL) throws -> URL {
        guard details.isValid else { throw Failure(errorDescription: "Check the name and identifier.") }
        let suffix = switch details.template {
        case .appPlayground: ".swiftpm"
        default: ""
        }
        let folder = parent.appending(path: details.name + suffix, directoryHint: .isDirectory)
        let files = FileManager.default
        guard !files.fileExists(atPath: folder.path) else {
            throw Failure(errorDescription: "“\(folder.lastPathComponent)” already exists there.")
        }

        do {
            for (path, text) in contents(for: details) {
                let url = folder.appending(path: path)
                try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
        } catch {
            // Safe: this folder didn't exist before.
            try? files.removeItem(at: folder)
            throw error
        }
        return folder
    }

    private static func contents(for details: ProjectDetails) -> [String: String] {
        let name = details.name
        switch details.template {
        case .app(let platform):
            return xcodeProject(details, sources: appSources(details, platform: platform), product: app(details, platform))
        case .framework(let platform):
            return xcodeProject(details, sources: librarySources(details), product: library(details, platform, isFramework: true))
        case .staticLibrary(let platform):
            return xcodeProject(details, sources: librarySources(details), product: library(details, platform, isFramework: false))
        case .commandLineTool:
            let source = """
                import Foundation

                print("Hello, World!")

                """
            return xcodeProject(details, sources: ["main.swift": source], product: Product(
                type: "com.apple.product-type.tool", fileType: "compiled.mach-o.executable", fileName: name,
                platformSettings: "MACOSX_DEPLOYMENT_TARGET = 26.0; SDKROOT = macosx;",
                targetSettings: #"CODE_SIGN_STYLE = Automatic; PRODUCT_NAME = "$(TARGET_NAME)"; SWIFT_VERSION = 5.0;"#
            ))
        case .appPlayground:
            return appPlayground(details)
        case .package(let type):
            var files: [String: String] = [:]
            for (path, text) in PackageFiles.files(for: type) {
                files[path.replacingOccurrences(of: "Sample", with: name)] = text.replacingOccurrences(of: "Sample", with: name)
            }
            return files
        }
    }

    private static func xcodeProject(_ details: ProjectDetails, sources: [String: String], product: Product) -> [String: String] {
        let name = details.name
        var files = ["\(name).xcodeproj/project.pbxproj": project(name: name, product: product)]
        for (path, text) in sources { files["\(name)/\(path)"] = text }
        return files
    }

    private static func appSources(_ details: ProjectDetails, platform: TemplatePlatform) -> [String: String] {
        let typeName = details.typeName
        var files = [
            "\(typeName)App.swift": """
                import SwiftUI

                @main
                struct \(typeName)App: App {
                    var body: some Scene {
                        WindowGroup {
                            ContentView()
                        }
                    }
                }

                """,
            "ContentView.swift": contentView,
            "Assets.xcassets/Contents.json": #"{"info":{"author":"xcode","version":1}}"#,
            "Assets.xcassets/AccentColor.colorset/Contents.json":
                #"{"colors":[{"idiom":"universal"}],"info":{"author":"xcode","version":1}}"#,
        ]
        // tvOS icons use a different, layered format; Xcode can add one later.
        if platform != .tvOS {
            files["Assets.xcassets/AppIcon.appiconset/Contents.json"] =
                #"{"images":[{"idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}"#
        }
        return files
    }

    private static let contentView = """
        import SwiftUI

        struct ContentView: View {
            var body: some View {
                VStack {
                    Image(systemName: "globe")
                        .imageScale(.large)
                        .foregroundStyle(.tint)
                    Text("Hello, world!")
                }
                .padding()
            }
        }

        #Preview {
            ContentView()
        }

        """

    private static func librarySources(_ details: ProjectDetails) -> [String: String] {
        ["\(details.typeName).swift": """
            import Foundation

            public struct \(details.typeName) {
                public init() {}
            }

            """]
    }

    private static func platformSettings(_ platform: TemplatePlatform) -> String {
        switch platform {
        case .iOS: "IPHONEOS_DEPLOYMENT_TARGET = \(deploymentVersion); SDKROOT = iphoneos;"
        case .tvOS: "TVOS_DEPLOYMENT_TARGET = 26.0; SDKROOT = appletvos;"
        case .multiplatform:
            #"IPHONEOS_DEPLOYMENT_TARGET = \#(deploymentVersion); MACOSX_DEPLOYMENT_TARGET = 26.0; SDKROOT = auto; SUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx";"#
        }
    }

    private static func deviceFamily(_ platform: TemplatePlatform) -> String {
        platform == .tvOS ? "3" : "1,2"
    }

    private static func app(_ details: ProjectDetails, _ platform: TemplatePlatform) -> Product {
        var settings = """
            ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor; CODE_SIGN_STYLE = Automatic; \
            CURRENT_PROJECT_VERSION = 1; GENERATE_INFOPLIST_FILE = YES; MARKETING_VERSION = 1.0; \
            INFOPLIST_KEY_UILaunchScreen_Generation = YES; PRODUCT_BUNDLE_IDENTIFIER = "\(details.bundleIdentifier)"; \
            PRODUCT_NAME = "$(TARGET_NAME)"; SWIFT_VERSION = 5.0; TARGETED_DEVICE_FAMILY = "\(deviceFamily(platform))";
            """
        if platform != .tvOS {
            settings += """
                 ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon; INFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES; \
                INFOPLIST_KEY_UISupportedInterfaceOrientations = "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight";
                """
        }
        return Product(
            type: "com.apple.product-type.application", fileType: "wrapper.application",
            fileName: "\(details.name).app", platformSettings: platformSettings(platform), targetSettings: settings
        )
    }

    private static func library(_ details: ProjectDetails, _ platform: TemplatePlatform, isFramework: Bool) -> Product {
        var settings = """
            CODE_SIGN_STYLE = Automatic; PRODUCT_NAME = "$(TARGET_NAME)"; SKIP_INSTALL = YES; SWIFT_VERSION = 5.0; \
            TARGETED_DEVICE_FAMILY = "\(deviceFamily(platform))";
            """
        if isFramework {
            settings += """
                 CURRENT_PROJECT_VERSION = 1; DEFINES_MODULE = YES; GENERATE_INFOPLIST_FILE = YES; MARKETING_VERSION = 1.0; \
                PRODUCT_BUNDLE_IDENTIFIER = "\(details.bundleIdentifier)";
                """
        }
        return Product(
            type: isFramework ? "com.apple.product-type.framework" : "com.apple.product-type.library.static",
            fileType: isFramework ? "wrapper.framework" : "archive.ar",
            fileName: isFramework ? "\(details.name).framework" : "lib\(details.name).a",
            platformSettings: platformSettings(platform), targetSettings: settings
        )
    }

    private static func appPlayground(_ details: ProjectDetails) -> [String: String] {
        let name = details.name
        return [
            "Package.swift": """
                // swift-tools-version: 6.0
                import PackageDescription
                import AppleProductTypes

                let package = Package(
                    name: "\(name)",
                    platforms: [.iOS("18.0")],
                    products: [
                        .iOSApplication(
                            name: "\(name)",
                            targets: ["AppModule"],
                            bundleIdentifier: "\(details.bundleIdentifier)",
                            displayVersion: "1.0",
                            bundleVersion: "1",
                            appIcon: .placeholder(icon: .star),
                            accentColor: .presetColor(.blue),
                            supportedDeviceFamilies: [.pad, .phone],
                            supportedInterfaceOrientations: [
                                .portrait,
                                .landscapeRight,
                                .landscapeLeft,
                                .portraitUpsideDown(.when(deviceFamilies: [.pad]))
                            ]
                        )
                    ],
                    targets: [
                        .executableTarget(name: "AppModule", path: ".")
                    ]
                )

                """,
            "MyApp.swift": """
                import SwiftUI

                @main
                struct MyApp: App {
                    var body: some Scene {
                        WindowGroup {
                            ContentView()
                        }
                    }
                }

                """,
            "ContentView.swift": contentView,
        ]
    }

    /// Uses a synchronized folder group, so new source files join the target automatically.
    private static func project(name: String, product: Product) -> String {
        """
        // !$*UTF8*$!
        {
        archiveVersion = 1;
        classes = {};
        objectVersion = 77;
        objects = {
        A00000000000000000000001 = {isa = PBXProject; attributes = {BuildIndependentTargetsInParallel = 1;}; buildConfigurationList = A00000000000000000000002; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base); mainGroup = A00000000000000000000003; minimizedProjectReferenceProxies = 1; preferredProjectObjectVersion = 77; productRefGroup = A00000000000000000000004; projectDirPath = ""; projectRoot = ""; targets = (A00000000000000000000005); };
        A00000000000000000000003 = {isa = PBXGroup; children = (A00000000000000000000006, A00000000000000000000004); sourceTree = "<group>"; };
        A00000000000000000000004 = {isa = PBXGroup; children = (A00000000000000000000007); name = Products; sourceTree = "<group>"; };
        A00000000000000000000006 = {isa = PBXFileSystemSynchronizedRootGroup; path = "\(name)"; sourceTree = "<group>"; };
        A00000000000000000000007 = {isa = PBXFileReference; explicitFileType = "\(product.fileType)"; includeInIndex = 0; path = "\(product.fileName)"; sourceTree = BUILT_PRODUCTS_DIR; };
        A00000000000000000000005 = {isa = PBXNativeTarget; buildConfigurationList = A00000000000000000000008; buildPhases = (A00000000000000000000009, A0000000000000000000000A, A0000000000000000000000B); buildRules = (); dependencies = (); fileSystemSynchronizedGroups = (A00000000000000000000006); name = "\(name)"; productName = "\(name)"; productReference = A00000000000000000000007; productType = "\(product.type)"; };
        A00000000000000000000009 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
        A0000000000000000000000A = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
        A0000000000000000000000B = {isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
        A0000000000000000000000C = {isa = XCBuildConfiguration; buildSettings = {ALWAYS_SEARCH_USER_PATHS = NO; \(product.platformSettings) SWIFT_OPTIMIZATION_LEVEL = "-Onone"; ONLY_ACTIVE_ARCH = YES;}; name = Debug; };
        A0000000000000000000000D = {isa = XCBuildConfiguration; buildSettings = {ALWAYS_SEARCH_USER_PATHS = NO; \(product.platformSettings) SWIFT_COMPILATION_MODE = wholemodule;}; name = Release; };
        A0000000000000000000000E = {isa = XCBuildConfiguration; buildSettings = {\(product.targetSettings)}; name = Debug; };
        A0000000000000000000000F = {isa = XCBuildConfiguration; buildSettings = {\(product.targetSettings)}; name = Release; };
        A00000000000000000000002 = {isa = XCConfigurationList; buildConfigurations = (A0000000000000000000000C, A0000000000000000000000D); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
        A00000000000000000000008 = {isa = XCConfigurationList; buildConfigurations = (A0000000000000000000000E, A0000000000000000000000F); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
        };
        rootObject = A00000000000000000000001;
        }

        """
    }
}
