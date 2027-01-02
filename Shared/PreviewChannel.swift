import Foundation

/// What EXCode asks of the process that shows a preview.
@objc(EXCodePreviewChannel) protocol PreviewChannel {
    /// Loads the library at `path`, in the shared container, and shows its view. `failure` is nil when it worked.
    @objc(showLibrary:reply:)
    func show(library path: String, reply: @escaping @Sendable (_ failure: String?) -> Void)
    /// Light or dark, which the other process doesn't take from the screen it appears on.
    func appear(dark: Bool)
    /// A PNG of the view as it is now, which only its own process can draw. Nil without one.
    @objc(pictureWithReply:)
    func picture(reply: @escaping @Sendable (_ png: Data?) -> Void)
}
