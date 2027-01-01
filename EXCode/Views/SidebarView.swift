import Perception
import SwiftUI

struct SidebarView: View {
    @Binding var selection: SidebarSection
    @Binding var showsSettings: Bool
    var openTerminal: () -> Void = {}

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    // In the text's color: its own dark blue would be lost on a dark sidebar.
                    Image("Crowbar")
                        .resizable()
                        .frame(width: 30, height: 30)
                        .accessibilityHidden(true)
                    Text("EXCode")
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .padding(.leading, 12)
                .padding(.bottom, 12)

                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(Array(SidebarSection.allCases.enumerated()), id: \.element) { index, section in WithPerceptionTracking {
                            NavigationItem(
                                title: section.title,
                                symbol: section.symbol,
                                isSelected: selection == section
                            ) { selection = section }
                            .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
 } }
                    }
                }
                .bouncesOnlyWhenNeeded()

                if !FoldDeck.shared.isShowing {
                    NavigationItem(title: "Terminal", symbol: "apple.terminal", action: openTerminal)
                        .keyboardShortcut("t")
                    NavigationItem(title: "Settings", symbol: "gearshape") { showsSettings = true }
                        .keyboardShortcut(",")
                }
            }
            .padding(12)
            .frame(maxHeight: .infinity)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 22))
        }
    }
}

struct NavigationItem: View {
    let title: String
    let symbol: String
    var isSelected = false
    var badge: String?
    let action: () -> Void

    var body: some View {
        WithPerceptionTracking {
            Button(action: action) {
                HStack(spacing: 14) {
                    Image(systemName: symbol)
                        .font(.title3)
                        .frame(width: 26)
                    Text(title).lineLimit(1)
                    Spacer(minLength: 0)
                    if let badge {
                        Text(badge).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(isSelected ? AnyShapeStyle(.secondaryFill) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 12))
                .contentShape(.rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .hoverEffect()
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}
