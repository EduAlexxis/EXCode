import SafariServices
import SwiftUI

/// A web page inside EXCode, so that signing in doesn't send it to the background.
struct SafariView: UIViewControllerRepresentable {
    let url: URL
    let done: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        private let done: () -> Void

        init(done: @escaping () -> Void) { self.done = done }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { done() }
    }
}
