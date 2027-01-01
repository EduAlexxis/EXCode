import Perception
import SwiftUI

/// The AI coding agents that can be installed in macOS and used from a project's terminal.
struct AgentsSettingsView: View {
    private let engine = MacEngine.shared
    private let store = AgentStore.shared
    @State private var job: AgentStore.Job?
    @State private var removing: Agent?
    @State private var leaving: Agent?
    @State private var hasJIT = JITDebugger.shared.isAvailable
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        WithPerceptionTracking {
            Group {
                if UIDevice.current.isActualPad { cards } else { rows }
            }
            // The VPN is turned on elsewhere, so it is looked at again on coming back.
            .onUpdate(of: scenePhase) { hasJIT = JITDebugger.shared.isAvailable }
            .task(id: engine.state) {
                if engine.state == .stopped { await engine.startIfSetUp() }
                await store.refresh()
            }
            .fullScreenCover(item: $job, onDismiss: { Task { await store.refresh() } }) { job in WithPerceptionTracking {
                DialogContainer { AgentDialog(job: job) }
 } }
            .confirmationDialog(
                "Sign out of \(leaving?.name ?? "")?", isPresented: Binding { leaving != nil } set: { if !$0 { leaving = nil } },
                titleVisibility: .visible, presenting: leaving
            ) { agent in
                Button("Sign Out", role: .destructive) { Task { await store.signOut(agent) } }
            }
            .confirmationDialog(
                "Remove \(removing?.name ?? "")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } },
                titleVisibility: .visible, presenting: removing
            ) { agent in
                Button("Remove", role: .destructive) { show(.uninstall, agent) }
            } message: { _ in
                Text("Your sign-in and its settings are kept.")
            }
        }
    }

    private var cards: some View {
        GeometryReader { geometry in WithPerceptionTracking {
            ScrollView {
                VStack(spacing: 16) {
                    if engine.state != .running { engineNotice }
                    // Two by two where there's room, otherwise one above the other.
                    ViewThatFits(in: .horizontal) {
                        VStack(spacing: 16) {
                            ForEach(Array(stride(from: 0, to: Agent.all.count, by: 2)), id: \.self) { first in WithPerceptionTracking {
                                HStack(spacing: 16) {
                                    ForEach(Agent.all[first..<min(first + 2, Agent.all.count)]) { item in WithPerceptionTracking { card(item) } }
                                }
 } }
                        }
                        VStack(spacing: 16) { ForEach(Agent.all) { item in WithPerceptionTracking { card(item) } } }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .frame(minHeight: geometry.size.height)
            }
            .bouncesOnlyWhenNeeded()
 } }
    }

    private var rows: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if engine.state != .running { engineNotice }
                VStack(spacing: 0) {
                    ForEach(Agent.all) { agent in WithPerceptionTracking {
                        if agent.id != Agent.all.first?.id { Divider().padding(.leading, 48) }
                        row(agent)
 } }
                }
                .padding(.horizontal, 12)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
                Text("Type an agent’s command in a project’s terminal. OpenCode also runs DeepSeek and other models.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .padding(16)
        }
    }

    private var engineNotice: some View {
        Label(
            !engine.hasCertificate ? "Import your certificate under Build & Run to start macOS."
                : engine.state == .starting ? "Starting macOS…" : "macOS isn’t running.",
            systemImage: "apple.terminal"
        )
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func show(_ action: AgentStore.Action, _ agent: Agent) {
        let next = store.job(action, for: agent)
        presentingDialog { job = next }
    }

    /// Where an agent stands, as a card and a row both show it.
    private struct Standing {
        let isInstalled, isWorking, isSignedIn: Bool
        /// Why it can't run here, if it can't: in a word or two, and in full.
        let block: (short: String, long: String)?

        var isBlocked: Bool { block != nil }

        var text: String {
            isWorking ? "Working…" : block?.short ?? (isSignedIn ? "Signed in"
                : isInstalled ? "Installed" : "Not installed")
        }

        var isDone: Bool { isInstalled && !isBlocked && !isWorking }
    }

    private func standing(of agent: Agent) -> Standing {
        Standing(
            isInstalled: store.installed?.contains(agent.command) == true, isWorking: store.isWorking(agent),
            isSignedIn: store.signedIn.contains(agent.command), block: block(of: agent)
        )
    }

    private func block(of agent: Agent) -> (short: String, long: String)? {
        if agent.needsFullMemory && !AppEntitlements.hasFullMemory {
            return ("Needs full memory",
                    "\(agent.name) can’t run with standard memory: this install was signed without Apple’s memory permissions.")
        }
        if agent.needsJIT && !hasJIT {
            return ("Needs JIT", "Connect LocalDevVPN to turn on JIT, which \(agent.name) needs.")
        }
        return nil
    }

    private var canInstall: Bool { engine.state == .running && store.installed != nil }

    private func row(_ agent: Agent) -> some View {
        WithPerceptionTracking {
            let standing = standing(of: agent)
            return HStack(spacing: 12) {
                Image(systemName: agent.symbol)
                    .font(.system(size: 17))
                    .frame(width: 36, height: 36)
                    .background(.secondaryFill, in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.name)
                    HStack(spacing: 4) {
                        Text(standing.text)
                            .foregroundStyle(standing.isBlocked ? Color.orange : standing.isDone ? .green : .secondary)
                        Text("· \(agent.command)").foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                if standing.isWorking, let current = store.jobs[agent.id] {
                    Button { presentingDialog { job = current } } label: { ProgressView() }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Show Progress")
                } else if !standing.isInstalled {
                    Button("Install") { show(.install, agent) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canInstall || standing.isBlocked)
                } else if !standing.isSignedIn {
                    Button("Sign In") { show(.signIn, agent) }
                        .buttonStyle(.bordered)
                        .disabled(!canInstall || standing.isBlocked)
                }
                if standing.isInstalled, !standing.isWorking {
                    more(agent, standing)
                }
            }
            .frame(minHeight: 60)
        }
    }

    private func more(_ agent: Agent, _ standing: Standing) -> some View {
        Menu {
            Button("Update", systemImage: "arrow.down.circle") { show(.install, agent) }.disabled(standing.isBlocked)
            if standing.isSignedIn, agent.takesMoreAccounts {
                Button("Add Account…", systemImage: "person.badge.plus") { show(.signIn, agent) }
                    .disabled(standing.isBlocked)
            }
            // In a row there is no room for a button of its own.
            if standing.isSignedIn, !UIDevice.current.isActualPad {
                Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right") { leaving = agent }
            }
            Button("Remove", systemImage: "trash", role: .destructive) { removing = agent }
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: UIDevice.current.isActualPad ? 44 : 32, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel("More for \(agent.name)")
    }

    private func card(_ agent: Agent) -> some View {
        WithPerceptionTracking {
            let standing = standing(of: agent)
            return SettingsCard(
                symbol: agent.symbol,
                title: agent.name,
                status: standing.text,
                isDone: standing.isDone,
                description: standing.block?.long ?? description(of: agent)
            ) {
                if standing.isWorking, let current = store.jobs[agent.id] {
                    Button { presentingDialog { job = current } } label: {
                        Text("Show Progress").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FlatProminentButtonStyle())
                } else if standing.isSignedIn {
                    Button(role: .destructive) { leaving = agent } label: { Text("Sign Out").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                } else {
                    Button { show(standing.isInstalled ? .signIn : .install, agent) } label: {
                        Text(standing.isInstalled ? "Sign In…" : "Install").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FlatProminentButtonStyle())
                    .disabled(!canInstall || standing.isBlocked)
                }
            } secondary: {
                if standing.isInstalled, !standing.isWorking {
                    more(agent, standing).padding(6)
                }
            }
        }
    }

    private func description(of agent: Agent) -> String {
        let use = "Type \(agent.command) in a project’s terminal."
        // DeepSeek has no terminal app of its own.
        return agent.command == "opencode"
            ? "By \(agent.maker). Also runs DeepSeek and other models. \(use)"
            : "By \(agent.maker). \(use)"
    }
}

/// The terminal where an install or a sign-in happens, as a card over Settings.
private struct AgentDialog: View {
    let job: AgentStore.Job
    @Environment(\.closeDialog) private var close
    private var isPhone: Bool { !UIDevice.current.isActualPad }

    var body: some View {
        WithPerceptionTracking {
            VStack(alignment: .leading, spacing: isPhone ? 6 : 12) {
                Text(job.title)
                    .font(isPhone ? .headline : .title.bold())
                    .accessibilityAddTraits(.isHeader)
                MacTerminalView(terminal: job.terminal).clipShape(.rect(cornerRadius: 14))
                Divider()
                HStack(spacing: 10) {
                    status
                    Spacer(minLength: 8)
                    Button(job.terminal.exitCode == nil ? "Hide" : "Done") {
                        AgentStore.shared.dismiss(job)
                        close()
                    }
                    .buttonStyle(FlatProminentButtonStyle())
                }
                .frame(minHeight: isPhone ? 36 : 48)
            }
            .padding(.horizontal, isPhone ? 10 : 24)
            .padding(.top, isPhone ? 8 : 22)
            .padding(.bottom, isPhone ? 6 : 18)
            .background(Color(.secondarySystemBackground))
            .clipShape(.rect(cornerRadius: 28))
            .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.separatorLine) }
            .frame(maxWidth: 820, maxHeight: 640)
            .padding(isPhone ? 10 : 16)
        }
    }

    @ViewBuilder private var status: some View {
        switch job.terminal.exitCode {
        case nil:
            ProgressView().controlSize(.small)
            Text(job.action == .signIn ? "Follow the steps above" : "Working…").font(.subheadline).foregroundStyle(.secondary)
        case 0:
            Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        default:
            Label("It didn’t finish. The reason is above.", systemImage: "xmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.red)
        }
    }
}
