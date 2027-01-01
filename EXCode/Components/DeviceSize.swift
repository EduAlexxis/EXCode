import Perception
import SwiftUI

extension UIDevice {
    /// The hardware, not the interface style: the unfolded iPhone Duo uses the iPad's style on a smaller screen.
    var isActualPad: Bool { model.hasPrefix("iPad") }
}

extension View {
    /// Text and symbols a step larger on iPad, whose screen leaves the standard size looking small.
    /// Anything bigger the user has chosen in iOS Settings still applies.
    func roomyOnPad() -> some View {
        dynamicTypeSize((UIDevice.current.isActualPad ? DynamicTypeSize.xLarge : .xSmall)...)
    }
}

extension View {
    /// The name at the top of a pop-up: large, and a size down on a narrow screen so that it stays on one line.
    func dialogTitle() -> some View { modifier(DialogTitle()) }
}

private struct DialogTitle: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content.font(sizeClass == .compact ? .title2.bold() : .largeTitle.bold())
        }
    }
}
