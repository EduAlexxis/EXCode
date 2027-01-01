import Perception
import SwiftUI

struct LauncherView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ProjectStore.self) private var store
    @State private var section = Preferences.isOn(Preferences.startsOnRecents) ? SidebarSection.recents : .onDevice
    @State private var showsSettings = false
    @State private var showsTerminal = false
    @State private var category = SettingsCategory.general

    var body: some View {
        WithPerceptionTracking {
            GeometryReader { geometry in WithPerceptionTracking {
                let isCompact = sizeClass == .compact

                HStack(spacing: 0) {
                    if !isCompact {
                        ZStack {
                            if showsSettings {
                                SettingsSidebar(selection: $category) { showsSettings = false }
                                    .transition(swap)
                            } else {
                                SidebarView(selection: $section, showsSettings: $showsSettings) { showsTerminal = true }
                                    .transition(swap)
                            }
                        }
                        // The panel stays put while its contents change.
                        .background(Color(.secondarySystemBackground))
                        .clipShape(.rect(cornerRadius: 22))
                        .frame(width: min(max(geometry.size.width * 0.24, 230), 340))
                        .padding([.leading, .vertical], 14)
                        // The keyboard belongs to the browser and dialogs; keep the sidebar still.
                        .ignoresSafeArea(edges: .bottom)
                    }

                    // A stack for each, so that a page's title and buttons fade along with it.
                    ZStack {
                        if showsSettings {
                            NavigationStack {
                                Group {
                                    if isCompact { SettingsList() } else { SettingsDetail(category: category) { category = $0 } }
                                }
                                .toolbar {
                                    if isCompact {
                                        ToolbarItem(placement: .topBarLeading) {
                                            Button("Back to Projects", systemImage: "chevron.backward") { showsSettings = false }
                                        }
                                    }
                                }
                            }
                            // Pages pushed inside one category don't stay when another is picked.
                            .id(category)
                            .transition(swap)
                        } else {
                            NavigationStack {
                                ProjectBrowserView(section: section)
                                    .toolbar {
                                        if isCompact {
                                            ToolbarItem(placement: .topBarLeading) { compactMenu }
                                        }
                                    }
                            }
                            .transition(swap)
                        }
                    }
                }
                .background(Color(.systemBackground))
                .animation(UIDevice.current.isActualPad ? .default : nil, value: showsSettings)
 } }
            // The half-fold deck's buttons act on the projects, so Settings steps aside for all but its own.
            .onUpdate(of: FoldDeck.shared.request) {
                guard let request = FoldDeck.shared.request else { return }
                if request == .terminal {
                    showsTerminal = true
                    FoldDeck.shared.request = nil
                    return
                }
                showsSettings = request == .settings
                if request == .settings { FoldDeck.shared.request = nil }
            }
            .fullScreenCover(isPresented: $showsTerminal) { WithPerceptionTracking { TerminalScreen() } }
            // Picks up files added or removed in the Files app.
            .onUpdate(of: scenePhase) { if scenePhase == .active { store.reload() } }
            .task { await store.connectToCloud() }
        }
    }

    /// The old contents leave before the new ones arrive, so that text never overlaps.
    private var swap: AnyTransition {
        // On a phone the bar's glass buttons would slide and reshape along with the page.
        guard UIDevice.current.isActualPad else { return .identity }
        let arrival: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 10))
        return .asymmetric(
            insertion: arrival.animation(.easeOut(duration: 0.22).delay(0.1)),
            removal: .opacity.animation(.easeIn(duration: 0.1))
        )
    }

    private var compactMenu: some View {
        Menu("Browse", systemImage: "sidebar.leading") {
            Picker("Location", selection: $section) {
                ForEach(SidebarSection.allCases) { section in
                    Label(section.title, systemImage: section.symbol)
                        .tag(section)
                }
            }
            if !FoldDeck.shared.isShowing {
                Divider()
                Button("Terminal", systemImage: "apple.terminal") { showsTerminal = true }
                Button("Settings", systemImage: "gearshape") { showsSettings = true }
            }
        }
    }
}

#Preview {
    LauncherView()
        .environment(ProjectStore())
}
