import Perception
import SwiftUI

struct EditorView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let projectID: Project.ID?

    @State private var project: Project?
    @State private var model: EditorModel?
    @State private var scopedURL: URL?

    var body: some View {
        WithPerceptionTracking {
            Group {
                if let project, let model {
                    EditorContent(project: project, model: model)
                } else {
                    UnavailableView {
                        Label("Project Unavailable", systemImage: "questionmark.folder")
                    } description: {
                        Text("It may have been moved or deleted.")
                    } actions: {
                        Button("Close") { dismiss() }
                    }
                }
            }
            .background(Color(.systemBackground))
            // Half folded, the keyboard is below the window and pushes nothing.
            .ignoresSafeArea(FoldDeck.shared.isHalfFolded ? .keyboard : [], edges: .bottom)
            .onAppear { FoldDeck.shared.editors += 1 }
            .onDisappear { FoldDeck.shared.editors -= 1 }
            .onAppear {
                guard model == nil, let found = store.projects.first(where: { $0.id == projectID }) else { return }
                // Held while the editor is open, for projects outside the app.
                if found.url.startAccessingSecurityScopedResource() { scopedURL = found.url }
                project = found
                model = EditorModel(projectURL: found.url)
            }
            .onDisappear {
                model?.saveAll()
                scopedURL?.stopAccessingSecurityScopedResource()
                scopedURL = nil
            }
        }
    }
}

private enum CompactTab: CaseIterable {
    case files, git, issues, console

    var title: String {
        switch self {
        case .files: "Files"
        case .git: "Git"
        case .issues: "Issues"
        case .console: "Console"
        }
    }

    var symbol: String {
        switch self {
        case .files: "folder.fill"
        case .git: "arrow.triangle.branch"
        case .issues: "exclamationmark.circle"
        case .console: "apple.terminal"
        }
    }
}

private struct EditorContent: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL
    let project: Project
    @Perception.Bindable var model: EditorModel

    @State private var showsFiles = Preferences.isOn(Preferences.showsFiles)
    /// Narrow layout: whether the code screen is in front of the tabs.
    @State private var showsCode = false
    @State private var tab = CompactTab.files
    @State private var showsGit = false
    @State private var showsProblems = false
    @State private var showsCodeSearch = false
    @State private var showsSettings = false
    @State private var codeQuery = ""
    @State private var showsConsole = false
    @State private var consoleTab = ConsoleTab.terminal
    @State private var showsAppearance = false
    @State private var showsPackages = false
    @AppStorage("showsPreview") private var showsPreview = false
    @AppStorage(Preferences.showsUIPreview) private var hasUIPreview = false
    @AppStorage(Preferences.showsDebugger) private var hasDebugger = false
    @State private var showsPreviewSheet = false
    /// Set while the sidebar is away to make room for the preview, to bring it back afterwards.
    @State private var hidFilesForPreview = false
    /// A build for debugging doesn't open the console, so its failing has to.
    @State private var isDebugBuild = false
    @AppStorage(Preferences.fontSize) private var fontSize = 0
    @AppStorage(Preferences.wrapsLines) private var wrapsLines = true
    @AppStorage(Preferences.showsExtensions) private var showsExtensions = true
    @State private var isKeyboardUp = false
    @AppStorage(ConsoleSettings.showsWhenBuilding) private var showsConsoleWhenBuilding = true
    @AppStorage(Builder.opensAfterInstall) private var opensAfterInstall = true

    private var builder: Builder { Builder.shared }
    private var debugger: Debugger { Debugger.shared }
    /// From the start of a build for debugging, to say how it's going.
    private var showsDebugPanel: Bool { debugger.isActive || (isDebugBuild && builder.isBuilding) }
    private var projectFolder: URL {
        project.url.pathExtension == "xcodeproj" ? project.url.deletingLastPathComponent() : project.url
    }
    private struct DebugMarks: Equatable {
        let file: URL?
        let isOn: Bool
        let breakpoints: Set<Int>
        let pausedLine: Int?
    }
    private var debugMarks: DebugMarks {
        let file = model.activeID
        let paused = debugger.location.flatMap {
            $0.file.resolvingSymlinksInPath().path == file?.resolvingSymlinksInPath().path ? $0.line : nil
        }
        return DebugMarks(file: file, isOn: hasDebugger,
                          breakpoints: hasDebugger ? file.map { debugger.breakpoints(in: $0) } ?? [] : [], pausedLine: paused)
    }
    private var isCompact: Bool { sizeClass == .compact }
    /// Files, code and preview side by side leave a phone's wide screen too little room for the code.
    private var previewNeedsRoom: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && !isCompact && hasUIPreview && showsPreview
    }
    private struct Marks: Equatable {
        let file: URL?
        let problems: [Builder.Problem]
    }

    /// What to mark in the file on screen.
    private var marks: Marks {
        let path = model.activeID?.resolvingSymlinksInPath().path
        return Marks(file: model.activeID, problems: builder.problems(in: project).filter {
            $0.file?.resolvingSymlinksInPath().path == path
        })
    }

    private var branch: String? { EditorModel.branch(at: project.url) }

    var body: some View {
        WithPerceptionTracking {
            Group {
                if isCompact { compactLayout } else { wideLayout }
            }
            .onUpdate(of: scenePhase) {
                if scenePhase == .active { model.refresh() } else { model.saveAll() }
            }
            .statusBarHidden(!isCompact)
            .onAppear {
                CompletionService.shared.open(project.url)
                debugger.open(projectFolder)
            }
            .onUpdate(of: debugMarks, initial: true) { showDebugMarks() }
            // Goes to where the app stopped.
            .onUpdate(of: debugger.location) {
                guard let location = debugger.location else { return }
                // The same file may be open under another spelling of its path.
                let path = location.file.resolvingSymlinksInPath().path
                model.open(model.files.first { $0.url.resolvingSymlinksInPath().path == path }?.url ?? location.file)
                if isCompact { showsCode = true }
                showDebugMarks()
                Task { model.active?.textView?.reveal(line: location.line) }
            }
            .onUpdate(of: previewNeedsRoom, initial: true) { _, needsRoom in
                if needsRoom {
                    hidFilesForPreview = showsFiles
                    showsFiles = false
                } else if hidFilesForPreview {
                    hidFilesForPreview = false
                    showsFiles = true
                }
            }
            // The code changes behind the pop-up as the choices are made.
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
                model.files.forEach { $0.textView?.applySettings() }
            }
            .fullScreenCover(isPresented: $showsPackages, onDismiss: {
                model.refresh()
                CompletionService.shared.reset()
            }) { WithPerceptionTracking {
                DialogContainer { PackagesDialog(projectURL: project.url) }
 } }
            .fullScreenCover(isPresented: $showsAppearance) { WithPerceptionTracking {
                DialogContainer { AppearanceDialog() }
                    .statusBarHidden(!isCompact)
 } }
            .onDisappear {
                CompletionService.shared.close()
                Task { await debugger.stop() }
            }
            // Checks a file when it comes to the front, and again once macOS is up.
            .onUpdate(of: model.activeID, initial: true) { model.active?.check() }
            .onUpdate(of: MacEngine.shared.state) { model.active?.check() }
            .onUpdate(of: marks, initial: true) { model.active?.textView?.problems = marks.problems }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                isKeyboardUp = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                isKeyboardUp = false
            }
            // With the console kept away, a failure still has to be seen.
            .onUpdate(of: builder.status) {
                if builder.status == "Failed" && (!showsConsoleWhenBuilding || isDebugBuild) {
                    consoleTab = .build
                    openConsole()
                }
            }
            .confirmationDialog(
                "Sign with which team?",
                isPresented: .constant(builder.teamChoices != nil && !showsConsole),
                titleVisibility: .visible, presenting: builder.teamChoices
            ) {
                teamButtons($0)
            }
            // What was done in the terminal shows up in the editor.
            .fullScreenCover(isPresented: $showsConsole, onDismiss: { model.refresh() }) { WithPerceptionTracking {
                DialogContainer {
                    ConsoleDialog(folder: project.url, tab: $consoleTab)
                        // The dialog has to come from the pop-up while it is up.
                        .confirmationDialog(
                            "Sign with which team?",
                            isPresented: .constant(builder.teamChoices != nil),
                            titleVisibility: .visible, presenting: builder.teamChoices
                        ) {
                            teamButtons($0)
                        }
                }
                .statusBarHidden(!isCompact)
 } }
            .fullScreenCover(isPresented: $showsProblems) {
                DialogContainer { ProblemsDialog(project: project, open: { open($0) }, fix: { apply($1, for: $0) }) }
                    .statusBarHidden(!isCompact)
            }
            .fullScreenCover(isPresented: $showsCodeSearch) { WithPerceptionTracking {
                DialogContainer {
                    CodeSearchDialog(root: model.root ?? project.url, query: $codeQuery) { match in
                        model.open(match.url, line: match.line, column: match.column)
                        if isCompact { showsCode = true }
                    }
                }
                .statusBarHidden(!isCompact)
 } }
            .fullScreenCover(isPresented: $showsSettings, onDismiss: {
                model.refresh()
                CompletionService.shared.reset()
            }) { WithPerceptionTracking {
                DialogContainer { ProjectSettingsDialog(project: project) }
                    .statusBarHidden(!isCompact)
 } }
            .fullScreenCover(isPresented: $showsGit, onDismiss: {
                model.refresh()
                // Another branch may have other files.
                CompletionService.shared.reset()
                builder.forgetLive()
                model.active?.check()
            }) { WithPerceptionTracking {
                DialogContainer { GitDialog(folder: project.url) }
                    .statusBarHidden(!isCompact)
 } }
            .alert("File Changed Elsewhere", isPresented: Binding(
                get: { model.active?.hasConflict == true },
                set: { if !$0 { model.active?.hasConflict = false } }
            )) {
                Button("Keep My Version") { model.active?.save(overwriting: true) }
                Button("Use the Other Version", role: .destructive) { model.active?.reload() }
                Button("Decide Later", role: .cancel) {}
            } message: {
                Text("“\(model.active?.name ?? "")” was changed or removed outside the editor.")
            }
            .alert("Jump to Definition", isPresented: Binding(
                get: { model.notice != nil },
                set: { if !$0 { model.notice = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.notice ?? "")
            }
            .alert("Couldn’t Save", isPresented: Binding(
                get: { model.active?.saveError != nil },
                set: { if !$0 { model.active?.saveError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.active?.saveError ?? "")
            }
        }
    }

    @ViewBuilder private func teamButtons(_ choices: [Builder.TeamChoice]) -> some View {
        ForEach(choices) { choice in
            Button("\(choice.team.name) (\(choice.team.id))") { builder.chooseTeam(choice) }
        }
        Button("Cancel", role: .cancel) { builder.chooseTeam(nil) }
    }

    private var navigator: some View {
        FileNavigator(
            model: model, branch: branch, isCompact: isCompact, didOpen: { showsCode = true },
            showGit: { model.saveAll(); presentingDialog { showsGit = true } }
        )
    }

    /// The code panel runs the full height; project controls sit above the file list.
    private var wideLayout: some View {
        HStack(spacing: 8) {
            if showsFiles {
                VStack(spacing: 6) {
                    projectControls
                    navigator
                        .background(Color(.secondarySystemBackground), in: panelShape)
                }
                .frame(width: UIDevice.current.isActualPad ? 300 : 260)
                .ignoresSafeArea(.keyboard, edges: .bottom)
            }
            editor
        }
        .padding(6)
        // Down to the bottom edge too; the keyboard still pushes it up.
        .ignoresSafeArea(.container, edges: .bottom)
    }

    /// Corners that follow the screen's where a panel reaches them, so the frame doesn't cut them off.
    private var panelShape: AnyShape {
        cornerPanel()
    }

    // MARK: Narrow layout

    @ViewBuilder private var compactLayout: some View {
        if showsCode, let file = model.active {
            compactCode(file)
                .transition(.move(edge: .trailing))
                // The usual swipe from the left edge to go back.
                .simultaneousGesture(DragGesture().onEnded {
                    if Preferences.isOn(Preferences.swipesBack), $0.startLocation.x < 24, $0.translation.width > 80 { leaveCode() }
                })
        } else {
            compactHome
        }
    }

    private func leaveCode() {
        model.active?.textView?.resignFirstResponder()
        model.saveAll()
        withAnimation(.snappy) { showsCode = false }
    }

    private var compactHome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: close) { barIcon("chevron.backward") }
                    .accessibilityLabel("Back to Projects")
                Text(project.name).font(.title3.bold()).lineLimit(1)
                Spacer()
                runButton
                Menu {
                    Button("Swift Packages", systemImage: "shippingbox") {
                        model.saveAll()
                        presentingDialog { showsPackages = true }
                    }
                    Button("Project Settings", systemImage: "gearshape") {
                        model.saveAll()
                        presentingDialog { showsSettings = true }
                    }
                    Button("Show in Files", systemImage: "folder") { showInFiles() }
                } label: {
                    barIcon("ellipsis")
                }
                .accessibilityLabel("More")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            Divider()

            Group {
                switch tab {
                case .files:
                    navigator
                case .git:
                    GitView(folder: project.url, didChange: { model.refresh() })
                case .issues:
                    ProblemsList(project: project, open: { open($0) }, fix: { apply($1, for: $0) })
                case .console:
                    ConsoleView(folder: project.url, tab: $consoleTab)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if showsDebugPanel { DebugPanel(isCompact: true) }
            // Above the keyboard there's no room to spare for the tabs.
            // Half folded, the keyboard is always there, so the layout is the same with and without it.
            if !isKeyboardUp && !(FoldDeck.shared.isHalfFolded && model.active?.textView != nil) {
            Divider()
            HStack(spacing: 0) {
                ForEach(CompactTab.allCases, id: \.self) { item in WithPerceptionTracking {
                    Button { tab = item } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.symbol).font(.title3).frame(height: 24)
                            Text(item.title).font(.caption2)
                        }
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .contentShape(.rect)
                    }
                    .foregroundStyle(tab == item ? Color.accentColor : .secondary)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
 } }
            }
            }
        }
        .buttonStyle(.plain)
    }

    private func compactCode(_ file: EditorFile) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button(action: leaveCode) { barIcon("chevron.backward") }
                    .accessibilityLabel("Back to Files")
                VStack(alignment: .leading, spacing: 0) {
                    Text(file.name).font(.headline)
                    Text(project.name).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer()
                Button {
                    file.textView?.findInteraction?.presentFindNavigator(showingReplace: false)
                } label: {
                    barIcon("magnifyingglass")
                }
                .accessibilityLabel("Find")
                if hasUIPreview {
                    Button { model.saveAll(); showsPreviewSheet = true } label: { barIcon("eye") }
                        .accessibilityLabel("Show Preview")
                }
                moreMenu
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            Divider()
            document
            if showsDebugPanel { DebugPanel(isCompact: true) }
            Divider()
            HStack(spacing: 6) {
                Text(language)
                if file.textView != nil {
                    Text("·")
                    Text("Ln \(file.line) Col \(file.column)").monospacedDigit()
                }
                Spacer()
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground))
        }
        .buttonStyle(.plain)
        // No room beside the code, so the preview comes over it.
        .sheet(isPresented: $showsPreviewSheet) { WithPerceptionTracking {
            PreviewPane(folder: project.url, model: model).padding(.top, 8)
 } }
    }

    // MARK: Top bar

    private func barIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3).frame(width: 44, height: 44).contentShape(.rect)
    }

    private var projectControls: some View {
        HStack(spacing: 4) {
            Button(action: close) { barIcon("chevron.backward") }
                .hoverEffect()
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .accessibilityLabel("Back to Projects")
            Menu {
                Button("Project Settings", systemImage: "gearshape") {
                        model.saveAll()
                        presentingDialog { showsSettings = true }
                    }
                    Button("Show in Files", systemImage: "folder") { showInFiles() }
            } label: {
                HStack(spacing: 6) {
                    Text(project.name).font(.headline).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
                .frame(minHeight: 44)
            }
            Spacer(minLength: 0)
            Button { withAnimation(.snappy) { showsFiles.toggle() } } label: {
                barIcon("sidebar.left")
                    .background(showsFiles ? AnyShapeStyle(.tertiaryFill) : AnyShapeStyle(.clear),
                                in: .rect(cornerRadius: 10))
            }
            .hoverEffect()
            .keyboardShortcut("0")
            .accessibilityLabel("Files")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    /// Tap to build and install. Holding offers the other ways, and while building it stops.
    @ViewBuilder private var runButton: some View {
        if builder.isBuilding || debugger.isActive {
            Button { builder.stop() } label: { barIcon("stop.fill") }
                .hoverEffect()
                .keyboardShortcut(".")
                .accessibilityLabel("Stop")
        } else {
            Menu {
                Button("Build and Run", systemImage: "play") { build(.run) }
                if hasDebugger {
                    Button("Debug", systemImage: "ladybug") { build(.debug) }
                        .keyboardShortcut("y")
                }
                Button("Build", systemImage: "hammer") { build(.build) }
                Button("Install Last Build", systemImage: "arrow.down.app") { build(.install) }
                Button("Package .ipa", systemImage: "shippingbox") { build(.ipa) }
                Divider()
                Toggle("Open App After Installing", systemImage: "iphone.and.arrow.forward", isOn: $opensAfterInstall)
                buildChoices
                Button("Choose Team Again", systemImage: "person.2") { builder.forgetTeam(of: project) }
            } label: {
                barIcon("play.fill")
            } primaryAction: {
                build(.run)
            }
            .hoverEffect()
            .keyboardShortcut("r")
            .accessibilityLabel("Run")
        }
    }

    @ViewBuilder private var buildChoices: some View {
        let _ = builder.settingsChanged
        let schemes = builder.schemes(of: project)
        if schemes.count > 1 {
            Picker("Scheme", systemImage: "square.stack", selection: Binding(
                get: { builder.scheme(of: project) ?? schemes.first { $0 == project.name } ?? schemes[0] },
                set: { builder.setScheme($0, of: project) }
            )) {
                ForEach(schemes, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
        }
        // The wide layout changes it in the bar under the code, which the narrow one doesn't have.
        if isCompact {
            configurationPicker.pickerStyle(.menu)
        }
    }

    private var configurationPicker: some View {
        Picker("Configuration", systemImage: "slider.horizontal.3", selection: Binding(
            get: { builder.configuration(of: project) },
            set: { builder.setConfiguration($0, of: project) }
        )) {
            Text("Debug").tag("Debug")
            Text("Release").tag("Release")
        }
    }

    private func build(_ action: Builder.Action) {
        model.saveAll()
        builder.start(action, project: project)
        isDebugBuild = action == .debug
        consoleTab = .build
        // Debugging is watched from the editor itself.
        if showsConsoleWhenBuilding && action != .debug { openConsole() }
    }

    private func showDebugMarks() {
        guard let textView = model.active?.textView, let file = model.activeID else { return }
        textView.onToggleBreakpoint = hasDebugger && file.pathExtension == "swift" ? { debugger.toggle(line: $0, in: file) } : nil
        textView.onBreakpointsMoved = { debugger.set($0, in: file) }
        textView.breakpoints = debugMarks.breakpoints
        textView.pausedLine = debugMarks.pausedLine
    }

    private func open(_ problem: Builder.Problem) {
        guard let file = problem.file else { return openConsole() }
        model.open(file, line: problem.line, column: problem.column)
        if isCompact { showsCode = true }
    }

    private func apply(_ fix: Builder.Fix, for problem: Builder.Problem) {
        open(problem)
        model.active?.textView?.apply(fix, for: problem)
    }

    private func openConsole() {
        if isCompact {
            if showsCode { leaveCode() }
            tab = .console
        } else {
            presentingDialog { showsConsole = true }
        }
    }

    private var moreMenu: some View {
            Menu {
                Button("Save", systemImage: "square.and.arrow.down") { model.active?.save() }
                    .keyboardShortcut("s")
                Button("Find and Replace", systemImage: "magnifyingglass") {
                    model.active?.textView?.findInteraction?.presentFindNavigator(showingReplace: true)
                }
                Button("Find in Files", systemImage: "text.magnifyingglass") {
                    model.active?.textView?.resignFirstResponder()
                    model.saveAll()
                    presentingDialog { showsCodeSearch = true }
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("Appearance", systemImage: "textformat.size") {
                    model.active?.textView?.resignFirstResponder()
                    presentingDialog { showsAppearance = true }
                }
                Button("Undo", systemImage: "arrow.uturn.backward") { model.active?.textView?.undoManager?.undo() }
                Button("Redo", systemImage: "arrow.uturn.forward") { model.active?.textView?.undoManager?.redo() }
            } label: {
                barIcon("ellipsis")
            }
            .accessibilityLabel("More")
    }

    // MARK: Editor

    private var editor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // With the file list hidden, its controls move here.
                if !showsFiles {
                    projectControls.fixedSize()
                    Divider().frame(height: 24).padding(.horizontal, 6)
                }
                tabs
                HStack(spacing: 4) {
                    // Only the wide layout has room beside the code.
                    if hasUIPreview && !isCompact {
                        Button { showsPreview.toggle() } label: {
                            barIcon(showsPreview ? "eye.fill" : "eye")
                        }
                        .hoverEffect()
                        .keyboardShortcut(.return, modifiers: [.command, .option])
                        .accessibilityLabel(showsPreview ? "Hide Preview" : "Show Preview")
                    }
                    runButton
                    moreMenu
                }
                .buttonStyle(.plain)
                .padding(.trailing, 4)
            }
            Divider()
            HStack(spacing: 0) {
                document
                if hasUIPreview && showsPreview && !isCompact {
                    Divider()
                    PreviewPane(folder: project.url, model: model)
                        .horizontalShare(0.34)
                }
            }
            if showsDebugPanel { DebugPanel() }
            Divider()
            statusBar
        }
        .background(Color(.systemBackground))
        .clipShape(panelShape)
        .overlay { panelShape.stroke(.separatorLine, lineWidth: 1) }
    }

    private var document: some View {
        Group {
            if let file = model.active {
                if let textView = file.textView {
                    HostedTextView(textView: textView, isCompact: isCompact,
                                   keepsKeyboard: FoldDeck.shared.isHalfFolded).id(file.id)
                } else if let image = UIImage(contentsOfFile: file.url.path) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                        .padding(24)
                } else {
                    UnavailableView("Can’t Edit This File", systemImage: "doc",
                                           description: Text("Only text files can be opened here."))
                }
            } else {
                UnavailableView("No File Open", systemImage: "doc.text",
                                       description: Text("Choose a file from the list."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var tabs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(model.files) { file in WithPerceptionTracking {
                    let isActive = file.id == model.activeID
                    HStack(spacing: 0) {
                        Button { model.activeID = file.id } label: {
                            HStack(spacing: 8) {
                                FileIcon(url: file.url, isDirectory: false)
                                Text(Preferences.title(of: file.url, showsExtensions: showsExtensions)).lineLimit(1)
                            }
                            .padding(.leading, 16)
                            .padding(.trailing, isActive ? 4 : 16)
                            .frame(minHeight: 46)
                            .contentShape(.rect)
                        }
                        if isActive {
                            Button { model.close(file) } label: {
                                Image(systemName: "xmark").font(.footnote).frame(width: 40, height: 44).contentShape(.rect)
                            }
                            .keyboardShortcut("w")
                            .accessibilityLabel("Close \(file.name)")
                        }
                    }
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(isActive ? Color.accentColor : .clear).frame(height: 2)
                    }
 } }
            }
        }
        .buttonStyle(.plain)
        .scrollIndicators(.hidden)
        .frame(height: 46)
    }

    private var statusBar: some View {
        HStack(spacing: 14) {
            Text(language)
            Divider().frame(height: 20)
            ProblemsButton(project: project) { presentingDialog { showsProblems = true } }
            Spacer()
            // Says how the build is going when the console isn't there to.
            if !showsConsoleWhenBuilding, let status = builder.status {
                Text(status).lineLimit(1)
                Divider().frame(height: 20)
            }
            // What the next build is made as, and where to change it.
            let _ = builder.settingsChanged
            Menu {
                configurationPicker.pickerStyle(.inline)
            } label: {
                HStack(spacing: 4) {
                    Text(builder.configuration(of: project))
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .accessibilityLabel("Configuration: \(builder.configuration(of: project))")
            Divider().frame(height: 20)
            if let file = model.active, file.textView != nil {
                Text("Ln \(file.line), Col \(file.column)").monospacedDigit()
                Divider().frame(height: 20)
            }
            Button {
                // The terminal works on the files as they are on disk.
                model.saveAll()
                consoleTab = builder.isBuilding ? .build : .terminal
                model.active?.textView?.resignFirstResponder()
                presentingDialog { showsConsole = true }
            } label: {
                Image(systemName: "apple.terminal").frame(width: 44, height: 44).contentShape(.rect)
            }
            .accessibilityLabel("Console")
            // The narrow layout has its own in the bar above the keys.
            if isKeyboardUp && !isCompact && UIDevice.current.isActualPad {
                Button {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down").frame(width: 44, height: 44).contentShape(.rect)
                }
                .accessibilityLabel("Hide Keyboard")
            }
        }
        .buttonStyle(.plain)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(Color(.secondarySystemBackground))
    }

    private var language: String {
        switch model.active?.url.pathExtension {
        case "swift": "Swift"
        case "json": "JSON"
        case "md": "Markdown"
        case "plist": "Property List"
        case nil: "—"
        default: "Text"
        }
    }

    // MARK: Actions

    private func close() {
        model.saveAll()
        // Stay if an edit couldn't be written, so it isn't lost.
        if let stuck = model.files.first(where: \.isDirty) {
            model.activeID = stuck.id
        } else {
            dismiss()
        }
    }

    private func showInFiles() {
        let folder = project.url.hasDirectoryPath ? project.url : project.url.deletingLastPathComponent()
        var components = URLComponents(url: folder, resolvingAgainstBaseURL: false)
        components?.scheme = "shareddocuments"
        if let url = components?.url { openURL(url) }
    }

    private func present(_ value: Binding<String?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

private struct HostedTextView: UIViewRepresentable {
    let textView: CodeTextView
    let isCompact: Bool
    let keepsKeyboard: Bool

    func makeUIView(context: Context) -> CodeTextView { textView }
    func updateUIView(_ uiView: CodeTextView, context: Context) {
        uiView.isCompact = isCompact
        uiView.keepsKeyboard = keepsKeyboard
    }
}
