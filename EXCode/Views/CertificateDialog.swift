// Importing from a Mac and from SideStore is adapted from Swipterm's Certificate folder,
// Copyright (C) 2026 nekohasekai, GPLv3 or later. Changed for EXCode on 2026-12-29.

import Perception
import SwiftUI
import SwiptermKit
import UniformTypeIdentifiers

/// The same centred card as New Project: pick where the certificate comes from.
struct CertificateDialog: View {
    private enum Source { case mac, sideStore, files }
    private enum Step { case choose, mac, sideStore, done }

    @Environment(\.closeDialog) private var close
    @Environment(\.openURL) private var openURL
    @State private var step = Step.choose
    @State private var source = Source.mac
    @State private var failure: String?

    // From a file.
    @State private var isImporting = false
    @State private var pkcs12: Data?
    @State private var filePassword = ""

    // From a Mac.
    @State private var discovery = MacDiscovery()
    @AppStorage("macHost") private var host = ""
    @AppStorage("macUsername") private var username = ""
    @State private var macPassword = ""
    @State private var showsMacPassword = false
    @State private var fetching: Task<Void, Never>?

    private static let sideStore = URL(string: "sidestore://certificate?callback_template="
        + "excode%3A%2F%2Fcertificate%3Fcert%3D%24%28BASE64_CERT%29%26password%3D%24%28PASSWORD%29")!

    private var hasSideStore: Bool { UIApplication.shared.canOpenURL(Self.sideStore) }

    private var title: String {
        switch step {
        case .choose: "Import Certificate"
        case .mac: "Import from Mac"
        case .sideStore: "Import from SideStore"
        case .done: "Imported"
        }
    }

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                header
                ScrollView {
                    Group {
                        switch step {
                        case .choose: choices
                        case .mac: macForm
                        case .sideStore: waiting
                        case .done: done
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 40)
                    .padding(.vertical, 20)
                }
                .bouncesOnlyWhenNeeded()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
            .background(Color(.secondarySystemBackground))
            .clipShape(.rect(cornerRadius: 28))
            .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.separatorLine) }
            .frame(maxWidth: 560, maxHeight: 700)
            .padding(16)
            .copyImporter(isPresented: $isImporting, allowedContentTypes: [.pkcs12]) { readFile($0) }
            .alert("Certificate Password", isPresented: Binding(get: { pkcs12 != nil }, set: { if !$0 { pkcs12 = nil } })) {
                SecureField("Password", text: $filePassword)
                Button("Import") {
                    if let pkcs12 { save(pkcs12, password: filePassword) }
                    filePassword = ""
                }
                Button("Cancel", role: .cancel) { filePassword = "" }
            } message: {
                Text("The password of the .p12 file.")
            }
            // SideStore answers by opening EXCode; it is only listened to while asked.
            .onOpenURL { receive($0) }
            .onDisappear {
                fetching?.cancel()
                discovery.stop()
            }
            .failureAlert("Couldn’t Import Certificate", message: $failure)
        }
    }

    private var header: some View {
        Text(title)
            .dialogTitle()
            .lineLimit(2)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.top, 24)
    }

    private var choices: some View {
        HStack(spacing: 12) {
            tile(.mac, title: "From Mac", symbol: "laptopcomputer")
            tile(.sideStore, title: hasSideStore ? "From SideStore" : "SideStore Not Installed", symbol: "square.and.arrow.down.on.square")
                .disabled(!hasSideStore)
                .opacity(hasSideStore ? 1 : 0.4)
            tile(.files, title: "From Files", symbol: "folder")
        }
    }

    private func tile(_ value: Source, title: String, symbol: String) -> some View {
        let isSelected = source == value
        return Button { source = value } label: {
            VStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 36, weight: .light))
                    .frame(height: 48)
                Text(title)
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

    private var macForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(discovery.computers) { computer in WithPerceptionTracking {
                Button {
                    if let address = computer.displayAddress { host = address }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: computer.systemImage).frame(width: 28)
                        Text(computer.name).lineLimit(1)
                        Spacer()
                        if computer.displayAddress == host {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(.tertiaryFill, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
 } }
            if discovery.computers.isEmpty {
                Text(discovery.state == .permissionDenied
                     ? "Allow Local Network access for EXCode in Settings, or type the address."
                     : "Looking for Macs with Remote Login on…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            field { TextField("Address, such as mac.local", text: $host).keyboardType(.URL) }
            field { TextField("Mac user name", text: $username) }
            field {
                HStack {
                    Group {
                        if showsMacPassword {
                            TextField("Mac password", text: $macPassword)
                        } else {
                            SecureField("Mac password", text: $macPassword)
                        }
                    }
                    Button { showsMacPassword.toggle() } label: {
                        Image(systemName: showsMacPassword ? "eye.slash" : "eye")
                            .frame(width: 32, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(showsMacPassword ? "Hide password" : "Show password")
                }
            }
            Text("EXCode signs in to the Mac once to copy the certificate. The password isn’t saved.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func field(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(.tertiaryFill, in: .rect(cornerRadius: 12))
    }

    private var waiting: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text("Approve the request in SideStore. It brings you back here.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
    }

    private var done: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 60))
                .foregroundStyle(.green)
            Text("Your certificate is imported.")
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        VStack(spacing: 16) {
            Divider()
            HStack {
                if step != .done {
                    Button(step == .choose ? "Cancel" : "Back") {
                        if step == .choose { close() } else { back() }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .keyboardShortcut(.cancelAction)
                }
                Spacer()
                if fetching != nil { ProgressView() }
                switch step {
                case .choose:
                    primary("Next", action: next)
                case .mac:
                    primary("Import", action: fetchFromMac)
                        .disabled(fetching != nil || macAddress == nil || username.isEmpty || macPassword.isEmpty)
                case .sideStore:
                    primary("Open SideStore") { openURL(Self.sideStore) }
                case .done:
                    primary("Done") { close() }
                }
            }
        }
        .padding(.horizontal, 40)
        .padding(.bottom, 20)
        .background(Color(.secondarySystemBackground))
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(FlatProminentButtonStyle())
            .keyboardShortcut(.defaultAction)
    }

    private func next() {
        switch source {
        case .mac:
            step = .mac
            discovery.start()
        case .sideStore:
            step = .sideStore
            openURL(Self.sideStore)
        case .files:
            isImporting = true
        }
    }

    private func back() {
        fetching?.cancel()
        fetching = nil
        discovery.stop()
        showsMacPassword = false
        step = .choose
    }

    /// The host and port typed, `host` or `host:port`.
    private var macAddress: (host: String, port: UInt16)? {
        let text = host.trimmingCharacters(in: .whitespaces)
        let parts = text.split(separator: ":")
        if parts.count == 2, let port = UInt16(parts[1]) { return (String(parts[0]), port) }
        return text.isEmpty || text.contains(" ") ? nil : (text, 22)
    }

    private func fetchFromMac() {
        guard let address = macAddress else { return }
        let (user, password) = (username, macPassword)
        fetching = Task {
            defer { fetching = nil }
            do {
                let imported = try await MacCertificateImport.fetch(
                    host: address.host, port: address.port, username: user, password: password,
                    teamIdentifier: SigningCertificate.teamIdentifier,
                    preferredSHA1Fingerprints: SigningCertificate.profileFingerprints
                )
                guard !Task.isCancelled else { return }
                save(imported.pkcs12, password: imported.password)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func readFile(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            // The copy holds a private key, so it goes as soon as it's read.
            defer { removeImportedCopy(url) }
            pkcs12 = try Data(contentsOf: url)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func receive(_ url: URL) {
        guard step == .sideStore, url.scheme == "excode", url.host == "certificate" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        // A "+" in Base64 can arrive as a space.
        guard let encoded = items?.first(where: { $0.name == "cert" })?.value?.replacingOccurrences(of: " ", with: "+"),
              let data = Data(base64Encoded: encoded),
              let password = items?.first(where: { $0.name == "password" })?.value
        else {
            failure = "SideStore didn’t send a certificate."
            return
        }
        save(data, password: password)
    }

    private func save(_ pkcs12: Data, password: String) {
        do {
            try MacEngine.shared.importCertificate(pkcs12, password: password)
            macPassword = ""
            discovery.stop()
            step = .done
        } catch {
            failure = error.localizedDescription
        }
    }
}
