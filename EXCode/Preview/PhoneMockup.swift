import SwiftUI
import UIKit

/// The view being previewed: filling the space, or on the screen of a drawn iPhone, at that phone's own size and scaled
/// to fit. It's one view either way, as a preview that runs apart stays black once it is taken out and put back.
struct PhoneMockup: View {
    let controller: UIViewController
    var isFramed = true
    var scheme = ColorScheme.light

    // The screen in points, and where it sits in the PhoneFrame picture.
    private static let screen = CGSize(width: 393, height: 852)
    private static let frame = CGSize(width: 442.3, height: 891.1)
    private static let origin = CGPoint(x: 24.6, y: 19.2)
    private static let cornerRadius: CGFloat = 44
    /// What the status area and the home indicator take on the phone.
    private static let safeArea = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)

    /// `view` on the phone's screen, with nothing behind the phone.
    static func picture(framing view: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        return UIGraphicsImageRenderer(size: frame, format: format).image { context in
            context.cgContext.saveGState()
            let area = CGRect(origin: origin, size: screen)
            UIBezierPath(roundedRect: area, cornerRadius: cornerRadius).addClip()
            view.draw(in: area)
            context.cgContext.restoreGState()
            UIImage(named: "PhoneFrame")?.draw(in: CGRect(origin: .zero, size: frame))
        }
    }

    var body: some View {
        GeometryReader { space in
            let fitted = min((space.size.width - 24) / Self.frame.width, (space.size.height - 24) / Self.frame.height)
            let scale = isFramed ? max(fitted, 0.05) : 1
            let canvas = isFramed ? Self.frame : space.size
            let screen = isFramed ? Self.screen : space.size
            ZStack(alignment: .topLeading) {
                Screen(controller: controller, safeArea: isFramed ? Self.safeArea : .zero, scheme: scheme)
                    // What SwiftUI hands to the view's controller, over anything set on the controller itself.
                    .environment(\.colorScheme, scheme)
                    .frame(width: screen.width, height: screen.height)
                    .background(Color(.systemBackground).environment(\.colorScheme, scheme))
                    .clipShape(RoundedRectangle(cornerRadius: isFramed ? Self.cornerRadius : 0, style: .circular))
                    .offset(x: isFramed ? Self.origin.x : 0, y: isFramed ? Self.origin.y : 0)
                if isFramed {
                    Image("PhoneFrame")
                        .resizable()
                        .frame(width: Self.frame.width, height: Self.frame.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
            .scaleEffect(scale)
            .position(x: space.size.width / 2, y: space.size.height / 2)
        }
    }

    private struct Screen: UIViewControllerRepresentable {
        let controller: UIViewController
        let safeArea: UIEdgeInsets
        let scheme: ColorScheme

        func makeUIViewController(context: Context) -> UIViewController {
            apply()
            return controller
        }

        func updateUIViewController(_ controller: UIViewController, context: Context) {
            apply()
        }

        private func apply() {
            controller.additionalSafeAreaInsets = safeArea
            controller.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
            LivePreview.shared.appear(dark: scheme == .dark)
        }

        static func dismantleUIViewController(_ controller: UIViewController, coordinator: ()) {
            controller.additionalSafeAreaInsets = .zero
        }
    }
}
