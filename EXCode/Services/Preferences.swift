import UIKit

/// What the Settings pages keep, and the value each has until changed.
enum Preferences {
    static let fontSize = "editorFontSize"
    static let wrapsLines = "editorWrapsLines"
    static let appearance = "appearance"
    static let reopensLastProject = "reopensLastProject"
    static let startsOnRecents = "startsOnRecents"
    static let showsExtensions = "showsFileExtensions"
    static let confirmsDeletion = "confirmsDeletion"
    static let autosaves = "autosaves"
    static let restoresTabs = "restoresTabs"
    static let showsUIPreview = "showsUIPreview"
    static let showsFiles = "showsFilesOnOpen"
    static let showsHiddenFiles = "showsHiddenFiles"
    static let reusesTab = "opensFilesInSameTab"
    static let swipesBack = "swipesBack"
    /// Off until asked for: most looking into an app is done with its logs.
    static let showsDebugger = "showsDebugger"

    static func isOn(_ key: String, otherwise: Bool = true) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil ? otherwise : UserDefaults.standard.bool(forKey: key)
    }

    static var defaultFontSize: Int { UIDevice.current.isActualPad ? 17 : 15 }

    static var codeFontSize: Int {
        let size = UserDefaults.standard.integer(forKey: fontSize)
        return size == 0 ? defaultFontSize : size
    }

    enum Appearance: String, CaseIterable {
        case system = "System"
        case light = "Light"
        case dark = "Dark"
    }

    @MainActor static func applyAppearance() {
        let chosen = UserDefaults.standard.string(forKey: appearance).flatMap(Appearance.init) ?? .system
        let style: UIUserInterfaceStyle = switch chosen {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.windows.forEach { $0.overrideUserInterfaceStyle = style }
        }
    }

    /// A file's name as the lists and tabs show it.
    static func title(of url: URL, showsExtensions: Bool) -> String {
        let name = url.lastPathComponent
        let short = url.deletingPathExtension().lastPathComponent
        return showsExtensions || url.hasDirectoryPath || short.isEmpty ? name : short
    }
}
