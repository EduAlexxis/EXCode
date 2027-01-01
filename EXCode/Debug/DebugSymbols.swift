import Foundation
import SwiptermDarwin

/// This device's own system libraries, unpacked inside macOS for the debugger to read, as Xcode's "Preparing
/// device for development" does. Done once for each version of iOS.
enum DebugSymbols {
    static let folder = "/Users/Shared/DeviceSymbols"
    private static let source = URL(filePath: "/System/Cryptexes/OS/System/Library/Caches/com.apple.dyld")

    /// Names the version of iOS the symbols are from.
    private static var marker: String {
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        return "\(folder)/ready-\(version.filter { $0.isLetter || $0.isNumber })"
    }

    @MainActor
    static func prepare(in runtime: DarwinRuntime, step: (String) -> Void) async throws {
        let files = FileManager.default
        if let done = try? await runtime.fileSystem.hostURL(for: marker, writable: false), files.fileExists(atPath: done.path) { return }
        let free = (try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free > 18_000_000_000 else {
            throw EngineFailure(message: "Preparing to debug needs 18 GB free for a few minutes, and keeps 7 GB.")
        }
        step("Preparing this device for debugging (once for each iOS version)")
        let environment = try await Builder.environment(in: runtime)
        let copy = try await runtime.fileSystem.hostURL(for: "/Users/Shared", writable: true).appending(path: "dsc-copy")
        try? files.removeItem(at: copy)
        _ = try? await runtime.run("/bin/rm", arguments: ["-rf", folder], as: MacEngine.user)
        defer { try? files.removeItem(at: copy) }
        try files.createDirectory(at: copy, withIntermediateDirectories: true)
        let source = source
        try await Task.detached {
            for name in try FileManager.default.contentsOfDirectory(atPath: source.path) where !name.hasSuffix(".atlas") {
                try FileManager.default.copyItem(at: source.appending(path: name), to: copy.appending(path: name))
            }
        }.value
        // Apple's own unpacker, which comes with Xcode.
        let script = #"""
        set -e
        mkdir -p "$1"
        cat > /tmp/excode-dsc.c <<'C'
        #include <dlfcn.h>
        #include <stdio.h>
        int main(int argc, char **argv) {
            void *bundle = dlopen(argv[1], RTLD_NOW);
            if (!bundle) { puts(dlerror()); return 1; }
            int (*extract)(const char *, const char *, void (^)(unsigned, unsigned)) =
                dlsym(bundle, "dyld_shared_cache_extract_dylibs_progress");
            return extract ? extract(argv[2], argv[3], ^(unsigned done, unsigned total) { }) : 1;
        }
        C
        xcrun --sdk macosx clang -fblocks /tmp/excode-dsc.c -o /tmp/excode-dsc
        /tmp/excode-dsc "$(xcrun --sdk iphoneos --show-sdk-platform-path)/usr/lib/dsc_extractor.bundle" \
            /Users/Shared/dsc-copy/dyld_shared_cache_arm64e "$1"
        touch "$2"
        """#
        _ = try await runtime.run("/bin/sh", arguments: ["-c", script, "sh", folder, marker],
                                  as: MacEngine.user, environment: environment)
    }
}
