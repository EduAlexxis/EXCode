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
    @AppStorage("editor.previewInPhone") private var showsPhone = false
    /// "light" or "dark" once picked here. Until then the preview looks as EXCode does.
    @AppStorage("editor.previewAppearance") private var appearance = ""
    @Environment(\.colorScheme) private var systemScheme

    @State private var shared: Picture?

    private struct Picture: Identifiable {
        let id = UUID()
        let file: URL
    }

    private var scheme: ColorScheme {
        appearance.isEmpty ? systemScheme : appearance == "dark" ? .dark : .light
    }

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("Preview").font(.subheadline.weight(.semibold))
                    if preview.isBuilding { ProgressView().controlSize(.small) }
                    Spacer()
                    Button { showsPhone.toggle() } label: {
                        Image(systemName: "iphone")
                            .foregroundStyle(showsPhone ? Color.accentColor : .primary)
                            .frame(width: 44, height: 40).contentShape(.rect)
                    }
                    .accessibilityLabel(showsPhone ? "Hide the iPhone Frame" : "Show in an iPhone Frame")
                    Button { appearance = scheme == .dark ? "light" : "dark" } label: {
                        Image(systemName: scheme == .dark ? "moon" : "sun.max")
                            .frame(width: 44, height: 40).contentShape(.rect)
                    }
                    .accessibilityLabel(scheme == .dark ? "Show in Light Mode" : "Show in Dark Mode")
                    Button { Task { await share() } } label: {
                        Image(systemName: "square.and.arrow.up").frame(width: 44, height: 40).contentShape(.rect)
                    }
                    .disabled(preview.controller == nil)
                    .accessibilityLabel("Share a Picture of the Preview")
                    .popover(item: $shared) { ShareSheet(file: $0.file) }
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
                    PhoneMockup(controller: controller, isFramed: showsPhone, scheme: scheme)
                        .id(ObjectIdentifier(controller))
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

    /// Saves the picture as a file, so that it has a name wherever it is sent, and offers it.
    private func share() async {
        guard var picture = await preview.picture() else { return }
        if showsPhone { picture = PhoneMockup.picture(framing: picture) }
        let name = model.active?.url.deletingPathExtension().lastPathComponent ?? "Preview"
        let file = URL.temporaryDirectory.appending(path: "\(name).png")
        guard (try? picture.pngData()?.write(to: file)) != nil else { return }
        shared = Picture(file: file)
    }

    private struct ShareSheet: UIViewControllerRepresentable {
        let file: URL

        func makeUIViewController(context: Context) -> UIActivityViewController {
            UIActivityViewController(activityItems: [file], applicationActivities: nil)
        }

        func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
    }

    private func refresh(byHand: Bool = false) {
        // The build reads the files.
        model.saveAll()
        preview.refresh(folder: folder, file: model.active?.url, byHand: byHand)
    }
}
