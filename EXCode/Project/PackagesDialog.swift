import Perception
import SwiftUI

/// The project's Swift packages, as a pop-up over the editor.
struct PackagesDialog: View {
    let projectURL: URL

    @State private var packages: [SwiftPackages.Package] = []
    @State private var address = ""
    @State private var found: SwiftPackages.Found?
    @State private var chosen: Set<String> = []
    @State private var isLooking = false
    @State private var failure: String?

    var body: some View {
        WithPerceptionTracking {
            DialogCard(title: "Swift Packages") {
                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(packages) { item in WithPerceptionTracking { row(item) } }
                        if let found { offer(found) } else { entry }
                        if let failure {
                            Text(failure).font(.footnote).foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .onAppear(perform: load)
        }
    }

    private func row(_ package: SwiftPackages.Package) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox")
            VStack(alignment: .leading, spacing: 2) {
                Text(package.name)
                Text("\(package.products.joined(separator: ", ")) · \(package.requirement)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove", systemImage: "trash", role: .destructive) { change { try $0.remove(package) } }
                .labelStyle(.iconOnly)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
    }

    @ViewBuilder private var entry: some View {
        TextField("github.com/owner/name", text: $address)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
            .onSubmit(look)
        if isLooking {
            HStack(spacing: 8) {
                ProgressView()
                Text("Looking at the package…").font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            Button("Add Package", action: look)
                .buttonStyle(FlatProminentButtonStyle())
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    /// The libraries of a package with more than one, to pick from.
    private func offer(_ found: SwiftPackages.Found) -> some View {
        VStack(spacing: 14) {
            VStack(spacing: 0) {
                ForEach(found.products, id: \.self) { product in WithPerceptionTracking {
                    Toggle(product, isOn: Binding(
                        get: { chosen.contains(product) },
                        set: { if $0 { chosen.insert(product) } else { chosen.remove(product) } }
                    ))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 46)
 } }
            }
            .background(Color(.systemBackground), in: .rect(cornerRadius: 12))
            Button("Add Selected") { add(found, products: found.products.filter(chosen.contains)) }
                .buttonStyle(FlatProminentButtonStyle())
                .disabled(chosen.isEmpty)
            Button("Cancel") { self.found = nil }
        }
    }

    private func look() {
        guard !isLooking, !address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        failure = nil
        isLooking = true
        Task {
            do {
                let result = try await SwiftPackages.find(address)
                if result.products.count == 1 {
                    add(result, products: result.products)
                } else {
                    chosen = []
                    found = result
                }
            } catch {
                failure = error.localizedDescription
            }
            isLooking = false
        }
    }

    private func add(_ result: SwiftPackages.Found, products: [String]) {
        change { try $0.add(result, products: products) }
        if failure == nil {
            found = nil
            address = ""
        }
    }

    private func change(_ edit: (SwiftPackages) throws -> Void) {
        do {
            failure = nil
            try edit(SwiftPackages(projectURL: projectURL))
            load()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func load() {
        do {
            packages = try SwiftPackages(projectURL: projectURL).list()
        } catch {
            failure = error.localizedDescription
        }
    }
}
