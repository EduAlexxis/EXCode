// Generated from `swift package init` (Swift 6.4). "Sample" stands for the package name.

enum PackageFiles {
    static func files(for type: PackageType) -> [String: String] {
        switch type {
        case .library: [
            "Package.swift": ##"""
                // swift-tools-version: 6.4
                // The swift-tools-version declares the minimum version of Swift required to build this package.

                import PackageDescription

                let package = Package(
                    name: "Sample",
                    products: [
                        // Products define the executables and libraries a package produces, making them visible to other packages.
                        .library(
                            name: "Sample",
                            targets: ["Sample"]
                        ),
                    ],
                    targets: [
                        // Targets are the basic building blocks of a package, defining a module or a test suite.
                        // Targets can depend on other targets in this package and products from dependencies.
                        .target(
                            name: "Sample",
                            swiftSettings: [
                                .enableUpcomingFeature("ApproachableConcurrency"),
                            ],
                        ),
                        .testTarget(
                            name: "SampleTests",
                            dependencies: ["Sample"],
                            swiftSettings: [
                                .enableUpcomingFeature("ApproachableConcurrency"),
                            ],
                        ),
                    ]
                )

                """##,
            "Sources/Sample/Sample.swift": ##"""
                // The Swift Programming Language
                // https://docs.swift.org/swift-book
                public func hello() {
                    print("Hello, world!")
                }

                """##,
            "Tests/SampleTests/SampleTests.swift": ##"""
                import Testing
                @testable import Sample

                @Test func example() async throws {
                    // Write your test here and use APIs like `#expect(...)` to check expected conditions.
                    // Swift Testing Documentation
                    // https://developer.apple.com/documentation/testing
                }

                """##,
        ]
        case .empty: [
            "Package.swift": ##"""
                // swift-tools-version: 6.4
                // The swift-tools-version declares the minimum version of Swift required to build this package.

                import PackageDescription

                let package = Package(
                    name: "Sample"
                )

                """##,
        ]
        case .buildToolPlugin: [
            "Package.swift": ##"""
                // swift-tools-version: 6.4
                // The swift-tools-version declares the minimum version of Swift required to build this package.

                import PackageDescription

                let package = Package(
                    name: "Sample",
                    products: [
                        // Products can be used to vend plugins, making them visible to other packages.
                        .plugin(
                            name: "Sample",
                            targets: ["Sample"]
                        ),
                    ],
                    targets: [
                        // Targets are the basic building blocks of a package, defining a module or a test suite.
                        // Targets can depend on other targets in this package and products from dependencies.
                        .plugin(
                            name: "Sample",
                            capability: .buildTool()
                        ),
                    ]
                )

                """##,
            "Plugins/Sample.swift": ##"""
                import PackagePlugin
                import struct Foundation.URL

                @main
                struct Sample: BuildToolPlugin {
                    /// Entry point for creating build commands for targets in Swift packages.
                    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
                        // This plugin only runs for package targets that can have source files.
                        guard let sourceFiles = target.sourceModule?.sourceFiles else { return [] }

                        // Find the code generator tool to run (replace this with the actual one).
                        let generatorTool = try context.tool(named: "my-code-generator")

                        // Construct a build command for each source file with a particular suffix.
                        return sourceFiles.map(\.url).compactMap {
                            createBuildCommand(for: $0, in: context.pluginWorkDirectoryURL, with: generatorTool.url)
                        }
                    }
                }

                #if canImport(XcodeProjectPlugin)
                import XcodeProjectPlugin

                extension Sample: XcodeBuildToolPlugin {
                    // Entry point for creating build commands for targets in Xcode projects.
                    func createBuildCommands(context: XcodePluginContext, target: XcodeTarget) throws -> [Command] {
                        // Find the code generator tool to run (replace this with the actual one).
                        let generatorTool = try context.tool(named: "my-code-generator")

                        // Construct a build command for each source file with a particular suffix.
                        return target.inputFiles.map(\.url).compactMap {
                            createBuildCommand(for: $0, in: context.pluginWorkDirectoryURL, with: generatorTool.url)
                        }
                    }
                }

                #endif

                extension Sample {
                    /// Shared function that returns a configured build command if the input files is one that should be processed.
                    func createBuildCommand(for inputPath: URL, in outputDirectoryPath: URL, with generatorToolPath: URL) -> Command? {
                        // Skip any file that doesn't have the extension we're looking for (replace this with the actual one).
                        guard inputPath.pathExtension == "my-input-suffix" else { return .none }

                        // Return a command that will run during the build to generate the output file.
                        let inputName = inputPath.lastPathComponent
                        let outputName = inputPath.deletingPathExtension().lastPathComponent + ".swift"
                        let outputPath = outputDirectoryPath.appendingPathComponent(outputName)
                        return .buildCommand(
                            displayName: "Generating \(outputName) from \(inputName)",
                            executable: generatorToolPath,
                            arguments: ["\(inputPath)", "-o", "\(outputPath)"],
                            inputFiles: [inputPath],
                            outputFiles: [outputPath]
                        )
                    }
                }

                """##,
        ]
        case .commandPlugin: [
            "Package.swift": ##"""
                // swift-tools-version: 6.4
                // The swift-tools-version declares the minimum version of Swift required to build this package.

                import PackageDescription

                let package = Package(
                    name: "Sample",
                    products: [
                        // Products can be used to vend plugins, making them visible to other packages.
                        .plugin(
                            name: "Sample",
                            targets: ["Sample"]
                        ),
                    ],
                    targets: [
                        // Targets are the basic building blocks of a package, defining a module or a test suite.
                        // Targets can depend on other targets in this package and products from dependencies.
                        .plugin(
                            name: "Sample",
                            capability: .command(intent: .custom(
                                verb: "Sample",
                                description: "prints hello world"
                            ))
                        ),
                    ]
                )

                """##,
            "Plugins/Sample.swift": ##"""
                import PackagePlugin
                import struct Foundation.URL

                @main
                struct Sample: CommandPlugin {
                    // Entry point for command plugins applied to Swift Packages.
                    func performCommand(context: PluginContext, arguments: [String]) async throws {
                        print("Hello, World!")
                    }
                }

                #if canImport(XcodeProjectPlugin)
                import XcodeProjectPlugin

                extension Sample: XcodeCommandPlugin {
                    // Entry point for command plugins applied to Xcode projects.
                    func performCommand(context: XcodePluginContext, arguments: [String]) throws {
                        print("Hello, World!")
                    }
                }

                #endif

                """##,
        ]
        case .macro: [
            "Package.swift": ##"""
                // swift-tools-version: 6.4
                // The swift-tools-version declares the minimum version of Swift required to build this package.

                import PackageDescription
                import CompilerPluginSupport

                let package = Package(
                    name: "Sample",
                    platforms: [.macOS(.v10_15), .iOS(.v13), .tvOS(.v13), .watchOS(.v6), .macCatalyst(.v13)],
                    products: [
                        // Products define the executables and libraries a package produces, making them visible to other packages.
                        .library(
                            name: "Sample",
                            targets: ["Sample"]
                        ),
                        .executable(
                            name: "SampleClient",
                            targets: ["SampleClient"]
                        ),
                    ],
                    dependencies: [
                        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "604.0.0-latest"),
                    ],
                    targets: [
                        // Targets are the basic building blocks of a package, defining a module or a test suite.
                        // Targets can depend on other targets in this package and products from dependencies.
                        // Macro implementation that performs the source transformation of a macro.
                        .macro(
                            name: "SampleMacros",
                            dependencies: [
                                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                                .product(name: "SwiftCompilerPlugin", package: "swift-syntax")
                            ]
                        ),

                        // Library that exposes a macro as part of its API, which is used in client programs.
                        .target(
                            name: "Sample", 
                            dependencies: ["SampleMacros"],
                            swiftSettings: [
                                .enableUpcomingFeature("ApproachableConcurrency"),
                            ],
                        ),

                        // A client of the library, which is able to use the macro in its own code.
                        .executableTarget(
                            name: "SampleClient", 
                            dependencies: ["Sample"],
                            swiftSettings: [
                                .enableUpcomingFeature("ApproachableConcurrency"),
                            ],
                        ),

                        // A test target used to develop the macro implementation.
                        .testTarget(
                            name: "SampleTests",
                            dependencies: [
                                "SampleMacros",
                                .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax"),
                            ],
                            swiftSettings: [
                                .enableUpcomingFeature("ApproachableConcurrency"),
                            ],
                        ),
                    ]
                )

                """##,
            "Sources/Sample/Sample.swift": ##"""
                // The Swift Programming Language
                // https://docs.swift.org/swift-book

                /// A macro that produces both a value and a string containing the
                /// source code that generated the value. For example,
                ///
                ///     #stringify(x + y)
                ///
                /// produces a tuple `(x + y, "x + y")`.
                @freestanding(expression)
                public macro stringify<T>(_ value: T) -> (T, String) = #externalMacro(module: "SampleMacros", type: "StringifyMacro")

                """##,
            "Sources/SampleClient/main.swift": ##"""
                import Sample

                let a = 17
                let b = 25

                let (result, code) = #stringify(a + b)

                print("The value \(result) was produced by the code \"\(code)\"")

                """##,
            "Sources/SampleMacros/SampleMacro.swift": ##"""
                import SwiftCompilerPlugin
                import SwiftSyntax
                import SwiftSyntaxBuilder
                import SwiftSyntaxMacros

                /// Implementation of the `stringify` macro, which takes an expression
                /// of any type and produces a tuple containing the value of that expression
                /// and the source code that produced the value. For example
                ///
                ///     #stringify(x + y)
                ///
                ///  will expand to
                ///
                ///     (x + y, "x + y")
                public struct StringifyMacro: ExpressionMacro {
                    public static func expansion(
                        of node: some FreestandingMacroExpansionSyntax,
                        in context: some MacroExpansionContext
                    ) -> ExprSyntax {
                        guard let argument = node.arguments.first?.expression else {
                            fatalError("compiler bug: the macro does not have any arguments")
                        }

                        return "(\(argument), \(literal: argument.description))"
                    }
                }

                @main
                struct SamplePlugin: CompilerPlugin {
                    let providingMacros: [Macro.Type] = [
                        StringifyMacro.self,
                    ]
                }

                """##,
            "Tests/SampleTests/SampleTests.swift": ##"""
                import SwiftSyntax
                import SwiftSyntaxBuilder
                import SwiftSyntaxMacros
                import SwiftSyntaxMacrosTestSupport
                import XCTest

                // Macro implementations build for the host, so the corresponding module is not available when cross-compiling. Cross-compiled tests may still make use of the macro itself in end-to-end tests.
                #if canImport(SampleMacros)
                import SampleMacros

                let testMacros: [String: Macro.Type] = [
                    "stringify": StringifyMacro.self,
                ]
                #endif

                final class SampleTests: XCTestCase {
                    func testMacro() throws {
                        #if canImport(SampleMacros)
                        assertMacroExpansion(
                            """
                            #stringify(a + b)
                            """,
                            expandedSource: """
                            (a + b, "a + b")
                            """,
                            macros: testMacros
                        )
                        #else
                        throw XCTSkip("macros are only supported when running tests for the host platform")
                        #endif
                    }

                    func testMacroWithStringLiteral() throws {
                        #if canImport(SampleMacros)
                        assertMacroExpansion(
                            #"""
                            #stringify("Hello, \(name)")
                            """#,
                            expandedSource: #"""
                            ("Hello, \(name)", #""Hello, \(name)""#)
                            """#,
                            macros: testMacros
                        )
                        #else
                        throw XCTSkip("macros are only supported when running tests for the host platform")
                        #endif
                    }
                }

                """##,
        ]
        }
    }
}
