import Perception
import SwiftUI

/// The count of errors and warnings from the last build.
struct ProblemsButton: View {
    let project: Project
    let showProblems: () -> Void

    var body: some View {
        WithPerceptionTracking {
            let problems = Builder.shared.problems(in: project)
            let errors = problems.count(where: \.isError)
            let warnings = problems.count - errors
            Button(action: showProblems) {
                HStack(spacing: 8) {
                    if errors > 0 {
                        Label("\(errors)", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                    }
                    if warnings > 0 || errors == 0 {
                        Label(warnings == 0 ? "—" : "\(warnings)", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(warnings > 0 ? Color.yellow : .secondary)
                    }
                }
                .frame(minHeight: 44)
            }
            .accessibilityLabel("Problems: \(errors) errors, \(warnings) warnings")
        }
    }
}

/// Errors first, each leading to its line.
struct ProblemsList: View {
    let project: Project
    let open: (Builder.Problem) -> Void
    let fix: (Builder.Problem, Builder.Fix) -> Void

    private var problems: [Builder.Problem] {
        let all = Builder.shared.problems(in: project)
        return all.filter(\.isError) + all.filter { !$0.isError }
    }

    var body: some View {
        WithPerceptionTracking {
            if problems.isEmpty {
                UnavailableView(
                    "No Problems", systemImage: "checkmark.circle",
                    description: Text("Errors and warnings show up here as you type and after a build.")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(problems) { problem in WithPerceptionTracking {
                            HStack(spacing: 8) {
                                Button { open(problem) } label: { row(problem) }
                                    .buttonStyle(.plain)
                                if !problem.fixes.isEmpty {
                                    Menu("Fix") {
                                        ForEach(problem.fixes, id: \.self) { choice in
                                            Button(choice.title) { fix(problem, choice) }
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }
 } }
                    }
                    .padding(12)
                }
            }
        }
    }

    private func row(_ problem: Builder.Problem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: problem.isError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(problem.isError ? Color.red : .yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text(problem.message).font(.subheadline).multilineTextAlignment(.leading)
                if let file = problem.file {
                    Text("\(file.lastPathComponent):\(problem.line)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
        .contentShape(.rect)
    }
}

/// The list as a pop-up over the editor, like the console.
struct ProblemsDialog: View {
    @Environment(\.closeDialog) private var close
    let project: Project
    let open: (Builder.Problem) -> Void
    let fix: (Builder.Problem, Builder.Fix) -> Void

    var body: some View {
        WithPerceptionTracking {
            DialogCard(title: "Problems") {
                ProblemsList(project: project, open: {
                    close()
                    open($0)
                }, fix: {
                    close()
                    fix($0, $1)
                })
            }
        }
    }
}

/// The centred card the editor's pop-ups share.
struct DialogCard<Content: View>: View {
    @Environment(\.closeDialog) private var close
    @Environment(\.horizontalSizeClass) private var sizeClass
    let title: String
    var isLarge = false
    /// Only as tall as what's in it, and narrower.
    var isSmall = false
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(title).dialogTitle().accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { close() }
                        .buttonStyle(FlatProminentButtonStyle())
                        .keyboardShortcut(.cancelAction)
                }
                content.frame(maxWidth: .infinity, maxHeight: isSmall ? nil : .infinity)
            }
            .padding(.horizontal, sizeClass == .compact ? 16 : 28)
            .padding(.vertical, 24)
            .background(Color(.secondarySystemBackground))
            .clipShape(.rect(cornerRadius: 28))
            .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.separatorLine) }
            .frame(maxWidth: isSmall ? 560 : isLarge ? 1040 : 760, maxHeight: isLarge ? 920 : 700)
            .padding(16)
        }
    }
}
