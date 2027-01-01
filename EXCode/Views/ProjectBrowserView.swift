import Perception
import SwiftUI
import UniformTypeIdentifiers

private enum Layout: String {
    case grid, list
}

/// The iPad has the system's search button in the bar. Elsewhere that one moves and reshapes as the bar's other buttons
/// come and go, so there a button of our own stays put and opens a bar below the title.
private struct ProjectSearch: ViewModifier {
    @Binding var text: String
    @Binding var isOpen: Bool
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if UIDevice.current.isActualPad {
                content
                    .searchable(text: $text, prompt: "Name or location")
                    .minimizedSearch()
            } else {
                // A bar, so that the page's large title keeps its place above it.
                content.topBar {
                    if isOpen {
                        // Grows out of the button, which is up and to the right of it.
                        field.transition(reduceMotion ? .opacity
                            : .scale(scale: 0.1, anchor: .topTrailing).combined(with: .opacity))
                    }
                }
            }
        }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search projects", text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($isFocused)
            Button("Close Search", systemImage: "xmark.circle.fill") {
                text = ""
                isFocused = false
                withAnimation(.smooth(duration: 0.3)) { isOpen = false }
            }
            .labelStyle(.iconOnly)
            .foregroundStyle(.secondary)
            .frame(minWidth: 32, minHeight: 40)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(minHeight: 40)
        .background(.tertiaryFill, in: .capsule)
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .onAppear { isFocused = true }
    }
}

struct ProjectBrowserView: View {
    let section: SidebarSection

    @Environment(ProjectStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.openWindow) private var openWindow
    @State private var opened: Project?
    @State private var showsImporter = false
    @State private var errorMessage: String?
    /// Starts as it last was, so that the title and buttons don't rearrange as the page comes back.
    @State private var width = ProjectBrowserView.lastWidth
    private static var lastWidth: CGFloat = 0
    @AppStorage("projectLayout") private var layout = Layout.list
    @State private var search = ""
    /// The search bar is out, where it isn't the system's.
    @State private var isSearching = false
    @State private var renaming: Project?
    @State private var newName = ""
    @State private var deleting: Project?
    @State private var newProject: NewProjectOption?
    @State private var showsClone = false
    private static var hasStarted = false

    private var visible: [Project] {
        store.projects.filter {
            section.contains($0)
                && (search.isEmpty
                    || $0.name.localizedStandardContains(search)
                    || $0.location.localizedStandardContains(search))
        }
    }

    var body: some View {
        WithPerceptionTracking {
            browser
                // From the half-fold deck. Also on arriving, as it may have been asked for from Settings.
                .onUpdate(of: FoldDeck.shared.request, initial: true) { carryOut() }
                .sheet(isPresented: clonePresented(halfFolded: false)) { WithPerceptionTracking { CloneRepositoryView() } }
                // Half folded, a sheet is squeezed into the upper half; this takes all of it.
                .fullScreenCover(isPresented: clonePresented(halfFolded: true)) { WithPerceptionTracking { CloneRepositoryView() } }
        }
    }

    private func clonePresented(halfFolded: Bool) -> Binding<Bool> {
        // Read now, while the screen is being tracked, not when SwiftUI asks for it.
        let isPresented = showsClone && FoldDeck.shared.isHalfFolded == halfFolded
        return Binding(get: { isPresented }, set: { if !$0 { showsClone = false } })
    }

    private var browser: some View {
        content
            .onGeometryChange(for: CGFloat.self, of: \.size.width) {
                width = $0
                Self.lastWidth = $0
            }
            .navigationTitle("Projects")
            // On a phone the buttons leave a title no room beside them.
            .inlineLargeTitle(unless: width < 600)
            .modifier(ProjectSearch(text: $search, isOpen: $isSearching))
            .toolbar { toolbar }
            // Menus can't carry a shortcut while closed.
            .background {
                Button("Choose Template") { presentingDialog { newProject = .template } }
                    .keyboardShortcut("n")
                    .hidden()
            }
            .fullScreenCover(item: $newProject) { option in WithPerceptionTracking { DialogContainer { NewProjectView(option: option) } } }
            .alert("Rename Project", isPresented: isPresent($renaming), presenting: renaming) { project in
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { attempt { try store.rename(project, to: newName) } }
            } message: { _ in
                Text("This renames it in your files too.")
            }
            .alert("Delete Project?", isPresented: isPresent($deleting), presenting: deleting) { project in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { attempt { try store.delete(project) } }
            } message: { project in
                Text("“\(project.name)” at \(project.location) and all its files will be permanently deleted. To only hide it, use Remove from Recents.")
            }
            .alert("Something Went Wrong", isPresented: isPresent($errorMessage), presenting: errorMessage) { _ in
                Button("OK", role: .cancel) {}
            } message: {
                Text($0)
            }
            .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.folder, .item]) { result in
                attempt { opened = try store.open(result.get()) }
            }
            .fullScreenCover(item: $opened) { item in WithPerceptionTracking { EditorView(projectID: item.id) } }
            .task {
                // Once, when EXCode starts.
                guard !Self.hasStarted else { return }
                Self.hasStarted = true
                if Preferences.isOn(Preferences.reopensLastProject, otherwise: false),
                   let last = store.projects.first(where: \.isRecent) {
                    attempt { opened = try store.open(last.url) }
                }
                #if DEBUG
                // For looking at the editor from the Mac.
                if let name = UserDefaults.standard.string(forKey: "open") {
                    opened = store.projects.first { $0.name == name }
                }
                #endif
            }
    }

    private func carryOut() {
        guard let request = FoldDeck.shared.request, request != .settings, request != .terminal else { return }
        FoldDeck.shared.request = nil
        switch request {
        case .resume(let url): attempt { opened = try store.open(url) }
        case .new: presentingDialog { newProject = .template }
        case .clone: showsClone = true
        case .settings, .terminal: break
        }
    }

    @ViewBuilder private var content: some View {
        if section == .repositories {
            GitHubRepositoriesView(search: search) { folder in attempt { opened = try store.open(folder) } }
        } else if layout == .list {
            List {
                header
                    .listRowSeparator(.hidden)
                ForEach(visible) { project in WithPerceptionTracking {
                    ProjectRow(project: project) { perform($0, on: project) }
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 12))
 } }
            }
            .listStyle(.plain)
            .overlay { emptyState }
        } else {
            ScrollView {
                header
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 24) {
                    ForEach(visible) { project in WithPerceptionTracking {
                        ProjectTile(project: project) { perform($0, on: project) }
 } }
                }
            }
            .horizontalContentMargins(20)
            .overlay { emptyState }
        }
    }

    private var header: some View {
        HStack {
            Text(section.headline)
                .font(.headline)
                .foregroundStyle(.secondary)
            Spacer()
            Picker("View", selection: $layout) {
                Image(systemName: "square.grid.2x2").accessibilityLabel("Grid").tag(Layout.grid)
                Image(systemName: "list.bullet").accessibilityLabel("List").tag(Layout.list)
            }
            .pickerStyle(.segmented)
            .fixedSize()
        }
        .frame(minHeight: 44)
    }

    @ViewBuilder private var emptyState: some View {
        if visible.isEmpty {
            if search.isEmpty {
                UnavailableView("No Projects", systemImage: "folder", description: Text("Open a folder or clone a repository."))
            } else {
                UnavailableView.search(text: search)
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if UIDevice.current.isActualPad {
            // Before iOS 26 the search field is in the bar by itself.
            if #available(iOS 26, *) {
                DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Search", systemImage: "magnifyingglass") {
                    if isSearching { search = "" }
                    withAnimation(.smooth(duration: 0.3)) { isSearching.toggle() }
                }
                .keyboardShortcut("f")
            }
        }
        if !FoldDeck.shared.isShowing {
            if #available(iOS 26, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) { openAction }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) { cloneAction }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) { newMenu }
            } else {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    openAction
                    cloneAction
                    newMenu
                }
            }
        }
    }

    private var openAction: some View {
        toolbarAction("Open", symbol: "folder", key: "o") { showsImporter = true }
    }

    private var cloneAction: some View {
        toolbarAction("Clone", symbol: "arrow.triangle.branch", key: "c", modifiers: [.command, .shift]) { showsClone = true }
    }

    private var newMenu: some View {
        NewProjectMenu { option in presentingDialog { newProject = option } }
    }

    private func toolbarAction(
        _ title: String,
        symbol: String,
        key: KeyEquivalent,
        modifiers: EventModifiers = .command,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            // Toolbars drop Label titles, so compose the text explicitly.
            if width >= 640 {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                    Text(title)
                }
                .padding(.horizontal, 4)
            } else {
                Image(systemName: symbol)
            }
        }
        .keyboardShortcut(key, modifiers: modifiers)
        .accessibilityLabel(title)
    }

    private func perform(_ action: ProjectAction, on project: Project) {
        switch action {
        case .open:
            attempt { opened = try store.open(project.url) }
        case .openInNewWindow:
            attempt { openWindow(value: try store.open(project.url).id) }
        case .showInFiles:
            showInFiles(project)
        case .rename:
            newName = project.name
            renaming = project
        case .removeFromRecents:
            attempt { try store.removeFromRecents(project) }
        case .delete:
            deleting = project
        }
    }

    private func showInFiles(_ project: Project) {
        let folder = project.url.hasDirectoryPath ? project.url : project.url.deletingLastPathComponent()
        var components = URLComponents(url: folder, resolvingAgainstBaseURL: false)
        components?.scheme = "shareddocuments"
        guard let url = components?.url else { return }
        openURL(url) { accepted in
            if !accepted { errorMessage = "Files couldn’t show this item." }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { errorMessage = error.localizedDescription }
    }

    private func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}
