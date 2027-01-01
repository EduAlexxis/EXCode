// The build, iinstall, binstall and ipa commands come from the Swipterm fork (Device/DeviceSetup.swift),
// Copyright (C) 2026 nekohasekai, GPLv3 or later. Changed for EXCode on 2026-12-31: they ask EXCode to do the work.

import Foundation
import SwiptermDarwin

/// `build`, `iinstall`, `binstall` and `ipa` inside macOS. Installing and signing in are EXCode's doing, so a command
/// leaves a request in a folder, EXCode does what its buttons do, and the command prints what comes back.
@MainActor
enum BuildCommands {
    static let actions: [String: Builder.Action] = [
        "build": .build, "iinstall": .install, "binstall": .run, "ipa": .ipa,
    ]

    private static var folder: String { "/Users/\(MacEngine.user)/.excode/requests" }
    private static let mark = "# excode-build-command"

    /// One script that goes by the name it is run as.
    static let script = #"""
    #!/bin/zsh
    # excode-build-command
    # build      builds the Xcode project of this folder for this device
    # iinstall   installs what the last build made
    # binstall   does both
    # ipa        packages an unsigned .ipa
    requests=$HOME/.excode/requests
    mkdir -p $requests
    id=$$-$RANDOM
    log=$requests/$id.log
    outcome=$requests/$id.status
    : > $log
    : > $outcome
    print -r -- "${0:t}
    $PWD" > $requests/$id.new
    mv $requests/$id.new $requests/$id.request
    trap 'touch $requests/$id.cancel; exit 130' INT TERM HUP

    seen=0
    show() {
        local size=$(( $(wc -c < $log) ))
        (( size > seen )) && tail -c +$(( seen + 1 )) $log | head -c $(( size - seen ))
        seen=$size
    }
    waited=0
    while [[ ! -s $outcome ]]; do
        sleep 0.5
        show
        if [[ -f $requests/$id.request ]] && (( ++waited > 20 )); then
            rm -f $requests/$id.*
            print -u2 "EXCode isn't answering. Is it still open?"
            exit 1
        fi
    done
    show
    result=$(<$outcome)
    rm -f $requests/$id.*
    exit $result

    """#

    /// Puts the commands in, then answers them for as long as this macOS runs.
    static func serve(_ runtime: DarwinRuntime) async {
        do {
            try? await runtime.fileSystem.createDirectory("/usr/local/bin", withIntermediateDirectories: true)
            for name in actions.keys {
                let path = "/usr/local/bin/\(name)"
                // A command of the same name that isn't from here stays.
                if let current = try? await runtime.fileSystem.hostURL(for: path, writable: false),
                   let text = try? String(contentsOf: current, encoding: .utf8), !text.contains(mark) { continue }
                try await runtime.fileSystem.writeFile(path, contents: Data(script.utf8), permissions: 0o755)
            }
            _ = try await runtime.run("/bin/sh", arguments: ["-c", "rm -rf \"$1\"; mkdir -p \"$1\"", "sh", folder],
                                      as: MacEngine.user)
            let requests = try await runtime.fileSystem.hostURL(for: folder, writable: true)
            while MacEngine.shared.runtime === runtime {
                let files = (try? FileManager.default.contentsOfDirectory(at: requests, includingPropertiesForKeys: nil)) ?? []
                for file in files where file.pathExtension == "request" {
                    guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                    try? FileManager.default.removeItem(at: file)
                    let lines = text.split(separator: "\n").map(String.init)
                    guard lines.count == 2 else { continue }
                    let base = file.deletingPathExtension()
                    Task { await answer(lines[0], in: lines[1], base: base) }
                }
                try await Task.sleep(for: .milliseconds(500))
            }
        } catch {
            MacEngine.shared.note("The build commands aren’t available: \(error.localizedDescription)")
        }
    }

    private static func answer(_ name: String, in directory: String, base: URL) async {
        // Written into the files the command made, so that they stay its own.
        let log = try? FileHandle(forWritingTo: base.appendingPathExtension("log"))
        defer { try? log?.close() }
        func say(_ line: String) {
            _ = try? log?.seekToEnd()
            try? log?.write(contentsOf: Data((line + "\n").utf8))
        }
        func end(_ code: Int) {
            try? Data("\(code)".utf8).write(to: base.appendingPathExtension("status"))
        }

        let builder = Builder.shared
        guard let action = actions[name], let found = MacTerminal.folder(containing: directory) else {
            say("Run this in the folder of a project opened in EXCode.")
            return end(1)
        }
        guard !builder.isBuilding else {
            say("EXCode is already building.")
            return end(1)
        }
        builder.listener = { line in
            // Errors name the copy that was built. The files to change are the ones here.
            say(builder.mirrorPath.map { line.replacingOccurrences(of: $0, with: found.path) } ?? line)
        }
        defer { builder.listener = nil }
        builder.start(action, project: project(at: found.folder))

        let cancel = base.appendingPathExtension("cancel").path
        var hasAskedForTeam = false
        while builder.isBuilding {
            if FileManager.default.fileExists(atPath: cancel) { builder.stop() }
            if builder.teamChoices != nil, !hasAskedForTeam {
                hasAskedForTeam = true
                say("Choose a team in EXCode’s editor to go on.")
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        end(builder.status == "Failed" || builder.status == "Stopped" ? 1 : 0)
    }

    /// The project EXCode knows for the folder, so that its scheme, team and configuration apply.
    private static func project(at folder: URL) -> Project {
        let path = folder.resolvingSymlinksInPath().path
        let known = ProjectStore().projects.first { project in
            let url = project.url.pathExtension == "xcodeproj" ? project.url.deletingLastPathComponent() : project.url
            return url.resolvingSymlinksInPath().path == path
        }
        return known ?? Project(
            id: path, url: folder, name: folder.lastPathComponent, location: "", date: .now, kind: .code,
            isRecent: false, isOnDevice: true, isInCloud: false, isRepository: false
        )
    }
}
