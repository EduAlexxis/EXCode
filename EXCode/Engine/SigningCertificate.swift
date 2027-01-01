import CryptoKit
import Foundation
import Security
import SwiptermDarwin

/// The developer certificate that signs the code of macOS programs, kept in the Keychain of this device.
nonisolated struct SigningCertificate: Codable, Sendable {
    let pkcs12: Data
    let password: String

    enum Failure: LocalizedError {
        case noTeam
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .noTeam: "This copy of EXCode has no provisioning profile, so its team is unknown."
            case let .keychain(status): "The Keychain refused the certificate (\(status))."
            }
        }
    }

    /// Throws when the password is wrong or the certificate belongs to another team than the app.
    func makeSigner(in caches: URL) throws -> DarwinSigner {
        guard let team = Self.teamIdentifier else { throw Failure.noTeam }
        return try DarwinSigner(
            pkcs12: pkcs12, password: password, teamIdentifier: team,
            identifier: Bundle.main.bundleIdentifier!,
            directory: caches.appendingPathComponent("DarwinSignedCache", isDirectory: true),
            capacity: 4 << 30
        )
    }

    private static var query: [CFString: Any] { [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "com.edualexxis.EXCode.signing",
        kSecAttrAccount: "certificate",
    ] }

    static func load() -> SigningCertificate? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SigningCertificate.self, from: data)
    }

    func save() throws {
        SecItemDelete(Self.query as CFDictionary)
        let attributes: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(self),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemAdd(Self.query.merging(attributes) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    static var teamIdentifier: String? {
        (profile?["TeamIdentifier"] as? [String])?.first
    }

    /// The fingerprints of the certificates that signed this copy of the app may be one of.
    static var profileFingerprints: [String] {
        (profile?["DeveloperCertificates"] as? [Data] ?? []).map {
            Insecure.SHA1.hash(data: $0).map { String(format: "%02X", $0) }.joined()
        }
    }

    static var profile: [String: Any]? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound ..< data.endIndex)
        else { return nil }
        return try? PropertyListSerialization.propertyList(
            from: data[start.lowerBound ..< end.upperBound], format: nil
        ) as? [String: Any]
    }
}
