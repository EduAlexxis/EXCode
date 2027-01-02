import ExtensionFoundation
import ExtensionKit
import UIKit

@available(iOS 26.0, *)
extension AppExtensionPoint {
    @Definition
    static var preview: AppExtensionPoint {
        Name("excode-preview")
        UserInterface()
    }
}

@available(iOS 26.0, *)
/// The screen of the extension that runs previews, inside EXCode's own.
@MainActor
final class PreviewProcess: NSObject, EXHostViewControllerDelegate {
    let controller = EXHostViewController()

    /// The view crashed, or the system ended the extension.
    private let ended: () -> Void
    private var library: String
    private var connection: NSXPCConnection?
    private var shown: ((String?) -> Void)?
    var isDark: Bool? {
        didSet { sendAppearance() }
    }

    /// Nil when the extension can't be found, and the preview then has to run inside EXCode.
    static func start(library: String, shown: @escaping (String?) -> Void, ended: @escaping () -> Void) async -> PreviewProcess? {
        guard let monitor = try? await AppExtensionPoint.Monitor(appExtensionPoint: .preview) else { return nil }
        for _ in 0..<20 where monitor.identities.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        guard let identity = monitor.identities.first else { return nil }
        let process = PreviewProcess(library: library, shown: shown, ended: ended)
        process.controller.delegate = process
        process.controller.configuration = .init(appExtension: identity, sceneID: "preview")
        return process
    }

    private init(library: String, shown: @escaping (String?) -> Void, ended: @escaping () -> Void) {
        self.library = library
        self.shown = shown
        self.ended = ended
    }

    /// Shows another build in the same process.
    func show(library: String, shown: @escaping (String?) -> Void) {
        self.library = library
        self.shown = shown
        send()
    }

    func hostViewControllerDidActivate(_ viewController: EXHostViewController) {
        do {
            let connection = try viewController.makeXPCConnection()
            connection.remoteObjectInterface = NSXPCInterface(with: PreviewChannel.self)
            connection.resume()
            self.connection = connection
            sendAppearance()
            send()
        } catch {
            shown?(error.localizedDescription)
        }
    }

    func hostViewControllerWillDeactivate(_ viewController: EXHostViewController, error: (any Error)?) {
        connection?.invalidate()
        connection = nil
        ended()
    }

    func picture() async -> Data? {
        guard let connection else { return nil }
        return await withCheckedContinuation { continuation in
            // Only one of the two is called.
            let channel = connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: nil) } as? PreviewChannel
            guard let channel else { return continuation.resume(returning: nil) }
            channel.picture { continuation.resume(returning: $0) }
        }
    }

    private func sendAppearance() {
        guard let connection, let isDark else { return }
        (connection.remoteObjectProxy as? PreviewChannel)?.appear(dark: isDark)
    }

    private func send() {
        guard let connection, let shown else { return }
        self.shown = nil
        nonisolated(unsafe) let done = shown
        let channel = connection.remoteObjectProxyWithErrorHandler { error in
            let reason = error.localizedDescription
            Task { @MainActor in done(reason) }
        } as? PreviewChannel
        channel?.show(library: library) { failure in Task { @MainActor in done(failure) } }
    }
}
