import SwiftUI

@main
struct EXCodeApp: App {
    @State private var store = ProjectStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .roomyOnPad()
                .keepsAboveFold(store)
                .environment(store)
                // Unit tests run inside the app and don't need macOS.
                .onAppear {
                    Preferences.applyAppearance()
                    UIApplication.shared.isIdleTimerDisabled = Preferences.isOn(EditorPreferences.keepsAwake, otherwise: false)
                }
                .task {
                    guard NSClassFromString("XCTestCase") == nil else { return }
                    AppLifecycle.shared.start()
                    await MacEngine.shared.prepare()
                    await MacEngine.shared.startIfSetUp()
                    #if DEBUG
                    // For checking the build from the Mac: compiles the named project without signing or installing.
                    if let name = UserDefaults.standard.string(forKey: "compile"),
                       let project = store.projects.first(where: { $0.name == name }) {
                        Builder.shared.start(.compile, project: project)
                    }
                    if let name = UserDefaults.standard.string(forKey: "sign"),
                       let project = store.projects.first(where: { $0.name == name }) {
                        Builder.shared.start(.build, project: project)
                    }
                    #endif
                }
        }

        WindowGroup("Project", for: Project.ID.self) { $id in
            EditorView(projectID: id)
                .roomyOnPad()
                .keepsAboveFold(store)
                .environment(store)
                .onAppear { Preferences.applyAppearance() }
        }
    }
}
