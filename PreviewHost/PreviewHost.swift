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
}

private final class Loader: NSObject, PreviewChannel {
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
            Hosted(controller: controller).id(ObjectIdentifier(controller)).ignoresSafeArea()
        }
    }

    private struct Hosted: UIViewControllerRepresentable {
        let controller: UIViewController

        func makeUIViewController(context: Context) -> UIViewController { controller }
        func updateUIViewController(_ controller: UIViewController, context: Context) {}
    }
}
