import Perception
import SwiftUI

enum SettingsCategory: CaseIterable, Identifiable {
    case general, appearance, keyboard, navigation
    case accounts, buildAndRun, components, agents, storage
    case about

    /// The categories as the sidebar spaces them.
    static let groups: [[SettingsCategory]] = [
        [.general, .appearance, .keyboard, .navigation],
        [.accounts, .buildAndRun, .components, .agents, .storage],
        [.about],
    ]

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .keyboard: "Keyboard"
        case .navigation: "Navigation"
        case .accounts: "Accounts"
        case .buildAndRun: "Build & Run"
        case .components: "Components"
        case .agents: "AI Agents"
        case .storage: "Storage"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .keyboard: "keyboard"
        case .navigation: "sidebar.left"
        case .accounts: "person"
        case .buildAndRun: "play"
        case .components: "square.3.layers.3d"
        case .agents: "sparkles"
        case .storage: "cylinder.split.1x2"
        case .about: "info.circle"
        }
    }
}

/// Takes the place of the launcher's sidebar while Settings is open.
struct SettingsSidebar: View {
    @Binding var selection: SettingsCategory
    let back: () -> Void

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button(action: back) {
                        Image(systemName: "chevron.backward")
                            .font(.title3.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect()
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Back to Projects")
                    Text("Settings").font(.title3.weight(.semibold))
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 12)

                ScrollView {
                    VStack(spacing: 24) {
                        ForEach(SettingsCategory.groups, id: \.self) { group in WithPerceptionTracking {
                            VStack(spacing: 4) {
                                ForEach(group) { category in WithPerceptionTracking {
                                    NavigationItem(title: category.title, symbol: category.symbol,
                                                   isSelected: selection == category) { selection = category }
 } }
                            }
 } }
                    }
                }
                .bouncesOnlyWhenNeeded()
            }
            .padding(12)
            .frame(maxHeight: .infinity)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 22))
        }
    }
}

/// The categories on a narrow screen.
struct SettingsList: View {
    @State private var search = ""

    var body: some View {
        WithPerceptionTracking {
            List {
                if !search.isEmpty {
                    ForEach(SettingsEntry.matching(search)) { entry in WithPerceptionTracking {
                        NavigationLink {
                            SettingsDetail(category: entry.category)
                        } label: {
                            Label(entry.title, systemImage: entry.category.symbol)
                        }
 } }
                }
                ForEach(search.isEmpty ? SettingsCategory.groups : [], id: \.self) { group in WithPerceptionTracking {
                    Section {
                        ForEach(group) { category in WithPerceptionTracking {
                            NavigationLink {
                                SettingsDetail(category: category)
                            } label: {
                                Label(category.title, systemImage: category.symbol)
                            }
 } }
                    }
 } }
            }
            .searchable(text: $search, prompt: "Search Settings")
            .navigationTitle("Settings")
        }
    }
}

/// One category.
struct SettingsDetail: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let category: SettingsCategory
    /// Where a search result leads. Nil on a narrow screen, where the list of categories has the search.
    var select: ((SettingsCategory) -> Void)?
    @State private var showsSearch = false

    var body: some View {
        WithPerceptionTracking {
            Group {
                switch category {
                case .general:
                    GeneralSettingsView()
                case .appearance:
                    AppearanceSettingsView()
                case .keyboard:
                    KeyboardSettingsView()
                case .buildAndRun:
                    BuildSettingsView()
                case .accounts:
                    AccountsSettingsView()
                case .components:
                    ComponentsSettingsView()
                case .agents:
                    AgentsSettingsView()
                case .navigation:
                    NavigationSettingsView()
                case .storage:
                    StorageSettingsView()
                case .about:
                    AboutSettingsView()
                }
            }
            // On a wide screen the sidebar already says where you are.
            .navigationTitle(sizeClass == .compact ? category.title : "")
            .inlineTitle()
            .toolbar {
                if select != nil {
                    Button("Search", systemImage: "magnifyingglass") { presentingDialog { showsSearch = true } }
                        .keyboardShortcut("f")
                }
            }
            .fullScreenCover(isPresented: $showsSearch) {
                DialogContainer { SettingsSearchDialog { select?($0) } }
            }
        }
    }
}
