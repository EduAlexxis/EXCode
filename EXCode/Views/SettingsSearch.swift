import Perception
import SwiftUI

/// One thing Settings has, and the page it is on.
struct SettingsEntry: Identifiable {
    let title: String
    let category: SettingsCategory
    var words = ""
    var id: String { "\(category.title) \(title)" }

    static let all: [SettingsEntry] = [
        .init(title: "Reopen Last Project", category: .general, words: "start launch"),
        .init(title: "Start on Recents", category: .general),
        .init(title: "Show File Extensions", category: .general),
        .init(title: "Confirm Before Deleting Files", category: .general),
        .init(title: "Autosave", category: .general),
        .init(title: "Restore Open Files", category: .general, words: "tabs"),
        .init(title: "Theme", category: .appearance, words: "dark light"),
        .init(title: "Font Size", category: .appearance, words: "text"),
        .init(title: "Wrap Lines", category: .appearance),
        .init(title: "UI Preview", category: .appearance, words: "canvas swiftui"),
        .init(title: "Keyboard Shortcuts", category: .keyboard, words: "keys command"),
        .init(title: "Show Files When a Project Opens", category: .navigation, words: "sidebar navigator"),
        .init(title: "Show Hidden Files", category: .navigation, words: "dot gitignore"),
        .init(title: "Open Files in the Same Tab", category: .navigation),
        .init(title: "Swipe to Go Back", category: .navigation, words: "gesture"),
        .init(title: "Apple Accounts", category: .accounts, words: "sign in team certificate"),
        .init(title: "GitHub", category: .accounts, words: "sign in token"),
        .init(title: "Commit Name", category: .general, words: "git author"),
        .init(title: "Signing Certificate", category: .buildAndRun, words: "p12 import"),
        .init(title: "Pairing", category: .buildAndRun, words: "install device vpn"),
        .init(title: "Show Console When Building", category: .buildAndRun),
        .init(title: "Verbose Output", category: .buildAndRun, words: "log"),
        .init(title: "Open App After Installing", category: .buildAndRun),
        .init(title: "Show App Logs", category: .buildAndRun, words: "console crash"),
        .init(title: "Logs in Picture in Picture", category: .buildAndRun),
        .init(title: "Advanced Debugger", category: .buildAndRun, words: "breakpoint debug"),
        .init(title: "macOS", category: .components, words: "start engine"),
        .init(title: "Xcode", category: .components, words: "download install xip"),
        .init(title: "Claude Code", category: .agents, words: "ai agent anthropic"),
        .init(title: "Codex", category: .agents, words: "ai agent openai"),
        .init(title: "Grok Build", category: .agents, words: "ai agent xai"),
        .init(title: "OpenCode", category: .agents, words: "ai agent deepseek"),
        .init(title: "Freebuff", category: .agents, words: "ai agent codebuff"),
        .init(title: "Build Files", category: .storage, words: "derived data clear space"),
        .init(title: "Debugger Files", category: .storage, words: "symbols space"),
        .init(title: "Previews", category: .storage, words: "space"),
        .init(title: "Xcode Downloads", category: .storage, words: "cache space"),
        .init(title: "Version", category: .about),
        .init(title: "Memory", category: .buildAndRun, words: "full standard limit entitlement"),
        .init(title: "Diagnostic Log", category: .about, words: "logs error bug report"),
        .init(title: "Indent Using", category: .general, words: "tabs spaces"),
        .init(title: "Indent Width", category: .general, words: "tab size"),
        .init(title: "Close Brackets and Quotes", category: .general, words: "pairs braces"),
        .init(title: "Code Suggestions", category: .general, words: "autocomplete completion"),
        .init(title: "Live Issues", category: .general, words: "errors warnings"),
        .init(title: "Trim Trailing Spaces", category: .general, words: "whitespace"),
        .init(title: "Keep Screen Awake", category: .general, words: "lock sleep"),
        .init(title: "Syntax Colors", category: .appearance, words: "theme highlight"),
        .init(title: "Font", category: .appearance, words: "menlo courier"),
        .init(title: "Line Spacing", category: .appearance),
        .init(title: "Line Numbers", category: .appearance, words: "gutter"),
        .init(title: "Highlight Current Line", category: .appearance, words: "cursor"),
        .init(title: "Indentation Guides", category: .appearance),
        .init(title: "Page Guide", category: .appearance, words: "column ruler"),
        .init(title: "Terms of Use", category: .about, words: "conditions privacy warranty legal"),
        .init(title: "Acknowledgements", category: .about, words: "licenses credits"),
    ]

    /// Every word typed has to be somewhere in the entry or in its page's name.
    static func matching(_ text: String) -> [SettingsEntry] {
        let typed = text.split(separator: " ")
        guard !typed.isEmpty else { return [] }
        return all.filter { entry in
            let known = "\(entry.title) \(entry.category.title) \(entry.words)"
            return typed.allSatisfy { known.localizedStandardContains($0) }
        }
    }
}

/// The search pop-up of the wide layout. Picking a result opens its page.
struct SettingsSearchDialog: View {
    let select: (SettingsCategory) -> Void
    @Environment(\.closeDialog) private var close
    @State private var text = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        WithPerceptionTracking {
            DialogCard(title: "Search Settings") {
                VStack(spacing: 12) {
                    TextField("Search", text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isTyping)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 46)
                        .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
                        .onSubmit { if let first = SettingsEntry.matching(text).first { open(first) } }
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(SettingsEntry.matching(text)) { entry in WithPerceptionTracking {
                                Button { open(entry) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: entry.category.symbol).frame(width: 28)
                                        Text(entry.title).foregroundStyle(Color.primary)
                                        Spacer(minLength: 8)
                                        Text(entry.category.title).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    .frame(minHeight: 46)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .hoverEffect()
                                Divider()
 } }
                            if !text.isEmpty, SettingsEntry.matching(text).isEmpty {
                                Text("No settings match.").foregroundStyle(.secondary).padding(.top, 20)
                            }
                        }
                    }
                }
            }
            .onAppear { isTyping = true }
        }
    }

    private func open(_ entry: SettingsEntry) {
        select(entry.category)
        close()
    }
}
