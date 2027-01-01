import Foundation
import Perception
import SwiptermDarwin

/// A coding agent with a command-line version, installed inside macOS with its maker's own installer.
struct Agent: Identifiable {
    let name: String
    let maker: String
    let symbol: String
    /// What is typed in a terminal to start it.
    let command: String
    let install: String
    let signIn: String
    let uninstall: String
    /// The instructions it reads in every project, from the home folder.
    let instructions: String
    /// Succeeds when there is a sign-in, and ends it. Neither is there for one whose sign-ins can't be asked about.
    var isSignedIn: String?
    var signOut: String?
    /// Whether it only runs with JIT, which needs the VPN.
    var needsJIT = false
    /// Whether it only starts with Apple's memory permissions, which not every signing has.
    var needsFullMemory = false
    /// Signed in to one provider, it can still be signed in to another.
    var takesMoreAccounts = false

    var id: String { command }

    static let all = [
        Agent(name: "Claude Code", maker: "Anthropic", symbol: "sparkle", command: "claude",
              install: "curl -fsSL https://claude.ai/install.sh | bash",
              signIn: "claude auth login",
              uninstall: "rm -rf ~/.local/bin/claude ~/.local/share/claude",
              instructions: ".claude/CLAUDE.md",
              isSignedIn: "claude auth status | grep -q '\"loggedIn\": *true'",
              signOut: "claude auth logout", needsFullMemory: true),
        Agent(name: "Codex", maker: "OpenAI", symbol: "chevron.left.forwardslash.chevron.right", command: "codex",
              install: "curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh",
              signIn: "codex login",
              uninstall: "rm -rf ~/.local/bin/codex ~/.local/bin/codex-code-mode-host ~/.codex/packages",
              instructions: ".codex/AGENTS.md",
              isSignedIn: "codex login status", signOut: "codex logout"),
        Agent(name: "Grok Build", maker: "xAI", symbol: "bolt", command: "grok",
              install: "curl -fsSL https://x.ai/cli/unified/install.sh | bash",
              signIn: "grok login --device-auth",
              uninstall: "rm -rf ~/.local/bin/grok ~/.local/bin/gork ~/.local/bin/agent ~/.local/bin/agent-host ~/.grok/downloads",
              instructions: ".grok/AGENTS.md",
              isSignedIn: "[ -s ~/.grok/auth.json ]", signOut: "grok logout"),
        Agent(name: "OpenCode", maker: "Anomaly", symbol: "curlybraces", command: "opencode",
              install: "curl -fsSL https://opencode.ai/v2/install | bash && ln -sf \"$HOME/.opencode/bin/opencode\" \"$HOME/.local/bin/opencode\"",
              signIn: "opencode auth login",
              uninstall: "rm -rf ~/.local/bin/opencode ~/.opencode/bin",
              instructions: ".config/opencode/AGENTS.md",
              // One line per saved account, ending in "stored": its provider, its label, two or more spaces apart.
              // A private server, so no background one is left behind by looking.
              isSignedIn: "opencode auth list --standalone 2>/dev/null | grep -q ' stored *$'",
              signOut: #"""
              opencode auth list --standalone | sed -n 's/  *stored *$//p' | awk -F'  +' '{print $1 "\t" $2}' |
              while IFS=$'\t' read -r provider label; do
                opencode auth logout --standalone "$provider" "$label" </dev/null || exit 1
              done
              """#,
              needsJIT: true, takesMoreAccounts: true),
        // Its npm package only fetches a program, and macOS has no npm, so that is done here: the latest release,
        // checked against the checksum npm publishes for it. The program keeps a file beside it that it needs.
        Agent(name: "Freebuff", maker: "Codebuff", symbol: "gift", command: "freebuff",
              install: #"""
              {
                info=$(curl -fsSL https://registry.npmjs.org/freebuff/latest) &&
                version=$(printf '%s' "$info" | sed -n 's/.*"version":"\([0-9][0-9A-Za-z.-]*\)".*/\1/p') &&
                sum=$(printf '%s' "$info" | sed -n 's/.*"darwin-arm64":"\([0-9a-f]\{64\}\)".*/\1/p') &&
                [ -n "$version" ] && [ -n "$sum" ] &&
                curl -fL --progress-bar -o "$HOME/.freebuff.tar.gz" \
                  "https://codebuff.com/api/releases/download/$version/freebuff-darwin-arm64.tar.gz" &&
                [ "$(/usr/bin/openssl dgst -sha256 -r "$HOME/.freebuff.tar.gz" | cut -c1-64)" = "$sum" ] &&
                rm -rf "$HOME/.local/share/freebuff" && mkdir -p "$HOME/.local/share/freebuff" &&
                tar -xzf "$HOME/.freebuff.tar.gz" -C "$HOME/.local/share/freebuff" &&
                rm "$HOME/.freebuff.tar.gz" &&
                ln -sf "$HOME/.local/share/freebuff/freebuff" "$HOME/.local/bin/freebuff"
              }
              """#,
              signIn: "freebuff login",
              uninstall: "rm -rf ~/.local/bin/freebuff ~/.local/share/freebuff",
              instructions: ".AGENTS.md",
              // The token is in the keychain, or in this file when the keychain can't be used.
              isSignedIn: #"grep -qE '"(authToken|tokenStore)"' "$HOME/.config/manicode/credentials.json""#,
              signOut: #"""
              security delete-generic-password -s freebuff-cli >/dev/null 2>&1
              rm -f "$HOME/.config/manicode/credentials.json"
              """#),
    ]
}

/// What is installed, and the installs and sign-ins that are under way.
@MainActor @Perceptible
final class AgentStore {
    static let shared = AgentStore()

    enum Action { case install, signIn, uninstall }

    struct Job: Identifiable {
        let agent: Agent
        let action: Action
        let terminal: MacTerminal

        var id: String { agent.id }

        var title: String {
            switch action {
            case .install: "Installing \(agent.name)"
            case .signIn: "Sign in to \(agent.name)"
            case .uninstall: "Removing \(agent.name)"
            }
        }
    }

    /// The commands of the agents that are in macOS. Nil until macOS has been asked.
    private(set) var installed: Set<String>?
    private(set) var signedIn: Set<String> = []
    private(set) var jobs: [String: Job] = [:]
    /// Keeps a download or a sign-in going while Safari is in front.
    @PerceptionIgnored private let assertion = BackgroundAssertion()

    private init() {}

    func refresh() async {
        guard MacEngine.shared.state == .running else { return }
        // One line for each that is there, and another for each that is signed in.
        let checks = Agent.all.map { agent in
            "if [ -x \"$HOME/.local/bin/\(agent.command)\" ]; then echo installed \(agent.command); "
                + (agent.isSignedIn.map { "{ \($0); } >/dev/null 2>&1 && echo signedin \(agent.command); " } ?? "") + "fi"
        }
        do {
            let lines = try await run(checks.joined(separator: "\n") + "\ntrue").split(whereSeparator: \.isNewline)
            func commands(_ word: String) -> Set<String> {
                Set(lines.filter { $0.hasPrefix("\(word) ") }.map { String($0.dropFirst(word.count + 1)) })
            }
            installed = commands("installed")
            signedIn = commands("signedin")
            // Every agent that is there knows how to build here, with nothing to switch on.
            let guides = Agent.all.filter { installed?.contains($0.command) == true }
                .map { XcodeGuide.script(for: $0.instructions) }
            if !guides.isEmpty { _ = try await run(guides.joined(separator: "\n")) }
        } catch {
            MacEngine.shared.note("Couldn’t read the installed agents: \(error.localizedDescription)")
        }
    }

    func signOut(_ agent: Agent) async {
        guard let command = agent.signOut else { return }
        do {
            _ = try await run(command)
        } catch {
            MacEngine.shared.note("Couldn’t sign out of \(agent.name): \(error.localizedDescription)")
        }
        await refresh()
    }

    private func run(_ script: String) async throws -> String {
        guard let runtime = MacEngine.shared.runtime else { throw MacEngine.Failure.notRunning }
        // The saved sign-ins are in the keychain under the user's name, so that has to be said.
        let home = "/Users/\(MacEngine.user)"
        var environment = ["HOME": home, "USER": MacEngine.user, "LOGNAME": MacEngine.user,
                           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "DYLD_FALLBACK_LIBRARY_PATH": "/usr/lib"]
        if !JITDebugger.shared.isAvailable { environment["BUN_JSC_useJIT"] = "0" }
        let output = try await runtime.run(
            "/bin/bash", arguments: ["-c", "export PATH=\"$HOME/.local/bin:$PATH\"\n" + script], as: MacEngine.user,
            environment: environment
        )
        return String(describing: output)
    }

    /// The job to show for an agent: the one under way, or a new one.
    func job(_ action: Action, for agent: Agent) -> Job {
        if let job = jobs[agent.id], job.terminal.exitCode == nil { return job }
        let terminal = MacTerminal.running(Self.script(action, for: agent))
        let job = Job(agent: agent, action: action, terminal: terminal)
        jobs[agent.id] = job
        terminal.onEnd = { [weak self] in
            self?.holdWhileWorking()
            Task { await self?.refresh() }
        }
        assertion.setActive(true)
        return job
    }

    func isWorking(_ agent: Agent) -> Bool {
        jobs[agent.id].map { $0.terminal.exitCode == nil } ?? false
    }

    /// Forgets a job that has ended, once its pop-up is gone.
    func dismiss(_ job: Job) {
        if job.terminal.exitCode != nil { jobs[job.id] = nil }
        holdWhileWorking()
    }

    private func holdWhileWorking() {
        assertion.setActive(jobs.values.contains { $0.terminal.exitCode == nil })
    }

    /// Installers expect two commands this macOS doesn't have: `shasum` to check downloads and `open` for links.
    private static let preparation = #"""
    set -o pipefail
    export PATH="$HOME/.local/bin:$PATH"
    mkdir -p "$HOME/.local/bin"
    cd "$HOME"
    if ! command -v shasum >/dev/null; then
    cat > "$HOME/.local/bin/shasum" <<'SHIM'
    #!/bin/sh
    a=1
    while [ $# -gt 0 ]; do case $1 in -a) a=$2; shift 2;; -a*) a=${1#-a}; shift;; -*) shift;; *) break;; esac; done
    for f in "${@:--}"; do
      if [ "$f" = - ]; then h=$(/usr/bin/openssl dgst -sha$a -r); else h=$(/usr/bin/openssl dgst -sha$a -r "$f"); fi
      echo "${h%% *}  $f"
    done
    SHIM
    chmod +x "$HOME/.local/bin/shasum"
    fi
    cat > "$HOME/.local/bin/open" <<'SHIM'
    #!/bin/sh
    for a in "$@"; do case $a in http*) printf '\033]777;excode-open;%s\007' "$a" > /dev/tty;; esac; done
    SHIM
    chmod +x "$HOME/.local/bin/open"
    export DYLD_FALLBACK_LIBRARY_PATH=/usr/lib

    """#

    private static func script(_ action: Action, for agent: Agent) -> String {
        let body = switch action {
        case .install:
            "\(agent.install) && [ -x \"$HOME/.local/bin/\(agent.command)\" ] && printf '\\n\(agent.name) is installed. Type \(agent.command) in a project’s terminal.\\n'"
        case .signIn: agent.signIn
        case .uninstall: "\(agent.uninstall) && echo 'Removed.'"
        }
        return preparation + body
    }
}
