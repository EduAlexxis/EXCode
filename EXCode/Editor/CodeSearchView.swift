import Perception
import SwiftUI

/// A search box with a button that empties it.
struct SearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 4) {
                TextField(prompt, text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !text.isEmpty {
                    Button { text = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Search")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, text.isEmpty ? 12 : 0)
            .frame(minHeight: 36)
            .background(.tertiaryFill, in: .rect(cornerRadius: 10))
        }
    }
}

/// Searches the code in every file of the project, as a pop-up over the editor.
struct CodeSearchDialog: View {
    @Environment(\.closeDialog) private var close
    let root: URL
    /// Kept by the editor, so the results are still there next time.
    @Binding var query: String
    let open: (EditorModel.Match) -> Void

    @State private var matches: [EditorModel.Match] = []
    @State private var isSearching = false
    @FocusState private var isFocused: Bool

    var body: some View {
        WithPerceptionTracking {
            DialogCard(title: "Find in Files") {
                VStack(spacing: 10) {
                    SearchField(prompt: "Search the code", text: $query)
                        .focused($isFocused)
                    if matches.isEmpty {
                        UnavailableView(
                            query.count < 2 ? "Search All Files" : isSearching ? "Searching…" : "No Results",
                            systemImage: "text.magnifyingglass",
                            description: Text(query.count < 2 ? "Type at least two characters." : "")
                        )
                        .frame(maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                ForEach(matches, content: row)
                            }
                        }
                    }
                }
            }
            .onAppear { WithPerceptionTracking { isFocused = true } }
            // Reads the files once typing pauses.
            .task(id: query) {
                matches = []
                isSearching = query.count > 1
                guard isSearching else { return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                let found = await EditorModel.matches(of: query, in: root)
                guard !Task.isCancelled else { return }
                matches = found
                isSearching = false
            }
        }
    }

    private func row(_ match: EditorModel.Match) -> some View {
        Button {
            close()
            open(match)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(match.url.lastPathComponent):\(match.line)").font(.caption).foregroundStyle(.secondary)
                Text(match.text).font(.system(.footnote, design: .monospaced)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
