import Perception
import SwiftUI
import SwiptermDarwin

/// What EXCode keeps on this device, and a way to take back what can be made again.
struct StorageSettingsView: View {
    private let engine = MacEngine.shared
    private let installer = XcodeInstaller.shared
    @State private var sizes: [String: Int64] = [:]
    @State private var free: Int64?
    @State private var removing: String?
    @State private var asking: Item?
    @State private var failure: String?

    /// One thing that takes space. Paths inside macOS, and folders of EXCode's own.
    struct Item: Identifiable {
        let id: String
        let title: String
        let detail: String
        var guest: [String] = []
        var host: [URL] = []
        var xcode: String?
        /// Nil for what is only shown.
        var action: String?
        var warning = ""
    }

    private var items: [Item] {
        let home = "/Users/\(MacEngine.user)"
        return [
            Item(id: "build", title: "Build Files", detail: "What compiling leaves behind. The next build takes longer.",
                 guest: ["\(home)/Library/Developer/EXCode", "\(home)/Library/Developer/Xcode/DerivedData"],
                 action: "Clear", warning: "Your projects are not touched."),
            Item(id: "debugger", title: "Debugger Files",
                 detail: "This device’s system libraries. Made again the next time you debug.",
                 guest: [DebugSymbols.folder, "/Users/Shared/dsc-copy"], action: "Delete",
                 warning: "Preparing them again takes about a minute and 18 GB of free space while it works."),
            Item(id: "previews", title: "Previews", detail: "Built views for UI Preview.",
                 guest: ["\(home)/Previews"], host: [LivePreview.folder], action: "Clear",
                 warning: "The next preview builds from the start."),
            Item(id: "downloads", title: "Xcode Downloads", detail: "Archives fetched from Apple.",
                 host: [URL.cachesDirectory.appending(path: "Xcode", directoryHint: .isDirectory)], action: "Delete",
                 warning: "A download that stopped part way starts over."),
        ] + installer.installed.map {
            Item(id: "xcode-\($0.build)", title: "Xcode \($0.version)", detail: "Build \($0.build). Needed to compile.",
                 guest: [$0.path], xcode: $0.path, action: "Remove",
                 warning: "Building stops working until an Xcode is installed again.")
        }
    }

    private var projects: Item {
        Item(id: "projects", title: "Projects", detail: "The projects kept on this device.", host: [.documentsDirectory])
    }

    /// Nothing is taken from under a build, a download or a debugger.
    private var isBusy: Bool {
        Builder.shared.isBuilding || Debugger.shared.isActive || installer.isBusy
    }

    var body: some View {
        WithPerceptionTracking {
            SettingsPage {
                SettingsPanel {
                    LabeledContent("Free on This Device", value: free.map(Self.formatted) ?? "—")
                    Divider()
                    row(projects)
                }
                SettingsPanel {
                    ForEach(items) { item in WithPerceptionTracking {
                        if item.id != items.first?.id { Divider() }
                        row(item)
 } }
                }
                if engine.state != .running {
                    Text("Start macOS in Components to see and clear what it holds.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if isBusy {
                    Text("Nothing can be removed while EXCode is building, debugging or installing Xcode.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
            }
            .task(id: engine.state) { await measure() }
            .confirmationDialog(
                "\(asking?.action ?? "") \(asking?.title ?? "")?",
                isPresented: Binding { asking != nil } set: { if !$0 { asking = nil } },
                titleVisibility: .visible, presenting: asking
            ) { item in
                Button(item.action ?? "", role: .destructive) { Task { await remove(item) } }
            } message: { item in
                Text(item.warning)
            }
        }
    }

    private func row(_ item: Item) -> some View {
        WithPerceptionTracking {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                    Text(item.detail).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if removing == item.id || (sizes[item.id] == nil && (item.guest.isEmpty || engine.state == .running)) {
                    ProgressView()
                } else {
                    Text(sizes[item.id].map(Self.formatted) ?? "—").foregroundStyle(.secondary).monospacedDigit()
                }
                if let action = item.action {
                    Button(action) { asking = item }
                        .buttonStyle(.bordered)
                        .disabled(isBusy || removing != nil || (sizes[item.id] ?? 0) == 0
                                  || (!item.guest.isEmpty && engine.state != .running))
                }
            }
            .frame(minHeight: 44)
        }
    }

    private static func formatted(_ bytes: Int64) -> String {
        bytes == 0 ? "Empty" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func measure() async {
        await installer.refresh()
        free = (try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        for item in [projects] + items { await measure(item) }
    }

    private func measure(_ item: Item) async {
        var folders = item.host
        if !item.guest.isEmpty {
            guard let runtime = engine.runtime else { return }
            for path in item.guest {
                if let url = try? await runtime.fileSystem.hostURL(for: path, writable: false) { folders.append(url) }
            }
        }
        sizes[item.id] = await Self.size(of: folders)
    }

    /// The room taken on disk. Big folders take a while, so this happens off the main thread.
    nonisolated private static func size(of folders: [URL]) async -> Int64 {
        await Task.detached {
            let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey]
            var total: Int64 = 0
            for folder in folders {
                let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)
                while let url = walker?.nextObject() as? URL {
                    total += Int64((try? url.resourceValues(forKeys: Set(keys)))?.totalFileAllocatedSize ?? 0)
                }
            }
            return total
        }.value
    }

    private func remove(_ item: Item) async {
        removing = item.id
        failure = nil
        defer { removing = nil }
        do {
            if let xcode = item.xcode {
                try await engine.runtime?.removeXcode(at: xcode)
                await installer.refresh()
            } else {
                if !item.guest.isEmpty, let runtime = engine.runtime {
                    _ = try await runtime.run("/bin/rm", arguments: ["-rf"] + item.guest, as: MacEngine.user)
                }
                // The folder stays, as something may expect it. What's in it goes.
                for folder in item.host {
                    let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                    for file in contents { try FileManager.default.removeItem(at: file) }
                }
            }
        } catch {
            failure = "Couldn’t remove \(item.title): \(error.localizedDescription)"
            MacEngine.shared.note(failure ?? "")
        }
        await measure()
    }
}
