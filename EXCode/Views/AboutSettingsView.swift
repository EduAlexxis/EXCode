import Perception
import SwiftUI

/// Which EXCode this is, what using it is subject to, and the work of others it is built from.
struct AboutSettingsView: View {
    private struct Credit: Identifiable {
        let name: String
        let by: String
        let use: String
        let license: String
        let link: String
        var id: String { name }
    }

    private let groups: [(title: String, symbol: String, credits: [Credit])] = [
        ("macOS and This Device", "apple.terminal", [
            Credit(name: "SwiptermKit", by: "nekohasekai", use: "Runs macOS inside EXCode", license: "GPLv3+",
                   link: "https://github.com/swipt-automation/SwiptermKit"),
            Credit(name: "Swipterm", by: "nekohasekai", use: "Pairing, certificates and Apple sign-in", license: "GPLv3+",
                   link: "https://github.com/swipt-automation"),
            Credit(name: "libcoredevice", by: "nekohasekai", use: "How JIT is turned on", license: "GPLv3+",
                   link: "https://github.com/swipt-automation"),
            Credit(name: "idevice", by: "Jackson Coxson", use: "Installs your apps on this device", license: "MIT",
                   link: "https://github.com/jkcoxson/idevice"),
        ]),
        ("Terminal and Git", "chevron.left.forwardslash.chevron.right", [
            Credit(name: "libghostty-spm", by: "Lakr233, on Ghostty", use: "The terminal", license: "MIT",
                   link: "https://github.com/Lakr233/libghostty-spm"),
            Credit(name: "DisplayLink", by: "Lakr Aream", use: "Draws the terminal smoothly", license: "MIT",
                   link: "https://github.com/Lakr233/DisplayLink"),
            Credit(name: "SwiftGitX", by: "İbrahim Çetin", use: "Git in Swift", license: "MIT",
                   link: "https://github.com/ibrahimcetin/SwiftGitX"),
            Credit(name: "libgit2", by: "The libgit2 contributors", use: "Git itself", license: "GPLv2 + exception",
                   link: "https://github.com/libgit2/libgit2"),
        ]),
        ("Apple Sign-In", "key", [
            Credit(name: "swift-srp", by: "XcodesOrg", use: "Signs in without sending the password", license: "Apache 2.0",
                   link: "https://github.com/XcodesOrg/swift-srp"),
            Credit(name: "big-num", by: "Adam Fowler", use: "The sign-in’s arithmetic", license: "MIT",
                   link: "https://github.com/adam-fowler/big-num"),
            Credit(name: "Swift Crypto", by: "Apple", use: "Encryption", license: "Apache 2.0",
                   link: "https://github.com/apple/swift-crypto"),
        ]),
    ]

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "Version \(info?["CFBundleShortVersionString"] as? String ?? "—") (\(info?["CFBundleVersion"] as? String ?? "—"))"
    }

    @AppStorage(RootView.welcomed) private var isWelcomed = true

    var body: some View {
        WithPerceptionTracking {
            SettingsPage {
                VStack(spacing: 4) {
                    AppMark()
                    Text("EXCode").font(.title2.bold()).padding(.top, 8)
                    Text(version).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)

                SettingsPanel {
                    NavigationLink { DiagnosticLogView() } label: {
                        row(symbol: "stethoscope", title: "Diagnostic Log", trailing: "chevron.forward")
                    }
                    Divider()
                    Link(destination: URL(string: "https://buymeacoffee.com/edualexxis")!) {
                        row(symbol: "cup.and.saucer", title: "Buy Me a Coffee", trailing: "arrow.up.right")
                    }
                    Divider()
                    Button { isWelcomed = false } label: {
                        row(symbol: "hand.wave", title: "Show Welcome Screen", trailing: "chevron.forward")
                    }
                    Divider()
                    NavigationLink { TermsView() } label: {
                        row(symbol: "doc.text", title: "Terms of Use", trailing: "chevron.forward")
                    }
                    Divider()
                    Link(destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!) {
                        row(symbol: "scroll", title: "GNU General Public License", trailing: "arrow.up.right")
                    }
                }
                .buttonStyle(.plain)

                Text("Built With").font(.title3.bold()).frame(maxWidth: 720, alignment: .leading).padding(.top, 8)
                ForEach(groups, id: \.title) { group in WithPerceptionTracking {
                    SettingsPanel {
                        Label(group.title, systemImage: group.symbol)
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(group.credits) { credit in WithPerceptionTracking {
                            Divider()
                            Link(destination: URL(string: credit.link)!) { row(credit) }
                                .buttonStyle(.plain)
                                .hoverEffect()
 } }
                    }
 } }

                Text("Thank you to everyone who made these.\nEXCode is not affiliated with or endorsed by Swipterm or Apple.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 720)
                    .padding(.vertical, 4)
            }
        }
    }

    private func row(symbol: String, title: String, trailing: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 28)
            Text(title)
            Spacer(minLength: 8)
            Image(systemName: trailing).font(.footnote).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 32)
        .contentShape(.rect)
    }

    private func row(_ credit: Credit) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(credit.name).fontWeight(.medium)
                Text(credit.use).font(.footnote)
                Text("by \(credit.by)").font(.caption).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Text(credit.license)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.secondaryFill, in: .capsule)
            Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
    }
}
