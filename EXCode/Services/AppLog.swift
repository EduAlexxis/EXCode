import Foundation
import UIKit
import os

/// A record of what EXCode did, kept across launches, for working out afterwards what went wrong on someone's device.
/// It never gets passwords, tokens or the text of projects.
nonisolated enum AppLog {
    static let url = URL.libraryDirectory.appending(path: "diagnostics.log")
    private static let queue = DispatchQueue(label: "com.edualexxis.EXCode.log", qos: .utility)
    private static let limit = 400_000

    static func write(_ line: String) {
        let date = Date.now
        queue.async {
            let text = Data("\(date.formatted(.iso8601)) \(line)\n".utf8)
            guard let file = try? FileHandle(forWritingTo: url) else {
                try? text.write(to: url)
                return
            }
            defer { try? file.close() }
            let end = (try? file.seekToEnd()) ?? 0
            try? file.write(contentsOf: text)
            // The older half goes once it has grown too long.
            if end > limit, let all = try? Data(contentsOf: url) {
                try? file.close()
                try? all.suffix(limit / 2).write(to: url, options: .atomic)
            }
        }
    }

    /// The message together with what the message leaves out: where the error comes from, and its number.
    static func describe(_ error: any Error) -> String {
        let details = error as NSError
        var text = "\(error.localizedDescription) [\(details.domain) \(details.code)]"
        if let cause = details.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " caused by [\(cause.domain) \(cause.code)] \(cause.localizedDescription)"
        }
        return text
    }

    static func text() -> String {
        queue.sync { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    }

    static var memory: String {
        "\(os_proc_available_memory() / 1_048_576) MB free to EXCode"
    }
}

/// Logs what happens to the app, and keeps it running behind other apps while macOS is on.
@MainActor
final class AppLifecycle {
    static let shared = AppLifecycle()

    private static let sessionKey = "diagnostics.session"
    private let assertion = BackgroundAssertion()
    private var grace = UIBackgroundTaskIdentifier.invalid
    private var isStarted = false

    private init() {}

    func start() {
        guard !isStarted else { return }
        isStarted = true
        launched()
        observe(UIApplication.didEnterBackgroundNotification) { $0.entered() }
        observe(UIApplication.willEnterForegroundNotification) { $0.returned() }
        observe(UIApplication.didReceiveMemoryWarningNotification) { _ in
            AppLog.write("Memory warning from iOS, \(AppLog.memory)")
        }
        observe(UIApplication.willTerminateNotification) { _ in
            AppLog.write("Closing")
            UserDefaults.standard.removeObject(forKey: Self.sessionKey)
        }
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor @Sendable (AppLifecycle) -> Void) {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action(.shared) }
        }
    }

    private func launched() {
        let info = Bundle.main.infoDictionary
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        if let last = UserDefaults.standard.string(forKey: Self.sessionKey) {
            AppLog.write("The last run ended without closing, while \(last): closed by iOS, swiped away or crashed")
        }
        UserDefaults.standard.set("in front", forKey: Self.sessionKey)
        AppLog.write("""
        EXCode \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?")) \
        on \(model), \(ProcessInfo.processInfo.operatingSystemVersionString)
        """)
        AppLog.write("""
        Memory: \(AppEntitlements.hasFullMemory ? "full" : "standard"), \(ProcessInfo.processInfo.physicalMemory >> 30) GB \
        device, \(AppLog.memory). Provisioning profile: \(SigningCertificate.profile == nil ? "missing" : "present"). \
        App group: \(AppGroup.container == nil ? "missing" : "present")
        """)
    }

    private func entered() {
        let isRunning = MacEngine.shared.state != .stopped
        UserDefaults.standard.set("in the background", forKey: Self.sessionKey)
        AppLog.write("Went to the background, macOS \(isRunning ? "on" : "off"), \(AppLog.memory)")
        // A short while on every version of iOS; for as long as macOS is on where iOS allows it.
        grace = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.endGrace() }
        }
        if isRunning {
            let holds = assertion.setActive(true)
            AppLog.write(holds ? "Staying awake in the background" : "iOS doesn’t let EXCode stay awake here")
        }
    }

    private func returned() {
        UserDefaults.standard.set("in front", forKey: Self.sessionKey)
        AppLog.write("Back in front, \(AppLog.memory)")
        assertion.setActive(false)
        endGrace()
    }

    private func endGrace() {
        guard grace != .invalid else { return }
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }
}
