import Perception
import SwiftUI

/// Getting around a project: its file list and its tabs.
struct NavigationSettingsView: View {
    @AppStorage(Preferences.showsFiles) private var showsFiles = true
    @AppStorage(Preferences.showsHiddenFiles) private var showsHiddenFiles = false
    @AppStorage(Preferences.reusesTab) private var reusesTab = false
    @AppStorage(Preferences.swipesBack) private var swipesBack = true

    var body: some View {
        WithPerceptionTracking {
            SettingsPage {
                SettingsPanel {
                    Toggle(isOn: $showsFiles) {
                        Text("Show Files When a Project Opens")
                        Text("Off starts with the whole width for code.")
                    }
                    Divider()
                    Toggle(isOn: $showsHiddenFiles) {
                        Text("Show Hidden Files")
                        Text("Files whose names start with a dot, such as .gitignore.")
                    }
                }
                SettingsPanel {
                    Toggle(isOn: $reusesTab) {
                        Text("Open Files in the Same Tab")
                        Text("Another file takes the place of the one in front, which is saved first.")
                    }
                    Divider()
                    Toggle(isOn: $swipesBack) {
                        Text("Swipe to Go Back")
                        Text("On a narrow screen, swipe from the left edge of the code to return to the files.")
                    }
                }
            }
        }
    }
}
