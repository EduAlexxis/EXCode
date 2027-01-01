import Perception
import PhotosUI
import SwiftUI

struct FileIcon: View {
    let url: URL
    let isDirectory: Bool

    var body: some View {
        WithPerceptionTracking {
            if isDirectory {
                Image(systemName: "folder.fill").foregroundStyle(.blue)
            } else if url.pathExtension == "swift" {
                Image(systemName: "swift").foregroundStyle(.orange)
            } else {
                Image(systemName: url.pathExtension == "json" ? "curlybraces" : "doc").foregroundStyle(.secondary)
            }
        }
    }
}

/// The Files panel: tree, search and New File.
struct FileNavigator: View {
    @Perception.Bindable var model: EditorModel
    let branch: String?
    /// The full-screen list of the narrow layout; Git and Issues have tabs there.
    var isCompact = false
    let didOpen: () -> Void
    let showGit: () -> Void

    @State private var isSearching = false
    @State private var search = ""
    @State private var creatingFolder = false
    @State private var showsNamePrompt = false
    @State private var newName = ""
    @State private var errorMessage: String?
    /// The file or folder a rename or delete is about.
    @State private var renaming: FileItem?
    @State private var deleting: FileItem?
    @AppStorage(Preferences.showsExtensions) private var showsExtensions = true
    @State private var replacement = ""
    @State private var importsFiles = false
    @State private var picksPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var notice: String?

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Text("Files").font(isCompact ? .title2.bold() : .headline)
                    Spacer()
                    Button {
                        isSearching.toggle()
                        search = ""
                    } label: {
                        Image(systemName: "magnifyingglass").frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .hoverEffect()
                    .accessibilityLabel("Search Files")
                    Menu {
                        Button("New File", systemImage: "doc.badge.plus") { prompt(folder: false) }
                        Button("New Folder", systemImage: "folder.badge.plus") { prompt(folder: true) }
                        Divider()
                        Button("Import Files…", systemImage: "square.and.arrow.down") { importsFiles = true }
                        Button("Add Photos to Assets…", systemImage: "photo.badge.plus") { picksPhotos = true }
                    } label: {
                        Image(systemName: "plus").frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .disabled(model.root == nil)
                    .accessibilityLabel("Add")
                }
                .buttonStyle(.plain)
                .padding(.leading, 16)
                .padding(.trailing, 4)

                if isSearching {
                    SearchField(prompt: "File name", text: $search)
                        .padding(.horizontal, 10)
                }

                ScrollView {
                    LazyVStack(spacing: isCompact ? 0 : 2) {
                        ForEach(search.isEmpty ? model.rows : model.search(search), content: row)
                    }
                    .padding(8)
                }

                if !isCompact { WithPerceptionTracking { bottomBar } }
            }
            .fileImporter(isPresented: $importsFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                attempt { try model.importFiles(result.get()) }
            }
            .photosPicker(isPresented: $picksPhotos, selection: $photos, matching: .images)
            .onUpdate(of: photos) {
                guard !photos.isEmpty else { return }
                let chosen = photos
                photos = []
                Task {
                    do {
                        var names: [String] = []
                        for photo in chosen {
                            guard let data = try await photo.loadTransferable(type: Data.self), let image = UIImage(data: data)
                            else { continue }
                            names.append(try model.addAsset(image))
                        }
                        if !names.isEmpty {
                            notice = "Use it in code as " + names.map { "Image(\"\($0)\")" }.joined(separator: ", ")
                        }
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .alert("Added to Assets", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(notice ?? "")
            }
            .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                   presenting: renaming) { item in
                TextField("Name", text: $replacement)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Rename") { attempt { try model.rename(item.url, to: replacement) } }
            }
            .alert("Delete?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                   presenting: deleting) { item in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { attempt { try model.delete(item.url) } }
            } message: { item in
                Text("“\(item.name)”\(item.isDirectory ? " and everything in it" : "") will be deleted. This can’t be undone.")
            }
            .alert(creatingFolder ? "New Folder" : "New File", isPresented: $showsNamePrompt) {
                TextField("Name", text: $newName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    do {
                        try model.create(newName, isDirectory: creatingFolder)
                        if !creatingFolder { didOpen() }
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .alert("Couldn’t Do That", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    @ViewBuilder private var bottomBar: some View {
            Divider()
            HStack(spacing: 14) {
                Button(action: showGit) {
                    Label(branch ?? "No Git", systemImage: "arrow.triangle.branch")
                        .lineLimit(1)
                        .frame(minHeight: 44)
                }
                .accessibilityLabel("Source Control")
                Spacer()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            // Clear of the screen's rounded corner.
            .padding(.horizontal, 14)
    }

    private func attempt(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }

    @ViewBuilder private func actions(for item: FileItem) -> some View {
        // The project's own folder isn't something to move about.
        if item.url != model.root {
            Button("Rename", systemImage: "pencil") {
                replacement = item.name
                renaming = item
            }
            Button("Duplicate", systemImage: "plus.square.on.square") { attempt { try model.duplicate(item.url) } }
            Menu("Move To", systemImage: "folder") {
                ForEach(model.folders.filter { $0 != item.url && $0 != item.url.deletingLastPathComponent() }, id: \.self) { folder in
                    Button(folder.lastPathComponent) { attempt { try model.move(item.url, into: folder) } }
                }
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                if Preferences.isOn(Preferences.confirmsDeletion) {
                    deleting = item
                } else {
                    attempt { try model.delete(item.url) }
                }
            }
        }
    }

    private func prompt(folder: Bool) {
        creatingFolder = folder
        newName = folder ? "" : ".swift"
        showsNamePrompt = true
    }

    private func row(_ item: FileItem) -> some View {
        WithPerceptionTracking {
            let isActive = !isCompact && !item.isDirectory && model.activeID == item.url
            return Button {
                model.select(item)
                if !item.isDirectory { didOpen() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: model.expanded.contains(item.url) ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 14)
                        .opacity(item.isDirectory && (!isCompact || item.depth == 0) ? 1 : 0)
                    FileIcon(url: item.url, isDirectory: item.isDirectory).frame(width: 22)
                    Text(item.isDirectory ? item.name : Preferences.title(of: item.url, showsExtensions: showsExtensions))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if isCompact && item.depth > 0 {
                        Image(systemName: item.isDirectory && model.expanded.contains(item.url) ? "chevron.down" : "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, CGFloat(item.depth) * 18 + 4)
                .padding(.trailing, 8)
                .frame(minHeight: isCompact ? 48 : 40)
                .overlay(alignment: .bottom) {
                    if isCompact { Divider().padding(.leading, CGFloat(item.depth) * 18 + 4) }
                }
                .background(isActive ? AnyShapeStyle(.secondaryFill) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .hoverEffect()
            .contextMenu { actions(for: item) }
            .accessibilityAddTraits(isActive ? .isSelected : [])
        }
    }
}
