import Perception
import SwiftUI

/// The terms EXCode is used under, and what it does with what you give it.
struct TermsView: View {
    private let sections: [(title: String, text: String)] = [
        ("Accepting These Terms",
         "By using EXCode you agree to these terms. If you don’t agree, don’t use it."),
        ("Your Rights to the Software",
         "Parts of EXCode are free software under the GNU General Public License, version 3 or later, and EXCode is "
         + "distributed under it. You may use, study, change and share it as that license allows, and you’re entitled "
         + "to its source code from whoever gave you the app. Nothing here limits any right the license gives you. "
         + "Other parts keep their own licenses, listed under About."),
        ("Apple’s Software and Your Apple Account",
         "EXCode doesn’t include Xcode or Apple’s SDKs. What you download from Apple or import is under Apple’s own "
         + "agreements, including the Xcode and Apple SDKs Agreement and the Apple Developer Program License Agreement. "
         + "It is your responsibility to read them and to make sure your use is allowed. Signing certificates and "
         + "accounts you use must be yours, or ones you have permission to use."),
        ("What You Build and Run",
         "Your code and apps stay yours. You’re responsible for what you write, build, install and publish, and for "
         + "having the rights to it. Don’t use EXCode to break the law, to get around someone else’s protections or "
         + "to distribute harmful software."),
        ("AI Agents and Other Services",
         "AI agents, GitHub and other services are run by their own companies, under their own terms, privacy "
         + "policies and prices. An agent can change and delete files and run commands. Check what it does, and keep "
         + "a copy of anything you can’t lose, for example by committing and pushing it."),
        ("Privacy",
         "EXCode has no analytics or advertising and its developer collects nothing from you. Projects, settings, "
         + "certificates and sign-in tokens are kept on your device, and in your iCloud Drive for projects you put "
         + "there. Your Apple Account password isn’t saved.\n\nEXCode connects to other places to do what you ask: "
         + "Apple to sign in, register devices and download Xcode; xcodereleases.com for the list of Xcode versions; "
         + "GitHub and other Git servers you use; your Mac, if you import a certificate from it; and the companies "
         + "whose agents you install. Adding your Apple Account to Xcode also uses a community-run “anisette” server, the "
         + "kind SideStore uses, to identify the Mac inside EXCode to Apple; your email and password aren’t sent to "
         + "it. What an agent is given or reads is sent to its company. Apps and tools you run "
         + "may connect wherever they are written to."),
        ("Advanced Features",
         "Pairing, JIT and the debugger use the device in ways most apps don’t. An iOS or iPadOS update can stop them "
         + "working. Removing files in Storage can’t be undone."),
        ("No Warranty",
         "EXCode is provided as it is, without warranty of any kind, to the extent the law allows. It may have bugs, "
         + "stop working or lose data."),
        ("Limit of Liability",
         "To the extent the law allows, the developer isn’t liable for any loss or damage from using EXCode or being "
         + "unable to, including lost data, lost profits, or problems with your device, accounts or apps. Some places "
         + "don’t allow these limits, and there your legal rights are unaffected."),
        ("Changes",
         "These terms may change with a new version of EXCode. Using that version means you accept them."),
    ]

    var body: some View {
        WithPerceptionTracking {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Last updated December 31, 2026").font(.footnote).foregroundStyle(.secondary)
                    ForEach(Array(sections.enumerated()), id: \.offset) { number, section in WithPerceptionTracking {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(number + 1). \(section.title)").font(.headline).accessibilityAddTraits(.isHeader)
                            Text(section.text).foregroundStyle(.secondary).textSelection(.enabled)
                        }
 } }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            .navigationTitle("Terms of Use")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
