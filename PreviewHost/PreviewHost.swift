import ExtensionKit
import Observation
import SwiftUI
import UIKit

/// Shows the preview in a process of its own, so that a view that crashes takes only this down. The extension's entry
/// point is in Entry.swift, which the build writes.
@MainActor let previewScene = AppExtensionSceneConfiguration(PrimitiveAppExtensionScene(id: "preview") {
    Screen()
} onConnection: { connection in
    connection.exportedInterface = NSXPCInterface(with: PreviewChannel.self)
    connection.exportedObject = Loader()
    connection.resume()
    return true
})

@MainActor @Observable
private final class Shown {
    static let shared = Shown()
    var controller: UIViewController?
    var style = UIUserInterfaceStyle.unspecified
}

private final class Loader: NSObject, PreviewChannel {
    func picture(reply: @escaping @Sendable (Data?) -> Void) {
        Task { @MainActor in
            guard let view = Shown.shared.controller?.viewIfLoaded, view.bounds.width > 0 else { return reply(nil) }
            reply(UIGraphicsImageRenderer(bounds: view.bounds).pngData { _ in
                view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
            })
        }
    }

    func appear(dark: Bool) {
        Task { @MainActor in Shown.shared.style = dark ? .dark : .light }
    }

    func show(library path: String, reply: @escaping @Sendable (String?) -> Void) {
        Task { @MainActor in
            guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL), let symbol = dlsym(handle, "excodePreview") else {
                return reply("iOS didn’t load the preview. \(dlerror().map { String(cString: $0) } ?? "")")
            }
            let make = unsafeBitCast(symbol, to: (@convention(c) () -> UnsafeMutableRawPointer).self)
            Shown.shared.controller = Unmanaged<UIViewController>.fromOpaque(make()).takeRetainedValue()
            reply(nil)
        }
    }
}

private struct Screen: View {
    var body: some View {
        if let controller = Shown.shared.controller {
            Hosted(controller: controller, style: Shown.shared.style).id(ObjectIdentifier(controller)).ignoresSafeArea()
        }
    }

    private struct Hosted: UIViewControllerRepresentable {
        let controller: UIViewController
        let style: UIUserInterfaceStyle

        func makeUIViewController(context: Context) -> UIViewController {
            apply(to: controller)
            return controller
        }

        func updateUIViewController(_ controller: UIViewController, context: Context) {
            apply(to: controller)
        }

        /// On the window: set on the view's controller alone, it gives way to what the window says.
        private func apply(to controller: UIViewController) {
            let style = style
            controller.overrideUserInterfaceStyle = style
            // There is no window yet when the view is first made.
            Task { @MainActor in controller.view.window?.overrideUserInterfaceStyle = style }
        }
    }
}
