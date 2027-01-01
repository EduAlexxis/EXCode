import Perception
import SwiftUI

/// Sections to pick between, each a picture over its name, so that all of them fit across the narrowest screen.
struct IconTabs<Value: Hashable>: View {
    let items: [(value: Value, title: String, symbol: String)]
    @Binding var selection: Value

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 4) {
                ForEach(items, id: \.value) { item in WithPerceptionTracking {
                    let isSelected = item.value == selection
                    Button { selection = item.value } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.symbol).font(.body).frame(height: 20)
                            Text(item.title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .background(isSelected ? AnyShapeStyle(.secondaryFill) : AnyShapeStyle(.clear),
                                    in: .rect(cornerRadius: 14))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
 } }
            }
        }
    }
}
