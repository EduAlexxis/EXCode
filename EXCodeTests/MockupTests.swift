import SwiftUI
import XCTest
@testable import EXCode

final class MockupTests: XCTestCase {
    /// The previewed view keeps clear of the phone's island and home indicator.
    @MainActor func testScreenHasThePhonesSafeArea() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let preview = UIHostingController(rootView: ZStack {
            Color.orange.ignoresSafeArea()
            VStack { Text("Top"); Spacer(); Text("Bottom") }.font(.title)
        })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PhoneMockup(controller: preview).background(Color(.systemBackground)))
        window.makeKeyAndVisible()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(preview.view.safeAreaInsets.top, 59, accuracy: 1)
        XCTAssertEqual(preview.view.safeAreaInsets.bottom, 34, accuracy: 1)
        XCTAssertEqual(preview.view.bounds.size, CGSize(width: 393, height: 852))
        // The appearance picked for the preview reaches the view.
        for (scheme, style) in [(ColorScheme.dark, UIUserInterfaceStyle.dark), (.light, .light)] {
            window.rootViewController = UIHostingController(rootView: PhoneMockup(controller: preview, scheme: scheme))
            try await Task.sleep(for: .seconds(1))
            XCTAssertEqual(preview.traitCollection.userInterfaceStyle, style)
        }
        window.isHidden = true
    }
}
