import Perception
import PhotosUI
import SwiftUI

/// What Xcode's target editor changes, as a pop-up over the editor.
struct ProjectSettingsDialog: View {
    enum Tab: String, CaseIterable {
        case general = "General", signing = "Signing", info = "Info", frameworks = "Frameworks", build = "Build"

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .signing: "signature"
            case .info: "info.circle"
            case .frameworks: "shippingbox"
            case .build: "hammer"
            }
        }
    }

    let project: Project

    @Environment(\.closeDialog) private var close
    @State private var tab = Tab.general
    @State private var settings: ProjectSettings?
    @State private var failure: String?

    var body: some View {
        WithPerceptionTracking {
            Group {
                if UIDevice.current.isActualPad { card } else { popUp }
            }
            .onAppear(perform: load)
            .alert("Couldn’t Save", isPresented: Binding(get: { failure != nil && settings != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    private func load() {
        do {
            settings = try ProjectSettings(projectURL: project.url)
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Writes a change at once, then reads the project as it now is.
    private func change(_ edit: (inout ProjectSettings) throws -> Void) {
        guard var changed = settings else { return }
        do {
            try edit(&changed)
        } catch {
            failure = error.localizedDescription
        }
        load()
    }

    /// The iPad's: laid out as Settings is, with the sections down the side.
    private var card: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Project Settings")
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .accessibilityAddTraits(.isHeader)
                Text(project.name)
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    .padding(.horizontal, 12).padding(.bottom, 12)
                ForEach(Tab.allCases, id: \.self) { item in WithPerceptionTracking {
                    NavigationItem(title: item.rawValue, symbol: item.symbol, isSelected: tab == item) { tab = item }
 } }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(width: 230)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 22))
            VStack(spacing: 8) {
                HStack {
                    Spacer()
                    Button("Done") { close() }
                        .buttonStyle(FlatProminentButtonStyle())
                        .keyboardShortcut(.cancelAction)
                }
                page
            }
        }
        .padding(16)
        .background(Color(.systemBackground))
        .clipShape(.rect(cornerRadius: 28))
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.separatorLine) }
        .frame(maxWidth: 1040, maxHeight: 920)
        .padding(16)
    }

    /// The phone's: a pop-up over the editor, with the sections picked at the top.
    private var popUp: some View {
        DialogCard(title: "Project Settings") {
            VStack(spacing: 8) {
                if settings != nil { sections }
                page
            }
        }
    }

    private var sections: some View {
        IconTabs(items: Tab.allCases.map { ($0, $0.rawValue, $0.symbol) }, selection: $tab)
    }

    @ViewBuilder private var page: some View {
        if let settings {
            ScrollView {
                LazyVStack(spacing: 16) {
                    switch tab {
                    case .general: GeneralTab(settings: settings, change: change, reload: load)
                    case .signing: SigningTab(project: project, settings: settings, change: change)
                    case .info: InfoTab(settings: settings, change: change)
                    case .frameworks: FrameworksTab(settings: settings, change: change)
                    case .build: BuildTab(settings: settings, change: change)
                    }
                }
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            // Each section starts at its own top.
            .id(tab)
        } else {
            UnavailableView("Can’t Read the Project", systemImage: "gearshape",
                                   description: Text(failure ?? ""))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

@MainActor private var groupColor: Color {
    Color(UIDevice.current.isActualPad ? .secondarySystemBackground : .systemBackground)
}

private typealias Change = ((inout ProjectSettings) throws -> Void) -> Void

// MARK: Pieces

private struct FieldGroup<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                if let title {
                    Text(title)
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                        .accessibilityAddTraits(.isHeader)
                    Divider()
                }
                content
            }
            .padding(.horizontal, sizeClass == .compact ? 14 : 18)
            .padding(.vertical, 8)
            .background(groupColor, in: .rect(cornerRadius: 24))
        }
    }
}

/// Side by side where there's room, one over the other on a narrow screen.
private struct Adaptive<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            let layout = sizeClass == .compact
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: spacing))
            layout { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, sizeClass == .compact ? 8 : 0)
        }
    }
}

private extension View {
    /// An edge of its own, so that fields stacked on each other don't run together.
    func boxed() -> some View {
        padding(.horizontal, 12).frame(minHeight: 38).background(.tertiaryFill, in: .rect(cornerRadius: 12))
    }
}

/// The name of a row, in a column of its own where there's one.
private struct RowName: View {
    let title: String

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            Text(title)
                .font(sizeClass == .compact ? .footnote : .body)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(width: sizeClass == .compact ? nil : 150, alignment: .leading)
        }
    }
}

/// A text row that saves when you press return or move on.
private struct CommitField: View {
    let title: String
    let value: String
    var prompt = ""
    let commit: (String) -> Void

    /// What has been typed and not saved. Nil until then, so that a row that only came and went writes nothing.
    @State private var draft: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        WithPerceptionTracking {
            Adaptive {
                if !title.isEmpty { RowName(title: title) }
                TextField(prompt, text: Binding(get: { draft ?? value }, set: { if $0 != (draft ?? value) { draft = $0 } }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($isFocused)
                    .onSubmit(save)
            }
            .frame(minHeight: title.isEmpty ? 34 : 46)
            .onUpdate(of: isFocused) { if !isFocused { save() } }
            .onDisappear(perform: save)
        }
    }

    private func save() {
        guard let typed = draft else { return }
        draft = nil
        if typed != value { commit(typed) }
    }
}

// MARK: General

private struct GeneralTab: View {
    let settings: ProjectSettings
    let change: Change
    let reload: () -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var values = ProjectSettings.Values()
    @State private var picked: PhotosPickerItem?
    @State private var icon: UIImage?

    var body: some View {
        WithPerceptionTracking {
            iconRow
                .onAppear {
                    values = settings.values
                    icon = settings.icon
                }
                .onUpdate(of: settings.values) { values = settings.values }
                .onUpdate(of: picked) {
                    guard let item = picked else { return }
                    Task {
                        if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                            change {
                                try $0.setIcon(image)
                                icon = $0.icon
                            }
                        }
                        picked = nil
                    }
                }
            FieldGroup(title: "Identity") {
                field("Display Name", $values.displayName, prompt: settings.targetName)
                Divider()
                field("Bundle ID", $values.bundleID, prompt: "com.name.app")
                Divider()
                field("Version", $values.version, prompt: "1.0")
                Divider()
                field("Build", $values.build, prompt: "1")
            }
            Button("Save") { change { try $0.save(values) } }
                .buttonStyle(FlatProminentButtonStyle())
                .disabled(values == settings.values)
            FieldGroup(title: "Deployment") {
                CommitField(title: "Minimum iOS", value: settings.buildSettings(in: settings.configurations.first ?? "")["IPHONEOS_DEPLOYMENT_TARGET"] ?? "",
                            prompt: "26.0") { version in
                    change { try $0.setBuildSetting("IPHONEOS_DEPLOYMENT_TARGET", to: version.isEmpty ? nil : version) }
                }
                Divider()
                family("iPhone", "1")
                Divider()
                family("iPad", "2")
            }
            orientations("iPhone Orientations", iPad: false, family: "1")
            orientations("iPad Orientations", iPad: true, family: "2")
        }
    }

    private var iconRow: some View {
        VStack(spacing: 12) {
            iconSummary
            if sizeClass == .compact { iconButton }
        }
        .padding(14)
        .background(groupColor, in: .rect(cornerRadius: 24))
    }

    private var iconSummary: some View {
        HStack(spacing: 16) {
            SwiftUI.Group {
                if let icon {
                    Image(uiImage: icon).resizable()
                } else {
                    Image(systemName: "app.dashed").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .frame(width: 68, height: 68)
            .background(.tertiaryFill)
            .clipShape(.rect(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 4) {
                Text(settings.values.displayName.isEmpty ? settings.targetName : settings.values.displayName).font(.headline)
                Text(settings.values.bundleID).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if sizeClass != .compact { iconButton }
        }
    }

    @ViewBuilder private var iconButton: some View {
        if settings.usesIconComposer {
            Text("Icon Composer icon").font(.footnote).foregroundStyle(.secondary)
        } else {
            PhotosPicker("Choose Icon", selection: $picked, matching: .images).buttonStyle(.bordered)
        }
    }

    private func field(_ title: String, _ text: Binding<String>, prompt: String) -> some View {
        Adaptive {
            RowName(title: title)
            TextField(prompt, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .frame(minHeight: 46)
    }

    private var families: Set<String> {
        Set((settings.buildSettings(in: settings.configurations.first ?? "")["TARGETED_DEVICE_FAMILY"] ?? "1,2")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    private func family(_ name: String, _ number: String) -> some View {
        Toggle(name, isOn: Binding(get: { families.contains(number) }, set: { isOn in
            var chosen = families
            if isOn { chosen.insert(number) } else { chosen.remove(number) }
            // An app has to run on something.
            guard !chosen.isEmpty else { return }
            change { try $0.setBuildSetting("TARGETED_DEVICE_FAMILY", to: chosen.sorted().joined(separator: ",")) }
        }))
        .frame(minHeight: 46)
    }

    private func orientations(_ title: String, iPad: Bool, family: String) -> some View {
        let chosen = settings.orientations(iPad: iPad)
        return SwiftUI.Group {
            if families.contains(family) {
                FieldGroup(title: title) {
                    ForEach(ProjectSettings.orientations, id: \.1) { name, value in WithPerceptionTracking {
                        Toggle(name, isOn: Binding(get: { chosen.contains(value) }, set: { isOn in
                            var next = chosen
                            if isOn { next.insert(value) } else { next.remove(value) }
                            change { try $0.setOrientations(next, iPad: iPad) }
                        }))
                        .frame(minHeight: 44)
 } }
                }
            }
        }
    }
}

// MARK: Signing & Capabilities

private struct Capability: Identifiable {
    let name: String
    /// What it writes into the entitlements. `%@` stands for the bundle identifier.
    let entitlements: [(key: String, value: Value)]
    var id: String { name }

    enum Value {
        case flag, text(String), list([String])
    }

    static let all: [Capability] = [
        Capability(name: "Push Notifications", entitlements: [("aps-environment", .text("development"))]),
        Capability(name: "App Groups", entitlements: [("com.apple.security.application-groups", .list(["group.%@"]))]),
        Capability(name: "iCloud", entitlements: [
            ("com.apple.developer.icloud-container-identifiers", .list(["iCloud.%@"])),
            ("com.apple.developer.icloud-services", .list(["CloudKit", "CloudDocuments"])),
            ("com.apple.developer.ubiquity-container-identifiers", .list(["iCloud.%@"])),
        ]),
        Capability(name: "Keychain Sharing", entitlements: [("keychain-access-groups", .list(["$(AppIdentifierPrefix)%@"]))]),
        Capability(name: "Associated Domains", entitlements: [("com.apple.developer.associated-domains", .list(["applinks:example.com"]))]),
        Capability(name: "Sign in with Apple", entitlements: [("com.apple.developer.applesignin", .list(["Default"]))]),
        Capability(name: "HealthKit", entitlements: [("com.apple.developer.healthkit", .flag)]),
        Capability(name: "HomeKit", entitlements: [("com.apple.developer.homekit", .flag)]),
        Capability(name: "NFC Tag Reading", entitlements: [("com.apple.developer.nfc.readersession.formats", .list(["TAG"]))]),
        Capability(name: "Game Center", entitlements: [("com.apple.developer.game-center", .flag)]),
        Capability(name: "Siri", entitlements: [("com.apple.developer.siri", .flag)]),
        Capability(name: "Data Protection", entitlements: [("com.apple.developer.default-data-protection", .text("NSFileProtectionComplete"))]),
        Capability(name: "Increased Memory Limit", entitlements: [("com.apple.developer.kernel.increased-memory-limit", .flag)]),
    ]
}

private struct SigningTab: View {
    let project: Project
    let settings: ProjectSettings
    let change: Change

    @State private var teams: [Builder.TeamChoice]?

    /// The lists worth typing into; the rest of a capability is fixed.
    private static let editable = [
        "com.apple.security.application-groups": "Groups", "com.apple.developer.icloud-container-identifiers": "Containers",
        "keychain-access-groups": "Groups", "com.apple.developer.associated-domains": "Domains",
    ]
    @State private var failure: String?

    private static let modes = [
        ("Audio and Picture in Picture", "audio"), ("Location Updates", "location"), ("Background Fetch", "fetch"),
        ("Remote Notifications", "remote-notification"), ("Background Processing", "processing"),
        ("Voice over IP", "voip"), ("Bluetooth", "bluetooth-central"),
    ]

    var body: some View {
        WithPerceptionTracking {
            FieldGroup(title: "Signing") {
                HStack {
                    Text("Team")
                    Spacer()
                    if let teams {
                        Menu(Builder.shared.chosenTeam(of: project)?.team.name ?? "Ask When Building") {
                            ForEach(teams) { choice in
                                Button(choice.team.name) {
                                    Builder.shared.setTeam(choice, of: project)
                                    change { try $0.setBuildSetting("DEVELOPMENT_TEAM", to: choice.team.id) }
                                }
                            }
                            if teams.isEmpty { Text("Sign in under Settings › Accounts") }
                        }
                    } else if failure == nil {
                        ProgressView()
                    }
                }
                .frame(minHeight: 46)
                if let failure { Text(failure).font(.footnote).foregroundStyle(.red).padding(.bottom, 8) }
            }
            .task {
                guard teams == nil else { return }
                do { teams = try await Builder.shared.availableTeams() } catch { failure = error.localizedDescription }
            }

            let entitlements = settings.entitlements
            let added = Capability.all.filter { $0.entitlements.contains { entitlements[$0.key] != nil } }
            FieldGroup(title: "Capabilities") {
                ForEach(added) { capability in WithPerceptionTracking {
                    HStack {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.tint)
                        Text(capability.name).font(.body.weight(.medium))
                        Spacer()
                        Button("Remove \(capability.name)", systemImage: "trash", role: .destructive) {
                            change { try $0.setEntitlements(Dictionary(uniqueKeysWithValues: capability.entitlements.map { ($0.key, nil) })) }
                        }
                        .labelStyle(.iconOnly)
                    }
                    .frame(minHeight: 46)
                    ForEach(capability.entitlements, id: \.key) { key, value in WithPerceptionTracking {
                        if case .list = value, let title = Self.editable[key] {
                            CommitField(title: title, value: (entitlements[key] as? [String])?.joined(separator: ", ") ?? "") { text in
                                let list = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                                change { try $0.setEntitlements([key: list]) }
                            }
                            .font(.subheadline)
                            .padding(.leading, 30)
                        }
 } }
                    Divider()
 } }
                Menu {
                    ForEach(Capability.all.filter { capability in !added.contains { $0.id == capability.id } }) { capability in
                        Button(capability.name) { add(capability) }
                    }
                } label: {
                    Label("Add Capability", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 46)
                }
            }

            FieldGroup(title: "Background Modes") {
                let chosen = settings.backgroundModes
                ForEach(Self.modes, id: \.1) { name, mode in WithPerceptionTracking {
                    Toggle(name, isOn: Binding(get: { chosen.contains(mode) }, set: { isOn in
                        var next = chosen
                        if isOn { next.insert(mode) } else { next.remove(mode) }
                        change { try $0.setBackgroundModes(next) }
                    }))
                    .frame(minHeight: 44)
 } }
            }
            Text("Some capabilities, such as Push Notifications and iCloud, need a paid developer account.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func add(_ capability: Capability) {
        let bundle = settings.values.bundleID
        var values: [String: Any?] = [:]
        for (key, value) in capability.entitlements {
            switch value {
            case .flag: values[key] = true
            case .text(let text): values[key] = text
            case .list(let list): values[key] = list.map { $0.replacingOccurrences(of: "%@", with: bundle) }
            }
        }
        change { try $0.setEntitlements(values) }
    }
}

// MARK: Info

private struct InfoTab: View {
    let settings: ProjectSettings
    let change: Change

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var newKey = ""
    @State private var newValue = ""

    private static let permissions = [
        ("Camera", "NSCameraUsageDescription"), ("Microphone", "NSMicrophoneUsageDescription"),
        ("Photo Library", "NSPhotoLibraryUsageDescription"), ("Saving to Photos", "NSPhotoLibraryAddUsageDescription"),
        ("Location While Using", "NSLocationWhenInUseUsageDescription"),
        ("Location Always", "NSLocationAlwaysAndWhenInUseUsageDescription"), ("Contacts", "NSContactsUsageDescription"),
        ("Calendars", "NSCalendarsFullAccessUsageDescription"), ("Reminders", "NSRemindersFullAccessUsageDescription"),
        ("Bluetooth", "NSBluetoothAlwaysUsageDescription"), ("Face ID", "NSFaceIDUsageDescription"),
        ("Motion", "NSMotionUsageDescription"), ("Local Network", "NSLocalNetworkUsageDescription"),
        ("Speech Recognition", "NSSpeechRecognitionUsageDescription"), ("Reading Health Data", "NSHealthShareUsageDescription"),
        ("Writing Health Data", "NSHealthUpdateUsageDescription"), ("Tracking", "NSUserTrackingUsageDescription"),
        ("NFC", "NFCReaderUsageDescription"),
    ]

    var body: some View {
        WithPerceptionTracking {
            let added = Self.permissions.filter { settings.info($0.1) != nil }
            if !added.isEmpty {
                FieldGroup(title: "Permission Messages") {
                    ForEach(added, id: \.1) { name, key in WithPerceptionTracking {
                        HStack {
                            CommitField(title: name, value: settings.info(key) as? String ?? "", prompt: "Why your app needs it") { text in
                                change { try $0.setInfo(key, to: text) }
                            }
                            remove(key)
                        }
                        Divider()
 } }
                }
            }
            Menu {
                ForEach(Self.permissions.filter { permission in !added.contains { $0.1 == permission.1 } }, id: \.1) { name, key in
                    Button(name) { change { try $0.setInfo(key, to: "This app needs access to work.") } }
                }
            } label: {
                Label("Add Permission", systemImage: "plus")
            }
            .buttonStyle(.bordered)

            let shown = Set(Self.permissions.map(\.1) + ["UIBackgroundModes"])
            let custom = settings.customInfo().filter { !shown.contains($0.key) }
            FieldGroup(title: "Other Info.plist Entries") {
                ForEach(custom, id: \.key) { entry in WithPerceptionTracking {
                    HStack {
                        if ["YES", "NO"].contains(entry.value) || settings.info(entry.key) is String {
                            CommitField(title: entry.key, value: entry.value) { text in
                                change { try $0.setInfo(entry.key, to: Self.typed(text)) }
                            }
                        } else {
                            // Lists and the like are shown, not rewritten as text.
                            Adaptive {
                                RowName(title: entry.key)
                                Text(entry.value).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        remove(entry.key)
                    }
                    .frame(minHeight: 46)
                    Divider()
 } }
                Adaptive {
                    TextField("Key", text: $newKey).boxed().frame(maxWidth: sizeClass == .compact ? .infinity : 150)
                    TextField("Value", text: $newValue).boxed()
                    Button("Add") {
                        change { try $0.setInfo(newKey, to: Self.typed(newValue)) }
                        newKey = ""
                        newValue = ""
                    }
                    .buttonStyle(.bordered)
                    .disabled(newKey.isEmpty || newValue.isEmpty)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(minHeight: 46)
            }
        }
    }

    private static func typed(_ text: String) -> Any {
        if text == "YES" { return true }
        if text == "NO" { return false }
        return text
    }

    private func remove(_ key: String) -> some View {
        Button("Remove", systemImage: "trash", role: .destructive) { change { try $0.setInfo(key, to: nil) } }
            .labelStyle(.iconOnly)
    }
}

// MARK: Frameworks

private struct FrameworksTab: View {
    let settings: ProjectSettings
    let change: Change

    @State private var name = ""

    private static let common = [
        "AVFoundation", "AVKit", "CloudKit", "CoreBluetooth", "CoreData", "CoreLocation", "CoreML", "CoreMotion",
        "MapKit", "Metal", "PhotosUI", "SpriteKit", "StoreKit", "UserNotifications", "Vision", "WebKit", "WidgetKit",
    ]

    var body: some View {
        WithPerceptionTracking {
            let frameworks = (try? settings.frameworks()) ?? []
            if !frameworks.isEmpty {
                FieldGroup(title: "Linked") {
                    ForEach(frameworks) { framework in WithPerceptionTracking {
                        HStack {
                            Image(systemName: "shippingbox")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(framework.name)
                                Text(framework.isSystem ? "Part of iOS" : framework.isEmbedded ? "Embedded in the app" : "Linked only")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove", systemImage: "trash", role: .destructive) { change { try $0.removeFramework(framework) } }
                                .labelStyle(.iconOnly)
                        }
                        .frame(minHeight: 52)
                        Divider()
 } }
                }
            }
            Menu {
                ForEach(Self.common.filter { common in !frameworks.contains { $0.name == "\(common).framework" } }, id: \.self) { common in
                    Button(common) { change { try $0.addFramework("\(common).framework", isSystem: true, embed: false) } }
                }
            } label: {
                Label("Add from iOS", systemImage: "plus")
            }
            .buttonStyle(.bordered)

            FieldGroup {
                HStack {
                    TextField("Another iOS framework, by name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Add") {
                        let file = name.hasSuffix(".framework") ? name : "\(name).framework"
                        change { try $0.addFramework(file, isSystem: true, embed: false) }
                        name = ""
                    }
                    .disabled(name.isEmpty)
                }
                .frame(minHeight: 46)
            }

            let local = settings.localFrameworks().filter { path in !frameworks.contains { $0.name == (path as NSString).lastPathComponent } }
            FieldGroup(title: "In the Project Folder") {
                if local.isEmpty {
                    Text("Copy a .framework or .xcframework into the project folder to add it here.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
                }
                ForEach(local, id: \.self) { path in WithPerceptionTracking {
                    HStack {
                        Text(path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Menu("Add") {
                            Button("Embed in the App") { change { try $0.addFramework(path, isSystem: false, embed: true) } }
                            Button("Link Only") { change { try $0.addFramework(path, isSystem: false, embed: false) } }
                        }
                    }
                    .frame(minHeight: 46)
 } }
            }
        }
    }
}

// MARK: Build settings

private struct BuildTab: View {
    let settings: ProjectSettings
    let change: Change

    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Nil writes to every configuration.
    @State private var configuration: String?
    @State private var search = ""
    @State private var newKey = ""
    @State private var newValue = ""

    var body: some View {
        WithPerceptionTracking {
            let configurations = settings.appConfigurations()
            let shown = settings.buildSettings(in: configuration ?? configurations.first?.id ?? "")
            Adaptive(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search settings", text: $search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(groupColor, in: .capsule)
                Picker("Configuration", selection: $configuration) {
                    Text("All").tag(String?.none)
                    ForEach(configurations) { Text($0.name).tag(Optional($0.id)) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            let keys = shown.keys.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }.sorted()
            if !keys.isEmpty {
                VStack(spacing: 0) {
                    ForEach(keys, id: \.self) { key in WithPerceptionTracking {
                        HStack {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(key).font(.caption2.monospaced()).foregroundStyle(.secondary).padding(.top, 8)
                                CommitField(title: "", value: shown[key] ?? "") { value in
                                    change { try $0.setBuildSetting(key, to: value, in: configuration) }
                                }
                            }
                            Button("Remove \(key)", systemImage: "trash", role: .destructive) {
                                change { try $0.setBuildSetting(key, to: nil, in: configuration) }
                            }
                            .labelStyle(.iconOnly)
                        }
                        // The same key shows other values in another configuration.
                        .id("\(configuration ?? "all")-\(key)")
                        Divider()
 } }
                }
                .padding(.horizontal, 14)
                .background(groupColor, in: .rect(cornerRadius: 24))
            }
            FieldGroup(title: "Add a Setting") {
                Adaptive {
                    TextField("NAME", text: $newKey).boxed().frame(maxWidth: sizeClass == .compact ? .infinity : 220)
                    TextField("Value", text: $newValue).boxed()
                    Button("Add") {
                        change { try $0.setBuildSetting(newKey, to: newValue, in: configuration) }
                        newKey = ""
                        newValue = ""
                    }
                    .buttonStyle(.bordered)
                    .disabled(newKey.isEmpty)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(minHeight: 46)
            }
        }
    }
}
