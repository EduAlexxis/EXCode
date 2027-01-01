import Perception
import SwiftUI

/// A terminal over the whole screen, in the home folder, belonging to no project. Unlike a project's terminal it ends
/// when it is closed, so nothing is left running behind the projects.
struct TerminalScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var terminal = MacTerminal.scratch()
    @State private var asksToClose = false

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 6) {
                HStack {
                    Text("Terminal")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Close") {
                        // Only a shell that is still going has something to lose.
                        if terminal.phase == .running { asksToClose = true } else { dismiss() }
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .confirmationDialog("Close Terminal?", isPresented: $asksToClose, titleVisibility: .visible) {
                        Button("Close Terminal", role: .destructive) { dismiss() }
                    } message: {
                        Text("Anything still running in it stops.")
                    }
                }
                .frame(minHeight: 44)
                .padding(.horizontal, 14)
                MacTerminalView(terminal: terminal)
                    .background(Color(.systemBackground))
                    .clipShape(cornerPanel())
                    .overlay { cornerPanel().stroke(.separatorLine, lineWidth: 1) }
            }
            .padding(6)
            .background(Color(.systemBackground).ignoresSafeArea())
            .onDisappear { terminal.end() }
        }
    }
}
