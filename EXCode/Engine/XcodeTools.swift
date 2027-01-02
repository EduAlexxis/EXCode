// Adapted from Swipterm's Darwin/DarwinContainerRuntime.swift and
// Darwin/DarwinProvisioning.swift,
// Copyright (C) 2026 nekohasekai, GPLv3 or later. Changed for EXCode on 2026-12-29. See
// ThirdParty/SwiptermKit/NOTICE.md.

import Foundation
import SwiptermDarwin

/// What Xcode's package scripts need and this macOS doesn't come with: Perl, Ruby and `file` from Homebrew, and two
/// Ruby libraries.
nonisolated enum XcodeTools {
    private static let homebrew = "/opt/homebrew"

    static func install(in runtime: DarwinRuntime, as user: String, log: @escaping @Sendable (String) async -> Void) async throws {
        if !(await exists("\(homebrew)/bin/brew", in: runtime)) {
            await log("Installing Homebrew…")
            try await installHomebrew(in: runtime, as: user)
        }
        try await configureHomebrew(runtime)
        // Columns: command, formula, selection, providers…, the one in use or "-".
        let groups = try await runtime.run("/usr/libexec/tool-select", as: "root")
        let missing = groups.split(separator: "\n").compactMap { line -> String? in
            let columns = line.split(separator: "\t").map(String.init)
            guard columns.count >= 4, ["perl", "ruby", "file"].contains(columns[0]), columns.last == "-" else { return nil }
            return columns[1]
        }
        guard let account = try await runtime.fileSystem.account(named: user) else {
            throw EngineFailure(message: "macOS has no account named \(user).")
        }
        let temporary = try await runtime.run("/usr/bin/getconf", arguments: ["DARWIN_USER_TEMP_DIR"], as: user)
        let environment = [
            "HOME": account.home, "USER": user, "LOGNAME": user, "SHELL": "/bin/bash",
            "PATH": "\(homebrew)/bin:\(homebrew)/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": temporary.trimmingCharacters(in: .newlines), "LANG": "en_US.UTF-8",
            "HOMEBREW_PREFIX": homebrew, "HOMEBREW_CELLAR": "\(homebrew)/Cellar", "HOMEBREW_REPOSITORY": homebrew,
            "HOMEBREW_NO_ASK": "1", "HOMEBREW_NO_INSTALL_UPGRADE": "1",
        ]
        if !missing.isEmpty {
            await log("Installing \(missing.joined(separator: ", ")) with Homebrew…")
            _ = try await runtime.run(
                "\(homebrew)/bin/brew", arguments: ["install"] + missing, as: user,
                environment: environment, workingDirectory: account.home
            )
        }
        _ = try await runtime.run(
            "/usr/bin/gem", arguments: ["install", "--conservative", "--no-document", "CFPropertyList", "sqlite3"],
            as: user, environment: environment, workingDirectory: account.home
        )
        let perl = try await runtime.run("/usr/bin/perl", arguments: ["-e", "print \"Perl $^V is ready\""], as: "root")
        await log(perl)
    }

    private static func exists(_ path: String, in runtime: DarwinRuntime) async -> Bool {
        guard let url = try? await runtime.fileSystem.hostURL(for: path) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Unpacks the newest release from GitHub into its usual place.
    private static func installHomebrew(in runtime: DarwinRuntime, as user: String) async throws {
        var latest = URLRequest(url: URL(string: "https://github.com/Homebrew/brew/releases/latest")!)
        latest.httpMethod = "HEAD"
        let (_, response) = try await URLSession.shared.data(for: latest)
        // Redirects to the page of the release, whose last part is its version.
        guard let page = response.url, page.deletingLastPathComponent().lastPathComponent == "tag" else {
            throw EngineFailure(message: "Couldn’t find the latest Homebrew release.")
        }
        let source = URL(string: "https://github.com/Homebrew/brew/archive/refs/tags/\(page.lastPathComponent).tar.gz")!
        let (file, download) = try await URLSession.shared.download(from: source)
        defer { try? FileManager.default.removeItem(at: file) }
        try (download as? HTTPURLResponse)?.requireSuccess()

        let staging = "\(homebrew).installing"
        _ = try await runtime.run(
            "/bin/sh", arguments: ["-ec", "rm -rf \(staging); mkdir -p \(staging); /usr/sbin/chown \(user) \(staging)"],
            as: "root"
        )
        let archive = try FileHandle(forReadingFrom: file)
        defer { try? archive.close() }
        _ = try await runtime.run(
            "/usr/bin/tar", arguments: ["-x", "-f", "-", "--strip-components", "1", "-C", staging], as: user,
            standardInput: .fileDescriptor(archive.fileDescriptor)
        )
        // So that terminals find brew and what it installs.
        let line = "[ -x \(homebrew)/bin/brew ] && eval \"$(\(homebrew)/bin/brew shellenv)\""
        for profile in ["/etc/zprofile", "/etc/profile"] {
            let text = String(decoding: (try? await runtime.fileSystem.contents(of: profile)) ?? Data(), as: UTF8.self)
            if !text.contains(line) {
                try await runtime.fileSystem.writeFile(profile, contents: Data((text + "\n" + line + "\n").utf8))
            }
        }
        // The folder can be there already without Homebrew in it. Moving onto it would put the new one inside it, and
        // fail from then on, so the files are copied over what is there.
        _ = try await runtime.run("/bin/sh", arguments: ["-ec", """
            if [ -d "$2" ]; then
                rm -rf "$2/${1##*/}"
                cp -Rpf "$1/." "$2"
                /usr/sbin/chown -R "$3" "$2"
                rm -rf "$1"
            else
                mv "$1" "$2"
            fi
            """, "sh", staging, homebrew, user], as: "root")
    }

    /// Keeps Homebrew from updating itself, and has it use the packages of the newer macOS when this one is older than
    /// those it still builds for.
    private static func configureHomebrew(_ runtime: DarwinRuntime) async throws {
        var lines = ["HOMEBREW_NO_AUTO_UPDATE=1", "HOMEBREW_FORCE_API_AUTO_UPDATE=1"]
        let declaration = "HOMEBREW_MACOS_OLDEST_SUPPORTED=\""
        let script = String(decoding: try await runtime.fileSystem.contents(of: "\(homebrew)/Library/Homebrew/brew.sh"), as: UTF8.self)
        let version = try await runtime.fileSystem.contents(of: "/System/Library/CoreServices/SystemVersion.plist")
        if let line = script.split(separator: "\n").first(where: { $0.hasPrefix(declaration) }),
           let oldest = Int(line.dropFirst(declaration.count).prefix(while: \.isNumber)),
           let product = try PropertyListDecoder().decode([String: String].self, from: version)["ProductVersion"],
           let current = Int(product.prefix(while: \.isNumber)), current < oldest
        {
            lines.append("HOMEBREW_FAKE_MACOS=\(oldest).0")
        }
        try await runtime.fileSystem.createDirectory("/etc/homebrew", withIntermediateDirectories: true)
        try await runtime.fileSystem.writeFile("/etc/homebrew/brew.env", contents: Data((lines.joined(separator: "\n") + "\n").utf8))
    }
}
