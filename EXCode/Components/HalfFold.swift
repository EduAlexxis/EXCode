import Perception
import SwiftUI

extension View {
    /// Held half folded with the hinge across, as a laptop is, the app keeps to the half that stands up and the
    /// keyboard gets the half that lies flat.
    @ViewBuilder func keepsAboveFold(_ store: ProjectStore) -> some View {
        if #available(iOS 27.1, *) { modifier(AboveFold(store: store)) } else { self }
    }
}

@available(iOS 27.1, *)
private struct AboveFold: ViewModifier {
    @State private var isHalfOpen = false
    // Handed in: a type that needs a newer iOS would look in the environment the new way, and not find it.
    let store: ProjectStore
    @AppStorage(RootView.welcomed) private var isWelcomed = false
    private let deck = FoldDeck.shared
    /// This window, found from a view inside it.
    @State private var anchor = UIView()

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .background(Anchor(view: anchor).allowsHitTesting(false))
                .onHingeChange { _, context in
                    isHalfOpen = context.hinge?.status == .partiallyOpen
                    arrange()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
                    arrange()
                }
                .onAppear { UIDevice.current.beginGeneratingDeviceOrientationNotifications() }
                .onUpdate(of: deck.editors) { arrange() }
                .onUpdate(of: isWelcomed) { arrange() }
                .task(id: deck.isHalfFolded && deck.editors > 0) {
                    // As on a laptop, the keyboard stays: it comes back after a pop-up closes or anything else drops it.
                    while deck.isHalfFolded, deck.editors > 0, !Task.isCancelled {
                        if let window = anchor.window { Self.holdKeyboard(in: window) }
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                }
        }
    }

    private static func holdKeyboard(in window: UIWindow) {
        // Only the editor that's in front, and nobody else is being typed into.
        var front = window.rootViewController
        while let presented = front?.presentedViewController { front = presented }
        guard let view = front?.view, let editor = editor(in: view), !editor.isFirstResponder,
              firstResponder(in: window) == nil else { return }
        editor.becomeFirstResponder()
    }

    private static func firstResponder(in view: UIView) -> UIView? {
        view.isFirstResponder ? view : view.subviews.lazy.compactMap { firstResponder(in: $0) }.first
    }

    private func arrange() {
        Task {
            // After a turn has settled.
            try? await Task.sleep(for: .milliseconds(250))
            guard let window = anchor.window, let scene = window.windowScene else { return }
            let full = scene.coordinateSpace.bounds
            // With the hinge up and down, as a book is held, the whole screen stays the app's.
            let isLaptop = isHalfOpen && full.height > full.width
            var frame = full
            if isLaptop { frame.size.height = (full.height / 2).rounded(.down) }
            if deck.isHalfFolded != isLaptop { deck.isHalfFolded = isLaptop }
            // Below the main screen, the deck.
            var lower = full
            lower.origin.y = frame.maxY
            lower.size.height = full.height - frame.height
            deck.show(in: isLaptop && isWelcomed && deck.editors == 0 ? lower : nil, of: scene, store: store)
            guard window.frame != frame else { return }
            window.clipsToBounds = true
            UIView.animate(withDuration: 0.3) {
                window.frame = frame
                window.layoutIfNeeded()
            }
        }
    }

    private static func editor(in view: UIView) -> CodeTextView? {
        if let editor = view as? CodeTextView, editor.isEditable, !editor.isHidden { return editor }
        return view.subviews.lazy.compactMap { editor(in: $0) }.first
    }

    private struct Anchor: UIViewRepresentable {
        let view: UIView

        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ uiView: UIView, context: Context) {}
    }
}
