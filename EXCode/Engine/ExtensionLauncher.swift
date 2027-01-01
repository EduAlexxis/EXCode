// Adapted from Swipterm's Darwin/DarwinExtensionWorker.swift, Copyright (C) 2026 nekohasekai, GPLv3 or later.
// Changed for EXCode on 2026-12-29. See ThirdParty/SwiptermKit/NOTICE.md.

import Foundation
import SwiptermDarwin
import XPC

/// DarwinWorker/DarwinWorker.m declares both as well.
@objc private nonisolated protocol DarwinWorkerService {
    @objc(runWithMessage:)
    func run(message: xpc_object_t)

    @objc(accessFolder:token:bookmark:)
    func access(folder: URL, token: String?, bookmark: Data?)
}

@objc private nonisolated protocol DarwinWorkerHost {
    func workerDidStart()
}

/// Folders that programs inside macOS may open. They run in extensions, which have to be let into each one.
nonisolated final class SharedFolders: @unchecked Sendable {
    static let shared = SharedFolders()

    private let lock = NSLock()
    private var folders: Set<URL> = []
    private var observers: [UUID: @Sendable (URL) -> Void] = [:]

    func add(_ folder: URL) {
        let observers = lock.withLock {
            folders.insert(folder).inserted ? Array(self.observers.values) : []
        }
        observers.forEach { $0(folder) }
    }

    /// Calls `body` with every folder, those added so far and those added later.
    func observe(_ body: @escaping @Sendable (URL) -> Void) -> UUID {
        let id = UUID()
        let existing = lock.withLock {
            observers[id] = body
            return folders
        }
        existing.forEach(body)
        return id
    }

    func removeObserver(_ id: UUID) {
        lock.withLock { observers[id] = nil }
    }
}

/// The class methods of NSExtension, declared for the class object.
@objc private nonisolated protocol ExtensionClass {
    @objc(extensionWithIdentifier:error:)
    func makeExtension(identifier: String) throws -> any ExtensionInstance
}

@objc private nonisolated protocol ExtensionInstance {
    @objc(setRequestInterruptionBlock:)
    func setInterruptionHandler(_ handler: @escaping @Sendable (UUID) -> Void)

    @objc(beginExtensionRequestWithOptions:inputItems:listenerEndpoint:error:)
    func begin(options: UInt, inputItems: [Any], endpoint: NSXPCListenerEndpoint) throws -> AnyObject

    @objc(_kill:)
    optional func kill(_ signal: Int32)
}

/// Named in DarwinWorker/Info.plist.
@objc(DarwinWorkerHostContext)
final nonisolated class DarwinWorkerHostContext: NSExtensionContext {
    /// Otherwise, when the app changes state, its main thread waits for the main thread of each extension, which programs occupy.
    @objc(_shouldSendHostApplicationStateNotifications)
    class func shouldSendHostApplicationStateNotifications() -> Bool { false }
}

nonisolated struct DarwinExtensionLauncher: DarwinWorkerLauncher {
    fileprivate static let extensionClass: AnyClass? = NSClassFromString("NSExtension")

    static var isSupported: Bool {
        // The loader registers the images of a program with this function of libobjc, which iOS 15 does not export.
        extensionClass != nil && dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_objc_map_images") != nil
    }

    private let identifier: String
    private let failed: @Sendable (Error) -> Void

    init?(failed: @escaping @Sendable (Error) -> Void) {
        self.failed = failed
        let worker = Bundle.main.builtInPlugInsURL?.appendingPathComponent("DarwinWorker.appex")
        guard let identifier = worker.flatMap(Bundle.init(url:))?.bundleIdentifier else {
            return nil
        }
        self.identifier = identifier
    }

    func launch(bootstrap: mach_port_t, ended: @escaping @Sendable () -> Void) -> any DarwinWorker {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_mach_send(message, "bootstrap", bootstrap)
        mach_port_deallocate(mach_task_self_, bootstrap)
        let failed = failed
        return DarwinExtensionWorker(identifier: identifier) { [message] service in
            service.run(message: message)
        } ended: { error in
            if let error {
                failed(error)
            }
            ended()
        }
    }
}

private final nonisolated class LaunchGate: @unchecked Sendable {
    typealias Work = @Sendable (() -> Bool) -> Void

    private nonisolated struct Entry: Sendable {
        let work: Work
        let retried: Bool
    }

    private static let maxLimit = 3
    private static let recoveryCooldownNs: UInt64 = 15_000_000_000
    private static let recoverySuccessesRequired = 3

    private let queue = DispatchQueue(
        label: "com.edualexxis.EXCode.darwin-extension",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let lock = NSLock()
    private var limit = maxLimit
    private var inFlight = 0
    private var generation: UInt64 = 0
    private var degradedGeneration: UInt64 = 0
    private var lastDegradedAt: UInt64 = 0
    private var cleanSuccesses = 0
    private var pending: [Entry] = []

    func schedule(_ work: @escaping Work) {
        lock.withLock {
            pending.append(Entry(work: work, retried: false))
            drainLocked()
        }
    }

    private func drainLocked() {
        while inFlight < limit, !pending.isEmpty {
            let entry = pending.removeFirst()
            let generationBefore = generation
            generation &+= 1
            inFlight += 1
            let startedConcurrently = inFlight > 1
            queue.async {
                self.run(entry, startedConcurrently: startedConcurrently, generationBefore: generationBefore)
            }
        }
    }

    private func run(_ entry: Entry, startedConcurrently: Bool, generationBefore: UInt64) {
        var retry = false
        var failed = false
        entry.work {
            self.lock.withLock {
                failed = true
                let overlapped = startedConcurrently || self.inFlight > 1 || self.generation != generationBefore &+ 1
                if overlapped, generationBefore >= self.degradedGeneration {
                    if self.limit > 1 {
                        self.limit -= 1
                    }
                    self.degradedGeneration = self.generation
                    self.lastDegradedAt = DispatchTime.now().uptimeNanoseconds
                    self.cleanSuccesses = 0
                }
                guard overlapped, !entry.retried else {
                    return false
                }
                retry = true
                return true
            }
        }
        lock.withLock {
            inFlight -= 1
            if retry {
                pending.append(Entry(work: entry.work, retried: true))
            } else if failed {
                cleanSuccesses = 0
            } else if limit < Self.maxLimit {
                let now = DispatchTime.now().uptimeNanoseconds
                if now >= lastDegradedAt, now - lastDegradedAt >= Self.recoveryCooldownNs {
                    cleanSuccesses += 1
                    if cleanSuccesses >= Self.recoverySuccessesRequired {
                        limit += 1
                        cleanSuccesses = 0
                        if limit < Self.maxLimit {
                            lastDegradedAt = now
                        }
                    }
                }
            }
            drainLocked()
        }
    }
}

private final nonisolated class DarwinExtensionWorker: NSObject, DarwinWorker, DarwinWorkerHost, NSXPCListenerDelegate, @unchecked Sendable {
    private static let launchGate = LaunchGate()

    private let listener = NSXPCListener.anonymous()
    private let lock = NSLock()
    private var instance: (any ExtensionInstance)?
    private var connection: NSXPCConnection?
    private var started: ((any DarwinWorkerService) -> Void)?
    private var ended: ((Error?) -> Void)?
    private var isKilled = false
    private var folderObserver: UUID?

    init(
        identifier: String,
        started: @escaping (any DarwinWorkerService) -> Void,
        ended: @escaping (Error?) -> Void
    ) {
        self.started = started
        self.ended = ended
        super.init()
        listener.delegate = self
        listener.resume()
        Self.launchGate.schedule { retryIfConcurrent in
            self.begin(identifier, retryIfConcurrent: retryIfConcurrent)
        }
    }

    private func begin(_ identifier: String, retryIfConcurrent: () -> Bool) {
        guard !lock.withLock({ isKilled }) else {
            end(nil)
            return
        }
        do {
            let extensionClass: AnyObject = DarwinExtensionLauncher.extensionClass!
            let instance = try unsafeBitCast(extensionClass, to: (any ExtensionClass).self)
                .makeExtension(identifier: identifier)
            instance.setInterruptionHandler { _ in
                self.end(nil)
            }
            _ = try instance.begin(options: 0, inputItems: [], endpoint: listener.endpoint)
            let isKilled = lock.withLock {
                if ended != nil {
                    self.instance = instance
                }
                return self.isKilled
            }
            if isKilled {
                instance.kill?(SIGKILL)
                end(nil)
            }
        } catch {
            if !lock.withLock({ isKilled }), retryIfConcurrent() {
                return
            }
            end(error)
        }
    }

    func listener(_: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let service = NSXPCInterface(with: DarwinWorkerService.self)
        service.setXPCType(
            XPC_TYPE_DICTIONARY,
            for: #selector(DarwinWorkerService.run(message:)),
            argumentIndex: 0,
            ofReply: false
        )
        connection.remoteObjectInterface = service
        connection.exportedInterface = NSXPCInterface(with: DarwinWorkerHost.self)
        connection.exportedObject = self
        connection.invalidationHandler = {
            self.end(nil)
        }
        let accepted = lock.withLock {
            guard !isKilled, ended != nil else { return false }
            self.connection = connection
            return true
        }
        guard accepted else { return false }
        connection.resume()
        return true
    }

    func workerDidStart() {
        let (started, connection) = lock.withLock {
            defer { self.started = nil }
            return (self.started, self.connection)
        }
        if let started, let connection {
            let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] error in
                self?.end(error)
            }
            let service = proxy as! any DarwinWorkerService
            // The folders go first, so that the programs find them open.
            nonisolated(unsafe) let folders = service
            let observer = SharedFolders.shared.observe {
                folders.access(folder: $0, token: Self.sandboxToken(for: $0), bookmark: try? $0.bookmarkData())
            }
            lock.withLock { folderObserver = observer }
            started(service)
        }
    }

    /// A token that lets another process into a folder which this one can access.
    private static func sandboxToken(for folder: URL) -> String? {
        typealias Issue = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UInt32) -> UnsafeMutablePointer<CChar>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_extension_issue_file"),
              let token = unsafeBitCast(symbol, to: Issue.self)(
                  "com.apple.app-sandbox.read-write", folder.resolvingSymlinksInPath().path, 0
              )
        else { return nil }
        defer { free(token) }
        return String(cString: token)
    }

    func kill() {
        let instance = lock.withLock {
            isKilled = true
            return self.instance
        }
        end(nil)
        instance?.kill?(SIGKILL)
    }

    private func end(_ error: Error?) {
        let (ended, connection) = lock.withLock {
            defer {
                self.ended = nil
                self.started = nil
                self.connection = nil
                self.instance = nil
            }
            return (self.ended, self.connection)
        }
        if let observer = lock.withLock({ folderObserver }) {
            SharedFolders.shared.removeObserver(observer)
        }
        listener.invalidate()
        connection?.invalidate()
        ended?(error)
    }
}
