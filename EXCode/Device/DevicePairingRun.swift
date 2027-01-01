// Adapted from Swipterm's Device/DevicePairingRun.swift, Copyright (C) 2026 nekohasekai, GPLv3 or later.
// Changed for EXCode on 2026-12-29. See ThirdParty/SwiptermKit/NOTICE.md.

#if !targetEnvironment(simulator)
import Foundation
import UIKit
import UserNotifications

extension DevicePairing {
    /// Pairs while the app stays running in the background, and tells the PIN to `showPIN` and a notification,
    /// because the user is in Settings when it arrives.
    @MainActor
    static func pair(showPIN: (String) async throws -> Void) async throws {
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        let pairing = DevicePairing()
        let (pins, continuation) = AsyncStream.makeStream(of: String.self)
        // Keeps the app running while the user is in Settings.
        let assertion = BackgroundAssertion()
        assertion.setActive(true)
        let task = UIApplication.shared.beginBackgroundTask()
        defer {
            assertion.setActive(false)
            UIApplication.shared.endBackgroundTask(task)
        }
        try await withTaskCancellationHandler {
            async let result: Void = {
                defer { continuation.finish() }
                try await DeviceSupport.perform {
                    try pairing.run { continuation.yield($0) }
                }
            }()
            for await pin in pins {
                let content = UNMutableNotificationContent()
                content.title = "Pairing PIN"
                content.body = pin
                try? await center.add(UNNotificationRequest(identifier: "device-pairing", content: content, trigger: nil))
                try await showPIN(pin)
            }
            try await result
        } onCancel: {
            pairing.cancel()
        }
    }
}
#endif
