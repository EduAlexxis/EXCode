import Perception
import SwiftUI
import XCTest
@testable import EXCode

/// Before iOS 17 a screen only refreshes for what it read inside `WithPerceptionTracking`. Perception reports a read
/// outside of it on any version, which fails the test that drew the screen.
@MainActor
final class TrackingTests: XCTestCase {
    private var root: URL!
    private var store: ProjectStore!
    private var project: Project!

    override func setUp() async throws {
        root = .temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try ProjectGenerator.create(ProjectDetails(template: .app(.iOS), productName: "Demo"), in: root)
        store = ProjectStore(documents: root, storage: root.appending(path: "library.json"))
        project = try XCTUnwrap(store.projects.first)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func draw(_ view: some View) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { view }.environment(store))
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(700))
        window.isHidden = true
        window.rootViewController = nil
    }

    @Perceptible final class Probe { var count = 0 }

    func testTheCheckNoticesAnUntrackedRead() async throws {
        struct Untracked: View {
            let probe = Probe()
            var body: some View { Text("\(probe.count)") }
        }
        XCTExpectFailure("Read outside of WithPerceptionTracking")
        try await draw(Untracked())
    }

    func testMainScreens() async throws {
        try await draw(LauncherView())
        try await draw(ProjectBrowserView(section: .recents))
        try await draw(SidebarView(selection: .constant(.recents), showsSettings: .constant(false)))
        try await draw(OnboardingView(finish: {}))
        try await draw(SplashView())
        try await draw(RootView())
    }

    func testSettings() async throws {
        try await draw(SettingsList())
        try await draw(SettingsSidebar(selection: .constant(SettingsCategory.allCases[0]), back: {}))
        for category in SettingsCategory.allCases { try await draw(SettingsDetail(category: category)) }
        try await draw(BuildSettingsView())
        try await draw(AccountsSettingsView())
        try await draw(AgentsSettingsView())
        try await draw(ComponentsSettingsView())
        try await draw(DevicesPanel())
    }

    func testDialogs() async throws {
        try await draw(NewProjectView(option: .app))
        try await draw(CloneRepositoryView())
        try await draw(CertificateDialog())
        try await draw(XcodeDialog())
        try await draw(GitHubSignInDialog())
        try await draw(GitHubRepositoriesView(search: "", open: { _ in }))
        try await draw(SettingsSearchDialog(select: { _ in }))
        try await draw(ProjectSettingsDialog(project: project))
        try await draw(PackagesDialog(projectURL: project.url))
        try await draw(ProblemsDialog(project: project, open: { _ in }, fix: { _, _ in }))
    }

    func testEditorScreens() async throws {
        let model = EditorModel(projectURL: project.url)
        try await draw(EditorView(projectID: project.id))
        try await draw(FileNavigator(model: model, branch: "main", didOpen: {}, showGit: {}))
        var tab = ConsoleTab.allCases[0]
        for each in ConsoleTab.allCases {
            tab = each
            try await draw(ConsoleView(folder: project.url, tab: Binding(get: { tab }, set: { tab = $0 })))
        }
        try await draw(DebugPanel())
        try await draw(GitView(folder: project.url))
        try await draw(CodeSearchDialog(root: project.url, query: .constant("Content"), open: { _ in }))
        try await draw(PreviewPane(folder: project.url, model: model))
    }
}
