import Perception
import SwiftUI

/// A page of preferences: groups of rows, starting at the top.
struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            ScrollView {
                VStack(spacing: 16) { content }
                    .frame(maxWidth: .infinity)
                    .padding(20)
            }
            .bouncesOnlyWhenNeeded()
        }
    }
}

/// A group of rows.
struct SettingsPanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 12) { content }
                .padding(18)
                .frame(maxWidth: 720)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24))
        }
    }
}

/// The name over a group of rows.
private struct SettingsHeading: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        WithPerceptionTracking {
            Text(title).font(.headline).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
        }
    }
}

struct GeneralSettingsView: View {
    @AppStorage(Preferences.reopensLastProject) private var reopens = false
    @AppStorage(Preferences.startsOnRecents) private var startsOnRecents = true
    @AppStorage(Preferences.showsExtensions) private var showsExtensions = true
    @AppStorage(Preferences.confirmsDeletion) private var confirmsDeletion = true
    @AppStorage(Preferences.autosaves) private var autosaves = true
    @AppStorage(Preferences.restoresTabs) private var restoresTabs = true
    @AppStorage(GitIdentity.nameKey) private var commitName = ""
    @AppStorage(EditorPreferences.indentsWithTabs) private var indentsWithTabs = false
    @AppStorage(EditorPreferences.indentWidth) private var indentWidth = 4
    @AppStorage(EditorPreferences.closesPairs) private var closesPairs = true
    @AppStorage(EditorPreferences.trimsSpace) private var trimsSpace = false
    @AppStorage(EditorPreferences.completes) private var completes = true
    @AppStorage(EditorPreferences.showsLiveIssues) private var showsLiveIssues = true
    @AppStorage(EditorPreferences.keepsAwake) private var keepsAwake = false

    var body: some View {
        WithPerceptionTracking {
            SettingsPage {
                SettingsPanel {
                    Toggle("Reopen Last Project", isOn: $reopens)
                    Divider()
                    Toggle(isOn: $startsOnRecents) {
                        Text("Start on Recents")
                        Text("Off starts on the projects on this device.")
                    }
                }
                SettingsPanel {
                    Toggle("Show File Extensions", isOn: $showsExtensions)
                    Divider()
                    Toggle("Confirm Before Deleting Files", isOn: $confirmsDeletion)
                    Divider()
                    Toggle(isOn: $autosaves) {
                        Text("Autosave")
                        Text("Saves while you type. Closing a file, building and leaving EXCode always save.")
                    }
                    Divider()
                    Toggle(isOn: $restoresTabs) {
                        Text("Restore Open Files")
                        Text("A project comes back with the tabs it had.")
                    }
                }
                SettingsPanel {
                    SettingsHeading("Indentation")
                    Divider()
                    LabeledContent("Indent Using") {
                        Picker("Indent Using", selection: $indentsWithTabs) {
                            Text("Spaces").tag(false)
                            Text("Tabs").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 220)
                    }
                    Divider()
                    LabeledContent("Indent Width") {
                        Picker("Indent Width", selection: $indentWidth) {
                            ForEach([2, 4, 8], id: \.self) { Text("\($0)").tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 220)
                    }
                }
                SettingsPanel {
                    SettingsHeading("Typing")
                    Divider()
                    Toggle(isOn: $closesPairs) {
                        Text("Close Brackets and Quotes")
                        Text("Typing an opening one adds the closing one.")
                    }
                    Divider()
                    Toggle(isOn: $completes) {
                        Text("Code Suggestions")
                        Text("Offers names while you type.")
                    }
                    Divider()
                    Toggle(isOn: $showsLiveIssues) {
                        Text("Live Issues")
                        Text("Marks errors and warnings as you type, not only when you build.")
                    }
                    Divider()
                    Toggle(isOn: $trimsSpace) {
                        Text("Trim Trailing Spaces")
                        Text("Removes spaces at the ends of lines when saving.")
                    }
                }
                SettingsPanel {
                    Toggle(isOn: $keepsAwake) {
                        Text("Keep Screen Awake")
                        Text("The screen doesn’t lock by itself while EXCode is in front.")
                    }
                    .onUpdate(of: keepsAwake) { UIApplication.shared.isIdleTimerDisabled = keepsAwake }
                }
                SettingsPanel {
                    LabeledContent {
                        // Left empty, it's the GitHub account's.
                        TextField(GitIdentity.name(typed: "").isEmpty ? "Your name" : GitIdentity.name(typed: ""), text: $commitName)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Text("Commit Name")
                        Text("Written into each commit you make.")
                    }
                    .frame(minHeight: 32)
                }
            }
        }
    }
}

/// How EXCode and the code in it look.
struct AppearanceSettingsView: View {
    var body: some View {
        WithPerceptionTracking {
            SettingsPage {
                SettingsPanel { AppearanceRows() }
            }
        }
    }
}

/// The same choices without leaving the editor.
struct AppearanceDialog: View {
    var body: some View {
        WithPerceptionTracking {
            DialogCard(title: "Appearance") {
                ScrollView {
                    VStack(spacing: 12) { AppearanceRows() }.padding(.top, 8)
                }
            }
        }
    }
}

private struct AppearanceRows: View {
    @AppStorage(Preferences.appearance) private var appearance = Preferences.Appearance.system
    @AppStorage(Preferences.fontSize) private var storedSize = 0
    @AppStorage(Preferences.wrapsLines) private var wrapsLines = true
    @AppStorage(Preferences.showsUIPreview) private var showsUIPreview = false
    @AppStorage(EditorPreferences.theme) private var theme = EditorPreferences.Theme.standard
    @AppStorage(EditorPreferences.typeface) private var typeface = EditorPreferences.Typeface.system
    @AppStorage(EditorPreferences.lineSpacing) private var spacing = EditorPreferences.Spacing.tight
    @AppStorage(EditorPreferences.showsLineNumbers) private var showsLineNumbers = true
    @AppStorage(EditorPreferences.highlightsLine) private var highlightsLine = !UIDevice.current.isActualPad
    @AppStorage(EditorPreferences.showsGuides) private var showsGuides = true
    @AppStorage(EditorPreferences.pageGuide) private var pageGuide = 0

    private var size: Binding<Int> {
        Binding(get: { storedSize == 0 ? Preferences.defaultFontSize : storedSize }, set: { storedSize = $0 })
    }

    var body: some View {
        WithPerceptionTracking {
            LabeledContent("Theme") {
                IconTabs(items: Preferences.Appearance.allCases.map {
                    let name = $0.rawValue
                    return ($0, name, name == "Light" ? "sun.max" : name == "Dark" ? "moon" : "circle.lefthalf.filled")
                }, selection: $appearance)
                .frame(maxWidth: 280)
            }
            .frame(minHeight: 36)
            .onUpdate(of: appearance) { Preferences.applyAppearance() }
            Divider()
            choice("Syntax Colors", $theme) { ForEach(EditorPreferences.Theme.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Divider()
            choice("Font", $typeface) { ForEach(EditorPreferences.Typeface.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Divider()
            Stepper(value: size, in: 11...28) {
                LabeledContent("Font Size", value: "\(size.wrappedValue) pt")
                    .padding(.trailing, 8)
            }
            .frame(minHeight: 36)
            Divider()
            choice("Line Spacing", $spacing) { ForEach(EditorPreferences.Spacing.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Divider()
            Toggle("Line Numbers", isOn: $showsLineNumbers)
                .frame(minHeight: 36)
            Divider()
            Toggle("Highlight Current Line", isOn: $highlightsLine)
                .frame(minHeight: 36)
            Divider()
            Toggle("Indentation Guides", isOn: $showsGuides)
                .frame(minHeight: 36)
            Divider()
            choice("Page Guide", $pageGuide) {
                Text("Off").tag(0)
                ForEach([80, 100, 120], id: \.self) { Text("\($0)").tag($0) }
            }
            Divider()
            Toggle("Wrap Lines", isOn: $wrapsLines)
                .frame(minHeight: 36)
            Divider()
            Toggle(isOn: $showsUIPreview) {
                Text("UI Preview")
                Text("Adds a button that shows your view beside the code, or over it where there’s no room.")
            }
            .frame(minHeight: 36)
        }
    }

    private func choice<Value: Hashable, Options: View>(
        _ title: String, _ selection: Binding<Value>, @ViewBuilder options: () -> Options
    ) -> some View {
        LabeledContent(title) {
            Picker(title, selection: selection, content: options)
                .pickerStyle(.menu)
                .labelsHidden()
        }
        .frame(minHeight: 36)
    }
}

struct KeyboardSettingsView: View {
    private let groups: [(String, [(String, String)])] = [
        ("Editor", [
            ("Save", "⌘S"), ("Find", "⌘F"), ("Find in Files", "⇧⌘F"), ("Toggle Comment", "⌘/"),
            ("Jump to Definition", "⌃⌘J"), ("Close Tab", "⌘W"), ("Show or Hide Files", "⌘0"),
        ]),
        ("Project", [("Build and Run", "⌘R"), ("Stop", "⌘."), ("Close Project", "⇧⌘W")]),
        ("Projects", [("New Project", "⌘N"), ("Settings", "⌘,")]),
    ]

    var body: some View {
        WithPerceptionTracking {
            SettingsPage {
                ForEach(groups, id: \.0) { name, shortcuts in
                    SettingsPanel {
                        Text(name).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(shortcuts, id: \.0) { title, keys in
                            Divider()
                            LabeledContent(title, value: keys)
                        }
                    }
                }
            }
        }
    }
}
