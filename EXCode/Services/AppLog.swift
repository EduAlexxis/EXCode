import AVFoundation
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

    /// Converting the disk takes minutes, and shouldn't stop because the screen locked or another app came up.
    func conversionChanged() {
        let isConverting = MacEngine.shared.conversion != nil
        UIApplication.shared.isIdleTimerDisabled = isConverting
            || Preferences.isOn(EditorPreferences.keepsAwake, otherwise: false)
    }

    private func entered() {
        let isRunning = MacEngine.shared.state != .stopped || MacEngine.shared.conversion != nil
        UserDefaults.standard.set("in the background", forKey: Self.sessionKey)
        AppLog.write("Went to the background, macOS \(isRunning ? "on" : "off"), \(AppLog.memory)")
        // A short while on every version of iOS; for as long as macOS is on where iOS allows it.
        grace = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.endGrace() }
        }
        if isRunning {
            if assertion.setActive(true) {
                AppLog.write("Staying awake in the background")
            } else {
                AppLog.write(SilentAudio.shared.start()
                    ? "Staying awake in the background with silent audio"
                    : "iOS doesn’t let EXCode stay awake here")
            }
        }
    }

    private func returned() {
        UserDefaults.standard.set("in front", forKey: Self.sessionKey)
        AppLog.write("Back in front, \(AppLog.memory)")
        assertion.setActive(false)
        SilentAudio.shared.stop()
        endGrace()
    }

    private func endGrace() {
        guard grace != .invalid else { return }
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }
}

/// Before iOS 27, playing sound is what keeps an app running behind others. This plays silence, mixed with whatever
/// else is playing, so music and calls carry on.
@MainActor
final class SilentAudio {
    static let shared = SilentAudio()

    private var player: AVAudioPlayer?

    var isPlaying: Bool { player != nil }

    private init() {
        // A call or an alarm stops the playing; it is taken up again afterwards.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard type == AVAudioSession.InterruptionType.ended.rawValue else { return }
            MainActor.assumeIsolated { _ = SilentAudio.shared.player?.play() }
        }
    }

    func start() -> Bool {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(data: Self.silence)
            player.numberOfLoops = -1
            guard player.play() else { return false }
            self.player = player
            return true
        } catch {
            AppLog.write("Silent audio failed: \(AppLog.describe(error))")
            return false
        }
    }

    func stop() {
        guard let player else { return }
        player.stop()
        self.player = nil
        // The log window uses the same audio session and ends it itself.
        if !AppLogWindow.shared.isOpen {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// One second of nothing, as a WAV file: 8000 samples a second, 16 bits, one channel.
    private static var silence: Data {
        var data = Data()
        func add(_ text: String) { data.append(contentsOf: text.utf8) }
        func add<Value: FixedWidthInteger>(_ value: Value) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let bytes: UInt32 = 16_000
        add("RIFF"); add(36 + bytes); add("WAVE")
        add("fmt "); add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
        add(UInt32(8000)); add(UInt32(16_000)); add(UInt16(2)); add(UInt16(16))
        add("data"); add(bytes)
        data.append(Data(count: Int(bytes)))
        return data
    }
}
