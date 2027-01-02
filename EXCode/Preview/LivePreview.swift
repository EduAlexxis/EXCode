import CryptoKit
import Foundation
import Perception
import Security
import SwiptermDarwin
import UIKit

/// Shows a view of the project being edited, running for real: it is compiled inside macOS into a library, signed
/// with the imported certificate, and loaded into EXCode itself. So a crash in the view takes EXCode with it.
@MainActor @Perceptible
final class LivePreview {
    static let shared = LivePreview()

    private(set) var controller: UIViewController?
    private(set) var isBuilding = false
    /// Why the view on screen is missing or out of date.
    private(set) var failure: String?
    /// Whether the view runs apart from EXCode, so that a crash in it does no harm.
    private(set) var isApart = false
    /// A `PreviewProcess`, which needs iOS 26.
    @PerceptionIgnored private var apart: AnyObject?

    @PerceptionIgnored private var wanted: (folder: URL, file: URL?)?
    /// The last file looked at that had a view in it, kept while others are edited.
    @PerceptionIgnored private var viewFile: (folder: URL, path: String)?
    @PerceptionIgnored private var identity: (runtime: ObjectIdentifier, hash: String)?

    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Set while a view is being put on screen. Still set at the next start, it took EXCode down.
    private static let loading = "previewLoading"
    @PerceptionIgnored private var crashed = UserDefaults.standard.bool(forKey: loading)

    /// Builds the preview again. Asked while it's already building, it goes round once more at the end.
    /// `byHand` tries again after a view that crashed EXCode, which typing alone doesn't.
    func refresh(folder: URL, file: URL?, byHand: Bool = false) {
        if byHand { crashed = false }
        guard !crashed else {
            failure = "The last preview closed EXCode. Fix the view, then tap Refresh."
            return
        }
        wanted = (folder, file)
        guard !isBuilding else { return }
        isBuilding = true
        Task {
            while let next = wanted {
                wanted = nil
                do {
                    try await build(next.folder, file: next.file)
                    failure = nil
                } catch {
                    failure = error.localizedDescription
                }
            }
            isBuilding = false
        }
    }

    private func build(_ folder: URL, file: URL?) async throws {
        await MacEngine.shared.startIfSetUp()
        while MacEngine.shared.state == .starting { try await Task.sleep(for: .milliseconds(300)) }
        guard let runtime = MacEngine.shared.runtime else {
            throw Problem("macOS isn’t running. Import your certificate in Settings › Build & Run.")
        }
        guard try await !runtime.installedXcodes().isEmpty else { throw Problem("Install Xcode in Settings › Components first.") }

        let user = MacEngine.user
        var environment = try await Builder.environment(in: runtime)
        let guest = "/Users/\(user)/Previews/\(folder.lastPathComponent)"
        _ = try await runtime.run("/bin/rm", arguments: ["-rf", guest], as: "root")
        try await runtime.fileSystem.createDirectory(guest, withIntermediateDirectories: true)
        let host = try await runtime.fileSystem.hostURL(for: guest, writable: true)
        try await Builder.copyContents(of: folder, to: host)

        // A new name every time: a library that is loaded stays loaded, and two can't share their types.
        let module = "Preview\(Int(Date.now.timeIntervalSince1970 * 1000))"
        let active = file.map { $0.resolvingSymlinksInPath().path }
            .flatMap { path -> String? in
                let root = folder.resolvingSymlinksInPath().path + "/"
                return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : nil
            }
        let sources = try prepare(host, active: active, folder: folder)
        try Data(PreviewSource.entry(showing: sources.body).utf8).write(to: host.appending(path: "ExcodePreview.swift"))
        let assets = try await compileAssets(in: host, guest: guest, runtime: runtime, environment: environment)

        let isolation = sources.isMainActor ? ["-default-isolation", "MainActor"] : []
        _ = try await runtime.run("/usr/sbin/chown", arguments: ["-R", user, "/Users/\(user)/Previews"], as: "root")
        environment["HOME"] = "/Users/\(user)"
        let packages = await Builder.packageArguments(for: folder, linking: true, in: runtime)
        let compiled = try await runtime.run(
            "/bin/sh",
            arguments: ["-c", "/usr/bin/xcrun --sdk iphoneos swiftc \"$@\" 2>&1; echo \"EXIT $?\"", "sh",
                        "-emit-library", "-module-name", module, "-target", "arm64-apple-ios\(deploymentVersion)", "-Onone",
                        "-suppress-warnings", "-o", "\(module).dylib"] + isolation + sources.files + ["ExcodePreview.swift"] + assets + packages,
            as: user, environment: environment, workingDirectory: guest
        )
        guard compiled.contains("EXIT 0") else {
            let errors = compiled.split(separator: "\n").filter { $0.contains("error:") }
                .map { $0.replacingOccurrences(of: guest + "/", with: "") }
            var report = errors.isEmpty ? String(compiled.suffix(600)) : errors.prefix(5).joined(separator: "\n")
            if packages.isEmpty && report.contains("no such module") {
                report += "\nIf it comes from a Swift package, build the project once first."
            }
            throw Problem(report)
        }

        let hash = try await signingIdentity(in: runtime)
        let signed = try await runtime.run(
            "/bin/sh",
            arguments: ["-c", "security unlock-keychain -p '' \"$HOME/Library/Keychains/login.keychain-db\"; "
                        + "/usr/bin/codesign -f -s \"$1\" \"$2\" 2>&1; echo \"EXIT $?\"", "sh", hash, "\(module).dylib"],
            as: user, environment: environment, workingDirectory: guest
        )
        guard signed.contains("EXIT 0") else { throw Problem("Signing the preview failed. \(signed)") }

        try await show(host.appending(path: "\(module).dylib"), named: module,
                       assets: assets.isEmpty ? nil : host.appending(path: "ExcodeAssets/Assets.car"))
    }

    /// Compiles the asset catalogs, and returns the source that names what's in them.
    private func compileAssets(
        in host: URL, guest: String, runtime: DarwinRuntime, environment: [String: String]
    ) async throws -> [String] {
        let enumerator = FileManager.default.enumerator(atPath: host.path)
        var catalogs: [String] = []
        while let path = enumerator?.nextObject() as? String {
            if path.hasSuffix(".xcassets") { catalogs.append(path) }
        }
        guard !catalogs.isEmpty else { return [] }
        // Asked for together, only the names get written and not the compiled catalogs, so it takes two runs.
        let out = "ExcodeAssets", names = "ExcodeSymbols"
        for folder in [out, names] {
            try FileManager.default.createDirectory(at: host.appending(path: folder), withIntermediateDirectories: true)
            _ = try await runtime.run("/usr/sbin/chown", arguments: ["-R", MacEngine.user, "\(guest)/\(folder)"], as: "root")
        }
        let symbols = "\(names)/Symbols.swift"
        let common = ["--platform", "iphoneos", "--minimum-deployment-target", deploymentVersion]
        let paths = catalogs.map { "\(guest)/\($0)" }
        for output in [["--compile", "\(guest)/\(names)", "--bundle-identifier", "preview",
                        "--generate-swift-asset-symbols", "\(guest)/\(symbols)"],
                       ["--compile", "\(guest)/\(out)"]] {
            _ = try await runtime.run("/usr/bin/xcrun", arguments: ["actool"] + output + common + paths,
                                      as: MacEngine.user, environment: environment, workingDirectory: guest)
        }
        let written = host.appending(path: symbols)
        guard let text = try? String(contentsOf: written, encoding: .utf8) else { return [] }
        // The names find their assets by the class's own bundle, which isn't where these are.
        try Data(text.replacingOccurrences(of: "Foundation.Bundle(for: ResourceBundleClass.self)", with: "excodeResources").utf8)
            .write(to: written)
        return [symbols]
    }

    /// Rewrites the copied sources and works out what to show.
    private func prepare(_ host: URL, active: String?, folder: URL) throws -> (files: [String], body: String, isMainActor: Bool) {
        var files: [String] = []
        var previews: [String: [String]] = [:]
        var views: [String: String] = [:]
        var isMainActor = false
        let enumerator = FileManager.default.enumerator(atPath: host.path)
        while let path = enumerator?.nextObject() as? String {
            if path.hasSuffix("project.pbxproj") {
                let settings = try String(contentsOf: host.appending(path: path), encoding: .utf8)
                if settings.contains("SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor") { isMainActor = true }
            }
            guard path.hasSuffix(".swift"), !path.hasSuffix("Package.swift"),
                  !path.split(separator: "/").dropLast().contains(where: { $0.hasSuffix("Tests") }) else { continue }
            let url = host.appending(path: path)
            var text = try String(contentsOf: url, encoding: .utf8)
            previews[path] = PreviewSource.removePreviews(&text)
            views[path] = PreviewSource.firstView(in: text)
            // The library has no start of its own.
            text = text.replacingOccurrences(of: #"(?m)^([ \t]*)@main\b"#, with: "$1", options: .regularExpression)
            try Data(text.utf8).write(to: url)
            files.append(path)
        }

        func shows(_ path: String) -> String? { previews[path]?.first ?? views[path].map { "\($0)()" } }
        if let active, shows(active) != nil { viewFile = (folder, active) }
        let remembered = viewFile.flatMap { $0.folder == folder ? shows($0.path) : nil }
        let fallback = files.sorted().lazy.compactMap { previews[$0]?.first }.first
            ?? (views.values.contains("ContentView") ? "ContentView()" : views.values.sorted().first.map { "\($0)()" })
        guard let body = remembered ?? fallback else { throw Problem("There’s no SwiftUI view to show yet.") }
        return (files.sorted(), body, isMainActor)
    }

    /// The imported certificate as macOS knows it, adding it there the first time.
    private func signingIdentity(in runtime: DarwinRuntime) async throws -> String {
        if let identity, identity.runtime == ObjectIdentifier(runtime) { return identity.hash }
        guard let certificate = SigningCertificate.load() else { throw Problem("Import your certificate first.") }
        try await Builder.importCertificate(certificate, into: runtime)
        var items: CFArray?
        let options = [kSecImportExportPassphrase: certificate.password] as CFDictionary
        guard SecPKCS12Import(certificate.pkcs12 as CFData, options, &items) == errSecSuccess,
              let first = (items as? [[String: Any]])?.first,
              let chain = first[kSecImportItemCertChain as String] as? [SecCertificate], let leaf = chain.first
        else { throw Problem("The certificate couldn’t be read.") }
        let hash = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined()
        identity = (ObjectIdentifier(runtime), hash)
        return hash
    }

    /// Where the extension can read what was built.
    static var folder: URL {
        let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier)
        return (shared ?? URL.libraryDirectory).appending(path: "Previews", directoryHint: .isDirectory)
    }

    private func show(_ built: URL, named module: String, assets: URL?) async throws {
        // Earlier builds that are loaded stay in memory, their files aren't needed.
        try? FileManager.default.removeItem(at: Self.folder)
        // A bundle, so that the assets beside the library are found.
        let folder = Self.folder.appending(path: "\(module).bundle", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "\(Bundle.main.bundleIdentifier!).\(module)", "CFBundlePackageType": "BNDL",
                               "CFBundleExecutable": "\(module).dylib"],
            format: .xml, options: 0
        ).write(to: folder.appending(path: "Info.plist"))
        let library = folder.appending(path: "\(module).dylib")
        try FileManager.default.copyItem(at: built, to: library)
        if let assets, FileManager.default.fileExists(atPath: assets.path) {
            try FileManager.default.copyItem(at: assets, to: folder.appending(path: "Assets.car"))
        }

        if let failure = await showApart(library.path) {
            guard failure.isEmpty else { throw Problem(failure) }
            try load(library, named: module)
        }
    }

    /// Returns nil when the extension shows it, an empty string when there's no extension to be had.
    private func showApart(_ library: String) async -> String? {
        guard #available(iOS 26, *) else { return "" }
        return await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<String?, Never>? = continuation
            func done(_ failure: String?) {
                waiting?.resume(returning: failure)
                waiting = nil
            }
            if let process = apart as? PreviewProcess {
                process.show(library: library) { done($0) }
            } else {
                Task {
                    let started = await PreviewProcess.start(library: library, shown: { done($0) }, ended: { [weak self] in
                        self?.apart = nil
                        self?.controller = nil
                        self?.failure = "The view crashed. Fix it and it builds again."
                        done("The view crashed as it came up.")
                    })
                    guard let started else { return done("") }
                    apart = started
                    controller = started.controller
                    isApart = true
                }
            }
            // An extension that never answers must not stop later builds.
            Task {
                try? await Task.sleep(for: .seconds(8))
                done("The preview didn’t answer.")
            }
        }
    }

    /// Tells a view that runs apart whether to look light or dark.
    func appear(dark: Bool) {
        if #available(iOS 26, *) { (apart as? PreviewProcess)?.isDark = dark }
    }

    /// The view as it looks now.
    func picture() async -> UIImage? {
        if #available(iOS 26, *), let process = apart as? PreviewProcess {
            return await process.picture().flatMap { UIImage(data: $0, scale: UIScreen.main.scale) }
        }
        guard let view = controller?.viewIfLoaded, view.bounds.width > 0 else { return nil }
        return UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }

    /// Inside EXCode itself, for when the extension can't run.
    private func load(_ library: URL, named module: String) throws {
        guard let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL), let symbol = dlsym(handle, "excodePreview") else {
            throw Problem("iOS didn’t load the preview. \(dlerror().map { String(cString: $0) } ?? "")")
        }
        UserDefaults.standard.set(true, forKey: Self.loading)
        Task {
            try? await Task.sleep(for: .seconds(4))
            UserDefaults.standard.removeObject(forKey: Self.loading)
        }
        let make = unsafeBitCast(symbol, to: (@convention(c) () -> UnsafeMutableRawPointer).self)
        isApart = false
        controller = Unmanaged<UIViewController>.fromOpaque(make()).takeRetainedValue()
    }
}
