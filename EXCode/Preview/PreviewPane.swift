import Perception
import SwiftUI

/// The view being written, beside the code, built again when typing pauses.
struct PreviewPane: View {
    let folder: URL
    let model: EditorModel
    private let preview = LivePreview.shared
    @State private var pending: Task<Void, Never>?
    /// Off to begin with: a button in the view runs for real, inside EXCode.
    @State private var takesTouches = false

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("Preview").font(.subheadline.weight(.semibold))
                    if preview.isBuilding { ProgressView().controlSize(.small) }
                    Spacer()
                    Button { takesTouches.toggle() } label: {
                        Image(systemName: takesTouches ? "hand.tap.fill" : "hand.tap")
                            .foregroundStyle(takesTouches ? Color.accentColor : .primary)
                            .frame(width: 44, height: 40).contentShape(.rect)
                    }
                    .accessibilityLabel(takesTouches ? "Stop Using the Preview" : "Use the Preview")
                    Button { refresh(byHand: true) } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 40).contentShape(.rect)
                    }
                    .accessibilityLabel("Refresh Preview")
                }
                .buttonStyle(.plain)
                .padding(.leading, 16)
                .frame(height: 40)
                Divider()
                if let controller = preview.controller {
                    Hosted(controller: controller).id(ObjectIdentifier(controller))
                        .allowsHitTesting(takesTouches)
                } else {
                    UnavailableView {
                        Label(preview.isBuilding ? "Building Preview…" : "No Preview", systemImage: "eye")
                    } description: {
                        Text(preview.isBuilding ? "The first one takes the longest." : preview.failure ?? "")
                    }
                    .frame(maxHeight: .infinity)
                }
                if let failure = preview.failure, preview.controller != nil {
                    Divider()
                    ScrollView {
                        Text(failure).font(.system(.caption, design: .monospaced)).foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    }
                    .frame(maxHeight: 120)
                }
            }
            .onAppear { refresh() }
            .onUpdate(of: model.activeID) { refresh() }
            // Typing starts the wait over.
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidChangeNotification)) { _ in
                pending?.cancel()
                pending = Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    if !Task.isCancelled { refresh() }
                }
            }
            .onDisappear { pending?.cancel() }
        }
    }

    private func refresh(byHand: Bool = false) {
        // The build reads the files.
        model.saveAll()
        preview.refresh(folder: folder, file: model.active?.url, byHand: byHand)
    }

    private struct Hosted: UIViewControllerRepresentable {
        let controller: UIViewController

        func makeUIViewController(context: Context) -> UIViewController { controller }
        func updateUIViewController(_ controller: UIViewController, context: Context) {}
    }
}
