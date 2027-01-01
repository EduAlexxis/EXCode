import Perception
import SwiftUI

enum NewProjectOption: String, CaseIterable, Identifiable {
    case app, commandLineTool, swiftPackage, template

    var id: Self { self }

    var title: String {
        switch self {
        case .app: "App"
        case .commandLineTool: "Command Line Tool"
        case .swiftPackage: "Swift Package"
        case .template: "Choose Template…"
        }
    }

    var symbol: String {
        switch self {
        case .app: "macwindow"
        case .commandLineTool: "terminal"
        case .swiftPackage: "shippingbox"
        case .template: "square.grid.2x2"
        }
    }
}

struct NewProjectMenu: View {
    let select: (NewProjectOption) -> Void

    var body: some View {
        WithPerceptionTracking {
            Menu("New Project", systemImage: "plus") {
                Section {
                    ForEach(NewProjectOption.allCases.filter { $0 != .template }, content: item)
                }
                item(.template)
            }
            .menuOrder(.fixed)
            .prominentGlassButton()
        }
    }

    private func item(_ option: NewProjectOption) -> some View {
        Button(option.title, systemImage: option.symbol) { select(option) }
            .tint(.primary)
    }
}
