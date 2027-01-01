import Foundation

/// The App Group this copy was signed with. Another developer account re-signing the app has to use a different one,
/// as a group's name belongs to one team.
nonisolated enum AppGroup {
    static let identifier: String = {
        let entitlements = SigningCertificate.profile?["Entitlements"] as? [String: Any]
        let groups = entitlements?["com.apple.security.application-groups"] as? [String] ?? []
        // A profile can list several. Only one the app really has access to has a folder.
        let usable = groups.sorted { $0.contains("EXCode") && !$1.contains("EXCode") }.first {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        }
        return usable ?? "group.\(Bundle.main.bundleIdentifier!)"
    }()

    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }
}
