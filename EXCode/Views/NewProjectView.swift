import Perception
import SwiftUI
import UniformTypeIdentifiers

/// The dialog behind every item in the New Project menu. Options that need a
/// template start on the picker; the others go straight to the form.
struct NewProjectView: View {
    private enum Location: Equatable {
        case device, cloud
        case folder(URL)
    }

    @Environment(\.closeDialog) private var close
    @Environment(ProjectStore.self) private var store
    @AppStorage("organizationIdentifier") private var organization = "com.example"

    let option: NewProjectOption

    @State private var details: ProjectDetails
    @State private var showsForm: Bool
    @State private var platform = TemplatePlatform.iOS
    @State private var selection: ProjectTemplate
    @State private var filter = ""
    @State private var location = Location.device
    @State private var showsFolderPicker = false
    @State private var errorMessage: String?

    init(option: NewProjectOption) {
        self.option = option
        let template: ProjectTemplate = switch option {
        case .app, .template: .app(.iOS)
        case .commandLineTool: .commandLineTool
        case .swiftPackage: .package(.library)
        }
        _details = State(initialValue: ProjectDetails(template: template, productName: template.defaultName))
        _selection = State(initialValue: template)
        _showsForm = State(initialValue: option != .template && option != .swiftPackage)
    }

    private var hasPicker: Bool { option == .template || option == .swiftPackage }

    private var title: String {
        if showsForm { return "New \(isPackage ? "Swift Package" : details.template.title)" }
        return option == .swiftPackage ? "New Swift Package" : "Choose a Template"
    }

    private var isPackage: Bool {
        if case .package = details.template { true } else { false }
    }

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                header
                ScrollView {
                    Group {
                        if showsForm { form } else { picker }
                    }
                    .padding(.horizontal, 40)
                    .padding(.vertical, 24)
                }
                .bouncesOnlyWhenNeeded()
            }
            // A safe area inset keeps the buttons above the keyboard.
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
            // A centred card: system sheets are too narrow here.
            .background(Color(.secondarySystemBackground))
            .clipShape(.rect(cornerRadius: 28))
            .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.separatorLine) }
            .frame(maxWidth: showsForm ? 560 : 820, maxHeight: 700)
            .padding(16)
            .onAppear { details.organization = organization }
            .onUpdate(of: details.organization) { organization = details.organization }
            .onUpdate(of: details.name) { errorMessage = nil }
            .onUpdate(of: platform) { selection = .app(platform) }
            .fileImporter(isPresented: $showsFolderPicker, allowedContentTypes: [.folder]) { result in
                if case .success(let folder) = result { location = .folder(folder) }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            Text(title)
                .dialogTitle()
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button { close() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.medium))
                    .frame(width: 44, height: 44)
                    .background(.tertiaryFill, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .hoverEffect()
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 40)
        .padding(.top, 24)
    }

    // MARK: Template picker

    private var templates: [ProjectTemplate] {
        let all = option == .swiftPackage ? ProjectTemplate.packageChoices : ProjectTemplate.choices(for: platform)
        return all.filter { filter.isEmpty || $0.title.localizedStandardContains(filter) }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 20) {
            if option == .template {
                IconTabs(items: TemplatePlatform.allCases.map {
                    ($0, $0.title, $0 == .iOS ? "iphone" : $0 == .tvOS ? "appletv" : "macbook.and.iphone")
                }, selection: $platform)
                TextField("Filter", text: $filter)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(.tertiaryFill, in: .rect(cornerRadius: 12))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 12) {
                ForEach(templates, id: \.self, content: tile)
            }
            if templates.isEmpty { WithPerceptionTracking {
                UnavailableView.search(text: filter)
 } }
        }
    }

    private func tile(_ template: ProjectTemplate) -> some View {
        let isSelected = selection == template
        return Button { selection = template } label: {
            VStack(spacing: 12) {
                Image(systemName: template.symbol)
                    .font(.system(size: 36, weight: .light))
                    .frame(height: 48)
                Text(template.title)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 124)
            .background(isSelected ? AnyShapeStyle(.quaternaryFill) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
            }
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func showForm() {
        // Keep a name the user typed; replace an untouched default.
        if details.name == details.template.defaultName { details.productName = selection.defaultName }
        details.template = selection
        errorMessage = nil
        showsForm = true
    }

    // MARK: Form

    private var form: some View {
        VStack(alignment: .leading, spacing: 24) {
            Image(systemName: details.template.symbol)
                .font(.system(size: 48, weight: .light))
                .frame(width: 104, height: 104)
                .background(.secondaryFill, in: .rect(cornerRadius: 24))
                .accessibilityHidden(true)
            underlinedField(isPackage ? "Package Name" : "Product Name", text: $details.productName, font: .title)
            if isPackage {
                Text("Letters, numbers and underscores; it can’t start with a number.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if details.template.needsIdentifier {
                underlinedField("Organization Identifier", text: $details.organization, font: .title3)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Bundle Identifier")
                    Text(details.bundleIdentifier).lineLimit(1).truncationMode(.middle)
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 32) {
                Text("Location").foregroundStyle(.secondary)
                locationMenu
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func underlinedField(_ title: String, text: Binding<String>, font: Font) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).foregroundStyle(.secondary)
            TextField(title, text: text)
                .font(font)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(minHeight: 44)
            Divider()
        }
    }

    private var locationName: String {
        switch location {
        case .device: SidebarSection.onDevice.title
        case .cloud: SidebarSection.iCloud.title
        case .folder(let url): url.lastPathComponent
        }
    }

    private var locationMenu: some View {
        Menu {
            Button(SidebarSection.onDevice.title, systemImage: SidebarSection.onDevice.symbol) { location = .device }
            Button(SidebarSection.iCloud.title, systemImage: SidebarSection.iCloud.symbol) { location = .cloud }
                .disabled(store.cloudDocuments == nil)
            Button("Other Folder…", systemImage: "folder") { showsFolderPicker = true }
        } label: {
            HStack(spacing: 12) {
                Text(locationName).lineLimit(1)
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
            }
            .frame(minHeight: 44)
        }
        .foregroundStyle(.primary)
        .accessibilityLabel("Location, \(locationName)")
    }

    // MARK: Actions

    private var footer: some View {
        VStack(spacing: 16) {
            Divider()
            HStack(spacing: 16) {
                if showsForm && hasPicker {
                    Button("Back") { showsForm = false }
                        .frame(minWidth: 44, minHeight: 44)
                }
                if let errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(.red)
                }
                Spacer()
                Button(showsForm ? "Create" : "Next") {
                    if showsForm { create() } else { showForm() }
                }
                .buttonStyle(FlatProminentButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(showsForm ? !details.isValid : !templates.contains(selection))
            }
        }
        .padding(.horizontal, 40)
        .padding(.bottom, 20)
        .background(Color(.secondarySystemBackground))
    }

    private func create() {
        let parent: URL
        switch location {
        case .device: parent = store.documents
        case .cloud:
            guard let cloud = store.cloudDocuments else {
                errorMessage = "iCloud Drive isn’t available."
                return
            }
            parent = cloud
        case .folder(let url): parent = url
        }
        let scoped = parent.startAccessingSecurityScopedResource()
        defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
        do {
            try store.open(ProjectGenerator.create(details, in: parent))
            close()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
