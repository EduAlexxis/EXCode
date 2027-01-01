import Perception
import SwiftUI

/// What has to be in place before building: macOS running, and Xcode inside it.
struct ComponentsSettingsView: View {
    var body: some View {
        WithPerceptionTracking {
            GeometryReader { geometry in WithPerceptionTracking {
                ScrollView {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) { cards }
                        VStack(spacing: 16) { cards }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(20)
                    .frame(minHeight: geometry.size.height)
                }
                .bouncesOnlyWhenNeeded()
 } }
        }
    }

    @ViewBuilder private var cards: some View {
        MacCard()
        XcodeCard()
    }
}

private struct MacCard: View {
    private let engine = MacEngine.shared

    var body: some View {
        WithPerceptionTracking {
            SettingsCard(
                symbol: "apple.terminal",
                title: "macOS",
                status: status,
                isDone: engine.state == .running,
                description: engine.hasCertificate
                    ? "Runs in the background for terminals and builds. It starts by itself when EXCode opens."
                    : "Needs a signing certificate first. Import it in Build & Run."
            ) {
                Button { Task { await engine.start() } } label: {
                    Text(engine.state == .running ? "Running" : "Start macOS").frame(maxWidth: .infinity)
                }
                .buttonStyle(FlatProminentButtonStyle())
                .disabled(engine.state != .stopped || !engine.hasCertificate)
            } secondary: {
                if engine.state == .starting { ProgressView().frame(width: 44, height: 44).padding(6) }
            }
        }
    }

    private var status: String {
        switch engine.state {
        case .stopped: "Not running"
        case .starting: "Starting…"
        case .running: "Running"
        }
    }
}

private struct XcodeCard: View {
    private let engine = MacEngine.shared
    private let installer = XcodeInstaller.shared
    @State private var showsDialog = false

    var body: some View {
        WithPerceptionTracking {
            SettingsCard(
                symbol: "hammer",
                title: "Xcode",
                status: status,
                isDone: !installer.installed.isEmpty,
                description: "Compiles your apps. Download it from Apple or import a .xip file."
            ) {
                Button { presentingDialog { showsDialog = true } } label: {
                    Text(installer.isBusy && !installer.isSignInOnly ? "Show Progress" : installer.installed.isEmpty ? "Get Xcode…" : "Get Another…")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(FlatProminentButtonStyle())
                .disabled(engine.state != .running)
            } secondary: {
                EmptyView()
            }
            .fullScreenCover(isPresented: $showsDialog) { WithPerceptionTracking { DialogContainer { XcodeDialog() } } }
            .task(id: engine.state) { await installer.refresh() }
        }
    }

    private var status: String {
        if let job = installer.job, !installer.isSignInOnly {
            return job.fraction.map { "Installing \(Int($0 * 100))%" } ?? "Installing…"
        }
        return installer.installed.first.map { "Version \($0.version)" } ?? "Not installed"
    }
}
