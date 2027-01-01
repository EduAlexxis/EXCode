import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Like `fileImporter` for one file, but EXCode is handed a copy of its own. Opening the file where it is fails
    /// for installs from some signing services. The caller removes the copy with `removeImportedCopy`.
    func copyImporter(
        isPresented: Binding<Bool>, allowedContentTypes: [UTType], onCompletion: @escaping (Result<URL, any Error>) -> Void
    ) -> some View {
        background(CopyImporter(isPresented: isPresented, types: allowedContentTypes, completion: onCompletion))
    }
}

/// Removes `url` if it is a copy that `copyImporter` made.
nonisolated func removeImportedCopy(_ url: URL) {
    let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
    guard url.resolvingSymlinksInPath().path.hasPrefix(temporary + "/") else { return }
    try? FileManager.default.removeItem(at: url)
}

private struct CopyImporter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let types: [UTType]
    let completion: (Result<URL, any Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.finish = { url in
            isPresented = false
            if let url { completion(.success(url)) }
        }
        guard isPresented, !coordinator.isShowing else { return }
        coordinator.isShowing = true
        // Not in the middle of a view update.
        DispatchQueue.main.async {
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            picker.delegate = coordinator
            var top = controller.view.window?.rootViewController
            while let next = top?.presentedViewController { top = next }
            guard let top else {
                coordinator.isShowing = false
                isPresented = false
                return
            }
            top.present(picker, animated: true)
        }
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var isShowing = false
        var finish: (URL?) -> Void = { _ in }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            isShowing = false
            finish(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            isShowing = false
            finish(nil)
        }
    }
}
