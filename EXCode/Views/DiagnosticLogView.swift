import SwiftUI

/// The diagnostic log, to read or send when something goes wrong.
struct DiagnosticLogView: View {
    @State private var text = ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Nothing yet." : text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Diagnostic Log")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(copied ? "Copied" : "Copy All", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = text
                    copied = true
                }
                ShareLink(item: AppLog.url)
            }
        }
        .onAppear {
            // The newest part; a Text holding all of it is slow to lay out.
            text = String(AppLog.text().suffix(40_000))
        }
    }
}
