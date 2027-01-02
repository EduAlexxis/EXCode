// Pairing is adapted from Swipterm's Device/DevicePairingView.swift,
// Copyright (C) 2026 nekohasekai, GPLv3 or later. Changed for EXCode on 2026-12-29.

import Perception
import SwiftUI

/// The signing certificate and the pairing with this device, what building for it needs.
struct BuildSettingsView: View {
    @ScaledMetric private var padSide: CGFloat = 300
    @ScaledMetric private var phoneSide: CGFloat = 274

    var body: some View {
        WithPerceptionTracking {
            GeometryReader { geometry in WithPerceptionTracking {
                // Three boxes in a row where they fit, and what is below them as wide as the row.
                let side = UIDevice.current.isActualPad ? padSide : phoneSide
                let columns: CGFloat = geometry.size.width - 40 >= side * 3 + 32 ? 3 : 2
                let width = side * columns + 16 * (columns - 1)
                ScrollView {
                    // Side by side where there's room, otherwise one above the other.
                    VStack(spacing: 16) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 16) { setUpCards; MemoryCard() }
                            VStack(spacing: 16) {
                                HStack(alignment: .top, spacing: 16) { setUpCards }
                                MemoryCard()
                            }
                            VStack(spacing: 16) { setUpCards; MemoryCard() }
                        }
                        ConsoleSettingsCard(width: width)
                        DevicesCard(width: width)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(20)
                    .frame(minHeight: geometry.size.height)
                }
                .bouncesOnlyWhenNeeded()
 } }
        }
    }

    @ViewBuilder private var setUpCards: some View {
        CertificateCard()
        #if !targetEnvironment(simulator)
        PairingCard()
        #endif
    }
}

/// A square box: an icon, what the thing is and where it stands, and what can be done.
struct SettingsCard<Primary: View, Secondary: View>: View {
    @ScaledMetric private var padSide: CGFloat = 300
    /// Smaller on the iPhone Duo, so that two fit next to each other on its inner screen.
    @ScaledMetric private var phoneSide: CGFloat = 274
    private var isPad: Bool { UIDevice.current.isActualPad }
    private var side: CGFloat { isPad ? padSide : phoneSide }
    let symbol: String
    let title: String
    let status: String
    let isDone: Bool
    let description: String
    @ViewBuilder let primary: Primary
    @ViewBuilder let secondary: Secondary

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                Image(systemName: symbol)
                    .font(.system(size: isPad ? 30 : 22, weight: .light))
                    .frame(width: isPad ? 64 : 46, height: isPad ? 64 : 46)
                    .background(.secondaryFill, in: .rect(cornerRadius: isPad ? 18 : 13))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .padding(.top, isPad ? 12 : 10)
                Text(status)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isDone ? Color.green : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(isDone ? AnyShapeStyle(Color.green.opacity(0.16)) : AnyShapeStyle(.secondaryFill), in: .capsule)
                    .padding(.top, 6)
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, isPad ? 10 : 8)
                Spacer(minLength: isPad ? 16 : 8)
                primary
            }
            .padding(isPad ? 18 : 14)
            // Always square, whatever the page's height.
            .frame(width: side, height: side)
            .overlay(alignment: .topTrailing) { secondary }
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24))
        }
    }
}

/// How the console behaves, as wide as the two boxes above it.
private struct ConsoleSettingsCard: View {
    let width: CGFloat
    @AppStorage(ConsoleSettings.showsWhenBuilding) private var showsWhenBuilding = true
    @AppStorage(ConsoleSettings.isVerbose) private var isVerbose = true
    @AppStorage(Builder.opensAfterInstall) private var opensAfterInstall = true
    @AppStorage(Builder.showsAppLogs) private var showsAppLogs = true
    @AppStorage(Builder.showsLogWindow) private var showsLogWindow = false
    @AppStorage(Preferences.showsDebugger) private var showsDebugger = false

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 12) {
                Toggle(isOn: $showsWhenBuilding) {
                    Text("Show Console When Building")
                    Text("It still opens if a build fails.")
                }
                Divider()
                Toggle(isOn: $isVerbose) {
                    Text("Verbose Output")
                    Text("Shows every command from the build tools. Off shows plain progress, warnings and errors.")
                }
                Divider()
                Toggle(isOn: $opensAfterInstall) {
                    Text("Open App After Installing")
                    Text("Your app starts by itself once it’s on this device.")
                }
                Divider()
                Toggle(isOn: $showsAppLogs) {
                    Text("Show App Logs")
                    Text("The Console shows what your app prints and logs while it runs, and why it crashed.")
                }
                // Only an app EXCode opened can be listened to.
                .disabled(!opensAfterInstall)
                Divider()
                Toggle(isOn: $showsLogWindow) {
                    Text("Logs in Picture in Picture")
                    Text("A small window over your app shows its log as it runs. Not for Release builds.")
                }
                .disabled(!opensAfterInstall || !showsAppLogs)
                Divider()
                Toggle(isOn: $showsDebugger) {
                    Text("Advanced Debugger")
                    Text("Pause your app on a line of code, go through it step by step and see what each value is. Adds Debug to the Run button. The first use after an iOS update takes a minute and about 7 GB.")
                }
            }
            .font(UIDevice.current.isActualPad ? .body : .subheadline)
            .padding(UIDevice.current.isActualPad ? 18 : 14)
            .frame(maxWidth: width)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24))
        }
    }
}

private struct DevicesCard: View {
    let width: CGFloat

    var body: some View {
        WithPerceptionTracking {
            DevicesPanel()
                .font(UIDevice.current.isActualPad ? .body : .subheadline)
                .padding(UIDevice.current.isActualPad ? 18 : 14)
                .frame(maxWidth: width)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24))
        }
    }
}

/// How much memory the way EXCode was signed gets it, which decides how large a project can be built.
private struct MemoryCard: View {
    @Environment(\.openURL) private var openURL
    private let isFull = AppEntitlements.hasFullMemory

    var body: some View {
        WithPerceptionTracking {
            SettingsCard(
                symbol: "memorychip",
                title: "Memory",
                status: isFull ? "Full" : "Standard",
                isDone: isFull,
                description: isFull
                    ? "EXCode was signed with Apple’s memory permissions, so large projects have room to build."
                    : "Signed without Apple’s memory permissions. Apps still build, but very large projects can run out."
            ) {
                Button { openURL(URL(string: "https://github.com/EduAlexxis/EXCode#memory")!) } label: {
                    Text("Learn More").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            } secondary: {
                EmptyView()
            }
        }
    }
}

private struct CertificateCard: View {
    private let engine = MacEngine.shared
    @State private var showsDialog = false

    var body: some View {
        WithPerceptionTracking {
            SettingsCard(
                symbol: "checkmark.seal",
                title: "Signing Certificate",
                status: engine.hasCertificate ? "Imported" : "Not imported",
                isDone: engine.hasCertificate,
                description: "Needed to compile. It signs Apple’s build tools so iOS will run them inside EXCode."
            ) {
                Button { presentingDialog { showsDialog = true } } label: {
                    Text(engine.hasCertificate ? "Replace…" : "Import…").frame(maxWidth: .infinity)
                }
                .buttonStyle(FlatProminentButtonStyle())
            } secondary: {
                EmptyView()
            }
            .fullScreenCover(isPresented: $showsDialog) { WithPerceptionTracking { DialogContainer { CertificateDialog() } } }
        }
    }
}

#if !targetEnvironment(simulator)
private struct PairingCard: View {
    @State private var isPaired = DeviceSupport.isPaired
    @State private var showsDialog = false
    @State private var isImporting = false
    @State private var isChecking = false
    @State private var isReachable = false
    @State private var failure: String?

    /// Before iOS 27 the device can't pair by itself and takes the file a computer made.
    private var actionTitle: String {
        if !DevicePairing.isSupported { return "Import Pairing File…" }
        return isPaired ? "Pair Again" : "Pair"
    }

    var body: some View {
        WithPerceptionTracking {
            SettingsCard(
                symbol: "iphone.radiowaves.left.and.right",
                title: "Pairing",
                status: isReachable ? "Connected" : isPaired ? "Paired" : "Not paired",
                isDone: isPaired,
                description: "Needed to install the apps you build. " + (DevicePairing.isSupported
                    ? "This device pairs with itself using a PIN."
                    : "Before iOS 27, it takes a pairing file made on a computer.")
            ) {
                Button {
                    if DevicePairing.isSupported { presentingDialog { showsDialog = true } } else { isImporting = true }
                } label: {
                    Text(actionTitle).frame(maxWidth: .infinity)
                }
                .buttonStyle(FlatProminentButtonStyle())
            } secondary: {
                if isChecking {
                    ProgressView().frame(width: 44, height: 44)
                } else if isPaired {
                    Menu {
                        Button("Check Connection", systemImage: "antenna.radiowaves.left.and.right", action: check)
                        Button("Remove Pairing", systemImage: "trash", role: .destructive, action: remove)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .padding(6)
                    .accessibilityLabel("Pairing options")
                }
            }
            .fullScreenCover(isPresented: $showsDialog, onDismiss: {
                isPaired = DeviceSupport.isPaired
                isReachable = false
            }) { WithPerceptionTracking { DialogContainer { PairingDialog() } } }
            .copyImporter(isPresented: $isImporting, allowedContentTypes: [.data]) { importFile($0) }
            .failureAlert("Pairing", message: $failure)
        }
    }

    private func importFile(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            defer { removeImportedCopy(url) }
            try DeviceSupport.importRecord(from: url)
        } catch {
            failure = error.localizedDescription
        }
        isPaired = DeviceSupport.isPaired
    }

    private func check() {
        isChecking = true
        isReachable = false
        Task {
            do {
                try await DeviceSupport.perform { _ = try DeviceTunnel().identity() }
                isReachable = true
            } catch {
                failure = error.localizedDescription
            }
            isChecking = false
        }
    }

    private func remove() {
        do {
            try FileManager.default.removeItem(at: DeviceSupport.recordURL)
            isReachable = false
        } catch {
            failure = error.localizedDescription
        }
        isPaired = DeviceSupport.isPaired
    }
}

/// The same centred card as New Project. Pairing starts as soon as it opens.
struct PairingDialog: View {
    @Environment(\.closeDialog) private var close
    @Environment(\.openURL) private var openURL
    @State private var pairing: Task<Void, Never>?
    @State private var hostName = "EXCode"
    @State private var pin: String?
    @State private var isPaired = false
    @State private var failure: String?

    private var title: String {
        if isPaired { return "Paired" }
        return failure == nil ? "Pair This Device" : "Couldn’t Pair"
    }

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                header
                ScrollView {
                    Group {
                        if isPaired {
                            result("checkmark.circle.fill", color: .green, text: "EXCode is paired with this device.")
                        } else if let failure {
                            result("exclamationmark.triangle.fill", color: .orange, text: failure)
                        } else {
                            instructions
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
            .onAppear(perform: pair)
            .onDisappear { pairing?.cancel() }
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

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 16) {
            step(1, "Open Settings on this device.")
            step(2, "Go to Privacy & Security › Developer Mode.")
            step(3, "Tap Pair with \(hostName) and enter the PIN.")
            HStack(spacing: 12) {
                if let pin {
                    Text(pin)
                        .font(.system(size: 44, weight: .semibold, design: .monospaced))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                } else {
                    ProgressView()
                    Text("Waiting for Settings…").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 80)
            .background(.tertiaryFill, in: .rect(cornerRadius: 16))
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(spacing: 14) {
            Text("\(number)")
                .font(.subheadline.weight(.semibold))
                .frame(width: 28, height: 28)
                .background(.secondaryFill, in: .circle)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func result(_ symbol: String, color: Color, text: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 60))
                .foregroundStyle(color)
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        VStack(spacing: 16) {
            Divider()
            HStack {
                if !isPaired {
                    Button("Cancel") { close() }
                        .frame(minWidth: 44, minHeight: 44)
                        .keyboardShortcut(.cancelAction)
                }
                Spacer()
                Button(isPaired ? "Done" : failure == nil ? "Open Settings" : "Try Again") {
                    if isPaired { close() } else if failure == nil { openSettings() } else { pair() }
                }
                .buttonStyle(FlatProminentButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 40)
        .padding(.bottom, 20)
        .background(Color(.secondarySystemBackground))
    }

    private func pair() {
        pin = nil
        failure = nil
        hostName = DevicePairing.nextName()
        pairing = Task {
            do {
                try await DevicePairing.pair(named: hostName) { pin = $0 }
                isPaired = true
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { failure = error.localizedDescription }
            }
        }
    }

    /// There is no public link to Developer Mode; this one is private, with EXCode's own page as the fallback.
    private func openSettings() {
        guard let privacy = URL(string: "App-prefs:root=Privacy") else { return }
        openURL(privacy) { accepted in
            if !accepted, let own = URL(string: UIApplication.openSettingsURLString) { openURL(own) }
        }
    }
}
#endif

extension View {
    func failureAlert(_ title: LocalizedStringKey, message: Binding<String?>) -> some View {
        alert(title, isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
