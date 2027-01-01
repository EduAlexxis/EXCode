import Perception
import SwiftUI

/// Under the code while debugging: the step buttons and, once stopped, the call stack beside the variables.
struct DebugPanel: View {
    var isCompact = false
    private var debugger: Debugger { Debugger.shared }
    @State private var section = Section.variables
    /// The runs of iOS's frames that are opened up, by their first one.
    @State private var opened: Set<Int> = []

    private enum Section: String, CaseIterable {
        case variables = "Variables", stack = "Call Stack"
    }

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                Divider()
                bar
                if debugger.state == .paused {
                    Divider()
                    if isCompact {
                        IconTabs(items: Section.allCases.map {
                            ($0, $0.rawValue, $0 == .variables ? "curlybraces" : "square.stack.3d.up")
                        }, selection: $section)
                        .padding(8)
                        if section == .variables { variables } else { stack }
                    } else {
                        HStack(spacing: 0) {
                            column("Call Stack") { stack }
                                .horizontalShare(0.3)
                            Divider()
                            column("Variables") { variables }
                        }
                    }
                }
            }
            .frame(height: debugger.state == .paused ? (isCompact ? 300 : 270) : nil)
            .background(Color(.secondarySystemBackground))
        }
    }

    // MARK: Controls

    private var bar: some View {
        HStack(spacing: 2) {
            let isPaused = debugger.state == .paused
            if isPaused {
                button("Continue", "play.fill", key: "y") { debugger.resume() }
            } else {
                button("Pause", "pause.fill", key: "y") { debugger.pause() }
                    .disabled(debugger.state != .running)
            }
            SwiftUI.Group {
                button("Step Over", "arrow.right.to.line", key: "o") { debugger.stepOver() }
                button("Step Into", "arrow.down.to.line", key: "i") { debugger.stepInto() }
                button("Step Out", "arrow.up.to.line", key: "u") { debugger.stepOut() }
            }
            .disabled(!isPaused)
            Divider().frame(height: 22).padding(.horizontal, 8)
            status
            Spacer(minLength: 8)
            if !debugger.breakpoints.isEmpty {
                Menu {
                    Button("Remove All Breakpoints", systemImage: "trash", role: .destructive) { debugger.removeAllBreakpoints() }
                } label: {
                    icon("ellipsis")
                }
                .accessibilityLabel("Breakpoints")
            }
            Button(role: .destructive) {
                if debugger.isActive { Task { await debugger.stop() } } else { Builder.shared.stop() }
            } label: { icon("stop.fill").foregroundStyle(.red) }
                .hoverEffect()
                .accessibilityLabel("Stop Debugging")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .frame(minHeight: 46)
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.body).frame(width: 42, height: 42).contentShape(.rect)
    }

    private func button(_ title: String, _ symbol: String, key: KeyEquivalent, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(symbol) }
            .hoverEffect()
            .keyboardShortcut(key, modifiers: [.command, .control])
            .accessibilityLabel(title)
    }

    @ViewBuilder private var status: some View {
        switch debugger.state {
        case .starting(let step):
            ProgressView().controlSize(.small).padding(.trailing, 8)
            Text(step).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        case .running:
            Circle().fill(.green).frame(width: 8, height: 8).padding(.trailing, 8)
            Text("Running \(debugger.appName)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        case .paused:
            Circle().fill(.yellow).frame(width: 8, height: 8).padding(.trailing, 8)
            Text(debugger.failure ?? Self.words(for: debugger.reason))
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .textSelection(.enabled)
        case .idle:
            ProgressView().controlSize(.small).padding(.trailing, 8)
            Text(Builder.shared.status ?? "Building").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    /// LLDB's reason for stopping, in everyday words. A crash's own description is left as it is.
    private static func words(for reason: String) -> String {
        if reason.hasPrefix("breakpoint") { return "Paused at a breakpoint" }
        if reason.hasPrefix("step") || reason.hasPrefix("instruction step") { return "Paused after a step" }
        if reason == "signal SIGSTOP" || reason == "pause" { return "Paused" }
        return reason.prefix(1).uppercased() + reason.dropFirst()
    }

    // MARK: Columns

    private func column(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if title == "Call Stack", debugger.threads.count > 1 {
                    Menu {
                        ForEach(debugger.threads) { thread in
                            Button(thread.name) { Task { await debugger.select(thread: thread.id) } }
                        }
                    } label: {
                        Text("Thread \((debugger.threads.firstIndex { $0.id == debugger.threadID } ?? 0) + 1)")
                            .font(.caption.weight(.semibold))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// A frame of one's own, or a run of frames in iOS, whose functions have no names here.
    private enum StackRow: Identifiable {
        case frame(Debugger.Frame)
        case system([Debugger.Frame])

        var id: Int {
            switch self {
            case .frame(let frame): frame.id
            case .system(let frames): -frames[0].id - 1
            }
        }
    }

    private var rows: [StackRow] {
        var rows: [StackRow] = []
        var run: [Debugger.Frame] = []
        func close() {
            if run.isEmpty { return }
            rows.append(.system(run))
            if opened.contains(run[0].id) { rows += run.map { .frame($0) } }
            run = []
        }
        for frame in debugger.frames {
            if frame.file == nil && frame.name.hasPrefix("0x") {
                run.append(frame)
            } else {
                close()
                rows.append(.frame(frame))
            }
        }
        close()
        return rows
    }

    private var stack: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(rows) { row in WithPerceptionTracking {
                    switch row {
                    case .frame(let frame):
                        stackButton(
                            title: frame.name,
                            detail: frame.file.map { "\($0.lastPathComponent):\(frame.line)" } ?? "No source",
                            symbol: frame.file == nil ? "gearshape" : "swift",
                            isOwn: frame.file != nil, isSelected: frame.id == debugger.frameID
                        ) { Task { await debugger.select(frame: frame) } }
                    case .system(let frames):
                        stackButton(
                            title: frames.count == 1 ? "1 frame in iOS" : "\(frames.count) frames in iOS", detail: nil,
                            symbol: opened.contains(frames[0].id) ? "chevron.down" : "chevron.right",
                            isOwn: false, isSelected: false
                        ) { opened.formSymmetricDifference([frames[0].id]) }
                    }
 } }
            }
            .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stackButton(
        title: String, detail: String?, symbol: String, isOwn: Bool, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(isOwn ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.footnote).lineLimit(1)
                    if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(isOwn ? .primary : .secondary)
            .padding(.horizontal, 8)
            .frame(minHeight: 34)
            .background(isSelected ? AnyShapeStyle(.tint.opacity(0.22)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var variables: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(debugger.variables) { variable in WithPerceptionTracking {
                    Button { Task { await debugger.toggle(variable) } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: debugger.expanded.contains(variable.id) ? "chevron.down" : "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .opacity(variable.reference > 0 ? 1 : 0)
                                .frame(width: 12)
                            Text(variable.name).font(.footnote.monospaced().weight(.semibold))
                            Text(variable.value.isEmpty ? variable.type : variable.value)
                                .font(.footnote.monospaced())
                                .lineLimit(2)
                            Spacer(minLength: 8)
                            if !variable.value.isEmpty {
                                Text(variable.type).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                            }
                        }
                        .padding(.leading, 8 + CGFloat(variable.depth) * 18)
                        .padding(.trailing, 12)
                        .frame(minHeight: 30)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Copy Value", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = "\(variable.name) = \(variable.value)"
                        }
                    }
 } }
                if debugger.variables.isEmpty {
                    Text("No variables here.").font(.footnote).foregroundStyle(.secondary).padding(12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
