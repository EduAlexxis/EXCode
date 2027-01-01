import UIKit

/// How code is shown and typed, as chosen under General and Appearance.
nonisolated enum EditorPreferences {
    static let theme = "editorTheme"
    static let typeface = "editorTypeface"
    static let lineSpacing = "editorLineSpacing"
    static let showsLineNumbers = "editorShowsLineNumbers"
    static let highlightsLine = "editorHighlightsLine"
    static let showsGuides = "editorShowsIndentGuides"
    static let pageGuide = "editorPageGuide"
    static let indentWidth = "editorIndentWidth"
    static let indentsWithTabs = "editorIndentsWithTabs"
    static let closesPairs = "editorClosesPairs"
    static let trimsSpace = "editorTrimsTrailingSpace"
    static let completes = "editorShowsSuggestions"
    static let showsLiveIssues = "editorShowsLiveIssues"
    static let keepsAwake = "keepsScreenAwake"

    enum Theme: String, CaseIterable {
        case standard = "Default"
        case classic = "Classic"
        case sunset = "Sunset"
        case plain = "Plain"
    }

    enum Typeface: String, CaseIterable {
        case system = "SF Mono"
        case menlo = "Menlo"
        case courier = "Courier"
    }

    enum Spacing: String, CaseIterable {
        case tight = "Tight"
        case normal = "Normal"
        case relaxed = "Relaxed"

        var points: CGFloat {
            switch self {
            case .tight: 0
            case .normal: 3
            case .relaxed: 7
            }
        }
    }

    private static var store: UserDefaults { .standard }
    private static func value<T: RawRepresentable>(_ key: String, _ standard: T) -> T where T.RawValue == String {
        store.string(forKey: key).flatMap(T.init) ?? standard
    }

    static var currentTheme: Theme { value(theme, .standard) }
    static var currentTypeface: Typeface { value(typeface, .system) }
    static var spacing: Spacing { value(lineSpacing, .tight) }
    static var width: Int { [2, 4, 8].contains(store.integer(forKey: indentWidth)) ? store.integer(forKey: indentWidth) : 4 }
    /// What Tab and a new level of braces type.
    static var indent: String { store.bool(forKey: indentsWithTabs) ? "\t" : String(repeating: " ", count: width) }

    /// Changes whenever something that alters how code looks does.
    static var appearanceSignature: String {
        [theme, typeface, lineSpacing, showsLineNumbers, highlightsLine, showsGuides, pageGuide, indentWidth,
         Preferences.showsDebugger, Preferences.wrapsLines, Preferences.fontSize]
            .map { "\(store.object(forKey: $0) ?? "-")" }.joined(separator: "|")
    }
}
