import Perception
import SwiftUI

/// The names the console's settings are kept under.
enum ConsoleSettings {
    static let showsWhenBuilding = "showsConsoleWhenBuilding"
    static let isVerbose = "verboseConsole"
}

enum ConsoleTab: String, CaseIterable {
    case terminal = "Terminal"
    case build = "Build"
}

private struct ConsoleTabPicker: View {
    @Binding var tab: ConsoleTab

    var body: some View {
        WithPerceptionTracking {
            if UIDevice.current.isActualPad {
                Picker("Show", selection: $tab) {
                    ForEach(ConsoleTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            } else {
                tabs
            }
        }
    }

    /// On the phone they look like the editor's file tabs.
    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(ConsoleTab.allCases, id: \.self) { item in WithPerceptionTracking {
                let isActive = item == tab
                Button { tab = item } label: {
                    Label(item.rawValue, systemImage: item == .terminal ? "apple.terminal" : "hammer")
                        .font(.subheadline.weight(isActive ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(isActive ? .primary : .secondary)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(isActive ? Color.accentColor : .clear).frame(height: 2)
                }
                .hoverEffect()
                .accessibilityAddTraits(isActive ? .isSelected : [])
 } }
        }
    }
}

/// The Console tab of the narrow layout: the terminal, or the build's output with its actions under it.
struct ConsoleView: View {
    let folder: URL
    @Binding var tab: ConsoleTab

    @State private var isKeyboardUp = false

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: isKeyboardUp ? 4 : 12) {
                if !isKeyboardUp { ConsoleTabPicker(tab: $tab) }
                if tab == .terminal {
                    MacTerminalView(folder: folder)
                } else {
                    ConsoleStatus()
                    ConsoleOutput()
                    HStack(spacing: 20) {
                        CopyLogButton()
                        Spacer()
                        StartMacButton()
                    }
                }
            }
            .padding(isKeyboardUp ? 4 : 12)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                isKeyboardUp = !UIDevice.current.isActualPad
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                isKeyboardUp = false
            }
        }
    }
}

/// The same centred card as the other pop-ups, over the editor.
struct ConsoleDialog: View {
    let folder: URL
    @Binding var tab: ConsoleTab
    @Environment(\.closeDialog) private var close
    private let builder = Builder.shared

    var body: some View {
        WithPerceptionTracking {
            if UIDevice.current.isActualPad { card } else { fullScreen }
        }
    }

    /// The phone has no room for a card: the keyboard takes half the screen, and the terminal gets the rest.
    private var fullScreen: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                ConsoleTabPicker(tab: $tab).fixedSize()
                Spacer(minLength: 0)
                if tab == .build {
                    // Gives up its icon, then its words, where the row has no room.
                    ViewThatFits(in: .horizontal) {
                        CopyLogButton().fixedSize()
                        CopyLogButton().labelStyle(.titleOnly).fixedSize()
                        CopyLogButton().labelStyle(.iconOnly)
                    }
                    .buttonStyle(ConsolePill())
                }
                StartMacButton().buttonStyle(ConsolePill())
                if builder.isBuilding {
                    Button { builder.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(ConsolePill(kind: .stop))
                        .keyboardShortcut(".")
                }
                Button(builder.isBuilding ? "Hide" : "Done") { close() }
                    .buttonStyle(ConsolePill(kind: .main))
                    .keyboardShortcut(tab == .build ? .cancelAction : nil)
            }
            .frame(height: 44)
            // Clear of the frame's rounded corners, where the editor's own buttons are.
            .padding(.horizontal, 14)
            // A panel like the editor's, its corners following the screen's.
            VStack(spacing: 4) {
                if tab == .terminal {
                    MacTerminalView(folder: folder)
                } else {
                    ConsoleStatus().padding([.horizontal, .top], 14)
                    ConsoleOutput()
                }
            }
            .background(Color(.systemBackground))
            .clipShape(panel)
            .overlay { panel.stroke(.separatorLine, lineWidth: 1) }
        }
        .padding(6)
        .ignoresSafeArea(.container, edges: .bottom)
        .background(Color(.systemBackground).ignoresSafeArea())
        .statusBarHidden()
    }

    private var panel: AnyShape {
        cornerPanel()
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Text("Console")
                    .dialogTitle()
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                ConsoleTabPicker(tab: $tab).frame(maxWidth: 260)
            }
            if tab == .terminal {
                MacTerminalView(folder: folder).clipShape(.rect(cornerRadius: 14))
            } else {
                ConsoleStatus()
                ConsoleOutput()
            }
            VStack(spacing: 16) {
                Divider()
                HStack(spacing: 24) {
                    if tab == .build { CopyLogButton() }
                    Spacer()
                    StartMacButton()
                    if builder.isBuilding {
                        Button("Stop", role: .destructive) { builder.stop() }
                            .frame(minHeight: 44)
                            .keyboardShortcut(".")
                    }
                    Button(builder.isBuilding ? "Hide" : "Done") { close() }
                        .buttonStyle(FlatProminentButtonStyle())
                        // Escape belongs to the shell while the terminal is up.
                        .keyboardShortcut(tab == .build ? .cancelAction : nil)
                }
                .frame(minHeight: 48)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 24)
        .padding(.bottom, 20)
        .background(Color(.secondarySystemBackground))
        .clipShape(.rect(cornerRadius: 28))
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.separatorLine) }
        .frame(maxWidth: UIDevice.current.isActualPad ? 1040 : 760, maxHeight: UIDevice.current.isActualPad ? 920 : 700)
        .padding(16)
    }
}

/// The buttons over the phone's full-screen console: one shape, told apart by color.
private struct ConsolePill: ButtonStyle {
    enum Kind { case plain, stop, main }
    var kind = Kind.plain
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(kind == .main ? AnyShapeStyle(.white) : kind == .stop ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            .padding(.horizontal, 14)
            .frame(minWidth: 68, minHeight: 34)
            .background(fill, in: .capsule)
            // As tall to the finger as any button.
            .frame(minHeight: 44)
            .contentShape(.rect)
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
            .hoverEffect()
    }

    private var fill: AnyShapeStyle {
        switch kind {
        case .plain: AnyShapeStyle(.secondaryFill)
        case .stop: AnyShapeStyle(Color.red.opacity(0.18))
        case .main: AnyShapeStyle(.tint)
        }
    }
}

/// What is happening, or how the last command ended.
private struct ConsoleStatus: View {
    private let builder = Builder.shared
    private let engine = MacEngine.shared

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 8) {
                if builder.isBuilding || engine.state == .starting {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol).foregroundStyle(color)
                }
                Text(text).lineLimit(2)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var text: String {
        if let status = builder.status { return status }
        return switch engine.state {
        case .stopped: "macOS isn’t running"
        case .starting: "Starting macOS…"
        case .running: "macOS is running"
        }
    }

    private var symbol: String {
        switch builder.status {
        case "Failed": "xmark.circle.fill"
        case "Stopped": "stop.circle.fill"
        case nil: engine.state == .running ? "checkmark.circle.fill" : "circle"
        default: "checkmark.circle.fill"
        }
    }

    private var color: Color {
        switch builder.status {
        case "Failed": .red
        case "Stopped": .secondary
        case nil: engine.state == .running ? .green : .secondary
        default: .green
        }
    }
}

/// The last build's output, or how macOS started when nothing has been built.
private struct ConsoleOutput: View {
    @AppStorage(ConsoleSettings.isVerbose) private var isVerbose = true

    private var lines: [String] {
        let builder = Builder.shared
        if !builder.output.isEmpty { return isVerbose ? builder.output : builder.plainOutput }
        let log = MacEngine.shared.log
        // Leaves out the command macOS is tried with and the kernel's version.
        return isVerbose ? log : log.filter { !$0.hasPrefix("$ ") && !$0.hasPrefix("Darwin ") }
    }

    var body: some View {
        WithPerceptionTracking {
            ScrollView {
                Text(lines.isEmpty ? "Nothing to show yet." : lines.joined(separator: "\n"))
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(lines.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            // A build's output keeps its end in view.
            .startsScrolled(to: Builder.shared.output.isEmpty ? .top : .bottom)
            .background(Color(.systemBackground), in: .rect(cornerRadius: 14))
        }
    }
}

private struct CopyLogButton: View {
    @State private var didCopy = false

    var body: some View {
        WithPerceptionTracking {
            Button {
                UIPasteboard.general.string = Builder.shared.fullLog
                didCopy = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    didCopy = false
                }
            } label: {
                Label(didCopy ? "Copied" : "Copy All", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                    // The phone's pill is its own height.
                    .frame(minHeight: UIDevice.current.isActualPad ? 44 : nil)
            }
            .disabled(Builder.shared.output.isEmpty && MacEngine.shared.log.isEmpty)
        }
    }
}

/// Only there when macOS needs starting by hand.
private struct StartMacButton: View {
    private let engine = MacEngine.shared
    @State private var showsCertificate = false

    var body: some View {
        WithPerceptionTracking {
            Group {
                if !engine.hasCertificate {
                    Button("Add Certificate…") { presentingDialog { showsCertificate = true } }
                } else if engine.state == .stopped {
                    Button("Start macOS") { Task { await engine.start() } }
                }
            }
            .frame(minHeight: 44)
            .fullScreenCover(isPresented: $showsCertificate) { WithPerceptionTracking {
                DialogContainer { CertificateDialog() }
 } }
        }
    }
}
