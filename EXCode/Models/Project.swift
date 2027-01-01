import SwiftUI

struct Project: Identifiable, Hashable {
    enum Kind {
        case code, swift, data, database

        var symbol: String {
            switch self {
            case .code: "chevron.left.forwardslash.chevron.right"
            case .swift: "swift"
            case .data: "curlybraces"
            case .database: "cylinder.split.1x2"
            }
        }
    }

    /// Canonical file path.
    let id: String
    /// Keep this exact URL value: it carries the security scope for items outside the app.
    var url: URL
    var name: String
    var location: String
    var date: Date
    var kind: Kind
    var isRecent: Bool
    var isOnDevice: Bool
    var isInCloud: Bool
    var isRepository: Bool
}

enum SidebarSection: String, CaseIterable, Identifiable {
    case recents, onDevice, iCloud, repositories

    var id: Self { self }

    @MainActor var title: String {
        switch self {
        case .recents: "Recents"
        case .onDevice: "On My \(UIDevice.current.model)"
        case .iCloud: "iCloud Drive"
        case .repositories: "Repositories"
        }
    }

    @MainActor var symbol: String {
        switch self {
        case .recents: "clock"
        case .onDevice: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        case .iCloud: "icloud"
        case .repositories: "arrow.triangle.branch"
        }
    }

    var headline: String { self == .recents ? "Recent" : "All" }

    func contains(_ project: Project) -> Bool {
        switch self {
        case .recents: project.isRecent
        case .onDevice: project.isOnDevice
        case .iCloud: project.isInCloud
        case .repositories: project.isRepository
        }
    }
}
