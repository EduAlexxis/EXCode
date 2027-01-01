// Other devices on the network, as Xcode and devicectl inside macOS see them.
// Follows Swipterm's Darwin/DeviceStore.swift, Copyright (C) 2026 nekohasekai, GPLv3 or later.

import Foundation
import Perception
import SwiptermDarwin
import SwiptermKit
import UIKit

@MainActor @Perceptible
final class DeviceHub {
    static let shared = DeviceHub()

    /// A device asking for the code it shows.
    struct Challenge: Equatable {
        let udid: String
        let wasWrong: Bool
    }

    private(set) var devices: [ManagedDevice] = []
    private(set) var isAvailable = false
    var challenge: Challenge?
    var failure: String?

    @PerceptionIgnored private var manager: DarwinDeviceManager?
    @PerceptionIgnored private var events: Task<Void, Never>?

    private init() {}

    /// Called once macOS runs: it serves the device tools in there.
    func attach(_ runtime: DarwinRuntime) {
        detach()
        do {
            var storage = URL.applicationSupportDirectory.appending(path: "Devices", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            var values = URLResourceValues()
            // It holds pairing records.
            values.isExcludedFromBackup = true
            try storage.setResourceValues(values)
            let manager = try DarwinDeviceManager(storageDirectory: storage, hostName: UIDevice.current.name)
            try manager.serve(listenerDescriptor: runtime.openDeviceSocket())
            let staging = URL.cachesDirectory.appending(path: "DeveloperDiskImages", directoryHint: .isDirectory)
            manager.setDiskImageProvider { productType in
                try await runtime.developerDiskImageDirectory(for: productType, stagingDirectory: staging)
            }
            self.manager = manager
            isAvailable = true
            let stream = manager.events()
            events = Task { [weak self] in
                for await event in stream {
                    self?.handle(event)
                }
            }
            manager.start()
            devices = manager.devices.filter { !$0.isSelf }
        } catch {
            failure = error.localizedDescription
        }
    }

    func detach() {
        events?.cancel()
        events = nil
        manager?.close()
        manager = nil
        devices = []
        challenge = nil
        isAvailable = false
    }

    private func handle(_ event: DeviceEvent) {
        switch event {
        case .devicesChanged(let all):
            devices = all.filter { !$0.isSelf }
        case .pairingChallenge(let udid, let wasWrong, _):
            challenge = Challenge(udid: udid, wasWrong: wasWrong)
        case .localNetworkDenied:
            failure = "Allow EXCode to use the local network in Settings."
        case .awaitingUserConsent:
            break
        }
    }

    /// Pairing that starts here, with a device that shows a code.
    func pair(_ device: ManagedDevice) {
        guard let manager else { return }
        Task {
            do {
                try await manager.pair(udid: device.udid)
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
            challenge = nil
        }
    }

    func answer(_ code: String) {
        guard let manager, let udid = challenge?.udid else { return }
        challenge = nil
        Task {
            do {
                try await manager.attemptPIN(udid: udid, pin: code)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    func cancelPairing() {
        guard let manager, let udid = challenge?.udid else { return }
        challenge = nil
        Task { try? await manager.cancelPair(udid: udid) }
    }

    func remove(_ device: ManagedDevice) {
        guard let manager else { return }
        Task {
            do {
                try await manager.unpair(udid: device.udid)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    /// Pairing that the other device starts: this one announces itself until the stream is dropped.
    func beacon() -> AsyncStream<BeaconingEvent>? {
        manager?.startBeaconing()
    }
}
