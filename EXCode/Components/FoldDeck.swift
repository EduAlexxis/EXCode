import Perception
import SwiftUI

/// What the half lying flat offers on the main screen, where there's nothing to type and so no keyboard.
@Perceptible @MainActor
final class FoldDeck {
    static let shared = FoldDeck()

    enum Request: Equatable {
        /// `resume` opens the project at an address: the last one, or the one just picked.
        case resume(URL), new, clone, terminal, settings
    }

    /// Asked for on the lower half, for the main screen to carry out.
    var request: Request?
    /// Editors on screen. Their lower half is the keyboard's.
    var editors = 0
    /// Held half folded as a laptop is.
    var isHalfFolded = false
    /// The deck is on screen, so what it offers needn't be shown above it too.
    private(set) var isShowing = false

    @PerceptionIgnored private var window: UIWindow?

    private init() {}

    /// Puts the deck in `frame`, or takes it away when there is none.
    func show(in frame: CGRect?, of scene: UIWindowScene, store: ProjectStore) {
        if isShowing != (frame != nil) { isShowing = frame != nil }
        guard let frame else {
            window?.isHidden = true
            window = nil
            return
        }
        if window?.windowScene !== scene {
            let made = DeckWindow(windowScene: scene)
            made.rootViewController = UIHostingController(rootView: FoldDeckView().environment(store))
            window = made
            made.isHidden = false
            Preferences.applyAppearance()
        }
        window?.frame = frame
    }

    /// Not typed into unless something is up in it, so touching it leaves the rest of the app as it was.
    private final class DeckWindow: UIWindow {
        override var canBecomeKey: Bool { rootViewController?.presentedViewController != nil }
    }
}

private struct FoldDeckView: View {
    @Environment(ProjectStore.self) private var store
    private let engine = MacEngine.shared
    @State private var showsImporter = false

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 16) {
                if let project = store.projects.first(where: \.isRecent) {
                    Button { FoldDeck.shared.request = .resume(project.url) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "play.fill").font(.title3).foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Continue \(project.name)").font(.headline)
                                Text(project.location).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.tertiary)
                        }
                        .padding(18)
                        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24))
                    }
                }
                HStack(spacing: 12) {
                    card("New", "plus") { FoldDeck.shared.request = .new }
                    card("Open", "folder") { showsImporter = true }
                    card("Clone", "arrow.triangle.branch") { FoldDeck.shared.request = .clone }
                    card("Terminal", "apple.terminal") { FoldDeck.shared.request = .terminal }
                    card("Settings", "gearshape") { FoldDeck.shared.request = .settings }
                }
                if engine.state == .running {
                    Label("macOS is running", systemImage: "circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .symbolRenderingMode(.palette)
                        .imageScale(.small)
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 560)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(.systemBackground))
            // Picked down here, where it was asked for.
            .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.folder, .item]) { result in
                if case .success(let url) = result { FoldDeck.shared.request = .resume(url) }
            }
        }
    }

    private func card(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(height: 30)
                Text(title).font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 96)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24))
        }
    }
}
