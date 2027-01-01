import Perception
import SwiftUI
import UniformTypeIdentifiers

struct CloneRepositoryView: View {
    private enum Destination: Hashable { case location, branch }

    private enum Location: Equatable {
        case device, cloud
        case folder(URL)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(ProjectStore.self) private var store
    /// Half folded there is only the upper half to fit in.
    private var isShort: Bool { FoldDeck.shared.isHalfFolded }
    @State private var url = ""
    @State private var location = Location.device
    @State private var showsFolderPicker = false
    @State private var cloneTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var branch = ""
    @FocusState private var urlFocused: Bool

    /// Accepts https/http/ssh URLs and the `git@host:owner/repo` form.
    private var canClone: Bool { cloneTask == nil && RepositoryCloner.remoteURL(from: url) != nil }

    var body: some View {
        WithPerceptionTracking {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: isShort ? 10 : 14) {
                        if !isShort {
                            Text("Repository URL")
                                .font(.subheadline.weight(.medium))
                                .padding(.leading, 8)
                        }

                        field(symbol: "link") {
                            TextField("https://github.com/owner/repository.git", text: $url)
                                .keyboardType(.URL)
                                .textContentType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.go)
                                .focused($urlFocused)
                                .onSubmit(clone)
                                .accessibilityLabel("Repository URL")
                        }
                        .padding(.bottom, isShort ? 0 : 8)

                        row(.location, symbol: "folder", title: "Location",
                            subtitle: locationSubtitle,
                            value: locationTitle)
                        row(.branch, symbol: "arrow.triangle.branch", title: "Branch", value: branch.isEmpty ? "Default branch" : branch)

                        HStack {
                            if cloneTask != nil {
                                ProgressView()
                                Text("Cloning…").foregroundStyle(.secondary)
                            } else if let errorMessage {
                                Text(errorMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                            }
                            Spacer()
                            Button("Clone", action: clone)
                                .buttonStyle(FlatProminentButtonStyle())
                                .disabled(!canClone)
                        }
                        .padding(.top, isShort ? 4 : 24)
                    }
                    .frame(maxWidth: 560)
                    .padding(isShort ? 14 : 24)
                    .frame(maxWidth: .infinity)
                }
                .bouncesOnlyWhenNeeded()
                .navigationBackground(Color(.secondarySystemBackground))
                .navigationTitle("Clone Repository")
                .inlineLargeTitle()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        CloseButton { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .navigationDestination(for: Destination.self) { destination in
                    switch destination {
                    case .location: locationList
                    case .branch: BranchList(remote: RepositoryCloner.remoteURL(from: url), selection: $branch)
                    }
                }
            }
            .frame(idealWidth: 540, idealHeight: 420)
            .fittedSheet()
            // A solid fill: the default sheet glass turns darker as it settles.
            .sheetBackground(Color(.secondarySystemBackground))
            .onAppear { urlFocused = true }
            .onUpdate(of: url) {
                errorMessage = nil
                branch = ""  // A branch belongs to the repository it was picked from.
            }
            .onDisappear { cloneTask?.cancel() }
            .interactiveDismissDisabled(cloneTask != nil)
            .fileImporter(isPresented: $showsFolderPicker, allowedContentTypes: [.folder]) { result in
                if case .success(let picked) = result { location = .folder(picked) }
            }
        }
    }

    private func clone() {
        guard canClone, let remote = RepositoryCloner.remoteURL(from: url) else { return }
        urlFocused = false
        errorMessage = nil
        let parent: URL
        switch location {
        case .device: parent = store.repositories
        case .cloud:
            guard let cloud = store.cloudDocuments else {
                errorMessage = "iCloud Drive isn’t available."
                return
            }
            parent = cloud
        case .folder(let url): parent = url
        }
        let branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        cloneTask = Task {
            do {
                // Held while the store bookmarks the new folder inside the picked one.
                let scoped = parent.startAccessingSecurityScopedResource()
                defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
                let cloned = try await RepositoryCloner.clone(from: remote, into: parent, branch: branch)
                try store.open(cloned)
                dismiss()
            } catch is CancellationError {
            } catch {
                errorMessage = error.localizedDescription
            }
            cloneTask = nil
        }
    }

    private func field(symbol: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 28)
                .accessibilityHidden(true)
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .background(.tertiaryFill, in: .rect(cornerRadius: 14))
    }

    private func row(
        _ destination: Destination,
        symbol: String,
        title: String,
        subtitle: String? = nil,
        value: String
    ) -> some View {
        NavigationLink(value: destination) {
            field(symbol: symbol) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let subtitle {
                        Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(value).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect()
    }

    private var locationTitle: String {
        switch location {
        case .device: SidebarSection.onDevice.title
        case .cloud: SidebarSection.iCloud.title
        case .folder: "Chosen Folder"
        }
    }

    private var locationSubtitle: String {
        if case .folder(let url) = location { url.lastPathComponent } else { "EXCode" }
    }

    private var locationList: some View {
        List {
            Section {
                locationRow(SidebarSection.onDevice.title, symbol: SidebarSection.onDevice.symbol,
                            isSelected: location == .device) { location = .device }
                locationRow(SidebarSection.iCloud.title, symbol: SidebarSection.iCloud.symbol,
                            isSelected: location == .cloud) { location = .cloud }
                    .disabled(store.cloudDocuments == nil)
            } footer: {
                if store.cloudDocuments == nil {
                    Text("Sign in to iCloud and turn on iCloud Drive to clone there.")
                }
            }
            Section {
                locationRow("Other Folder…", symbol: "folder", isSelected: isCustomFolder) {
                    showsFolderPicker = true
                }
            }
        }
        .foregroundStyle(.primary)
        .navigationTitle("Location")
    }

    private var isCustomFolder: Bool {
        if case .folder = location { true } else { false }
    }

    private func locationRow(_ title: String, symbol: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if isSelected { Image(systemName: "checkmark") }
            }
        }
    }
}

private struct BranchList: View {
    @Environment(\.dismiss) private var dismiss
    let remote: URL?
    @Binding var selection: String

    @State private var branches: RepositoryCloner.Branches?
    @State private var errorMessage: String?
    @State private var search = ""

    var body: some View {
        WithPerceptionTracking {
            List {
                if let branches {
                    if search.isEmpty {
                        row(branches.defaultName.map { "Default (\($0))" } ?? "Default branch", value: "")
                    }
                    ForEach(branches.names.filter {
                        $0 != branches.defaultName && (search.isEmpty || $0.localizedStandardContains(search))
                    }, id: \.self) { name in WithPerceptionTracking {
                        row(name, value: name)
 } }
                }
            }
            .overlay {
                if remote == nil {
                    UnavailableView("No Repository", systemImage: "link", description: Text("Enter a repository URL first."))
                } else if let errorMessage {
                    UnavailableView("No Branches", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                } else if branches == nil {
                    ProgressView("Loading branches…")
                }
            }
            .navigationTitle("Branch")
            .searchable(text: $search, prompt: "Filter branches")
            .task {
                guard let remote else { return }
                do {
                    branches = try await RepositoryCloner.branches(of: remote)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func row(_ title: String, value: String) -> some View {
        Button {
            selection = value
            dismiss()
        } label: {
            HStack {
                Text(title)
                Spacer()
                if selection == value { Image(systemName: "checkmark") }
            }
        }
        .foregroundStyle(.primary)
    }
}

/// The system prominent style draws a disabled button solid black while a sheet
/// is sliding in. Plain fills look the same during and after the animation.
struct FlatProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(.white.opacity(isEnabled ? 1 : 0.6))
            .padding(.horizontal, 32)
            .frame(minHeight: 48)
            .background(Color.accentColor.opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35), in: .capsule)
            .contentShape(.capsule)
            .hoverEffect()
    }
}
