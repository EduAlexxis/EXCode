import Foundation

/// What EXCode asks of the process that shows a preview.
@objc(EXCodePreviewChannel) protocol PreviewChannel {
    /// Loads the library at `path`, in the shared container, and shows its view. `failure` is nil when it worked.
    @objc(showLibrary:reply:)
    func show(library path: String, reply: @escaping @Sendable (_ failure: String?) -> Void)
}
