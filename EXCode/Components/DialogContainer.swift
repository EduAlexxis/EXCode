import Perception
import SwiftUI

extension EnvironmentValues {
    /// Closes the dialog that `DialogContainer` shows.
    @Entry var closeDialog: @MainActor () -> Void = {}
}

/// Changes what a `fullScreenCover` shows without it sliding the whole screen; `DialogContainer` animates instead.
@MainActor
func presentingDialog(_ change: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, change)
}

/// A dimmed screen with a card in the middle. The dim only fades, while the card also grows into place.
struct DialogContainer<Content: View>: View {
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false

    var body: some View {
        WithPerceptionTracking {
            ZStack {
                Color.black.opacity(isShown ? 0.6 : 0)
                    .ignoresSafeArea()
                content
                    .environment(\.closeDialog, close)
                    .opacity(isShown ? 1 : 0)
                    .scaleEffect(isShown || reduceMotion ? 1 : 0.94)
            }
            .sheetBackground(.clear)
            .onAppear {
                withAnimation(.smooth(duration: 0.25)) { isShown = true }
            }
        }
    }

    private func close() {
        animate(.easeIn(duration: 0.18), duration: 0.18) {
            isShown = false
        } completion: {
            presentingDialog { dismiss() }
        }
    }
}

extension View {
    /// For a full-screen page that can put a dialog over itself: the dialog's clear background is otherwise taken on
    /// by the page too, which then shows what is behind it.
    func coversWhatIsBehind() -> some View {
        sheetBackground(Color(.systemBackground))
    }
}
