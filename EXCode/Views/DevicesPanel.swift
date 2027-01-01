import Perception
import SwiftUI
import SwiptermKit

/// The devices Xcode inside macOS can reach over the network, as rows.
struct DevicesPanel: View {
    @Perception.Bindable private var hub = DeviceHub.shared
    private let engine = MacEngine.shared
    @State private var showsDialog = false
    @State private var code = ""

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Devices for Xcode")
                    Text(hub.isAvailable
                         ? "Other devices on this Wi‑Fi that devicectl can reach."
                         : "Available while macOS is running.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(hub.devices, id: \.udid) { device in WithPerceptionTracking {
                    Divider()
                    row(device)
 } }
                if hub.isAvailable {
                    Divider()
                    Button("Pair a Nearby Device…", systemImage: "plus") { presentingDialog { showsDialog = true } }
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                }
            }
            .fullScreenCover(isPresented: $showsDialog) { WithPerceptionTracking { DialogContainer { BeaconDialog() } } }
            .alert(hub.challenge?.wasWrong == true ? "Wrong Code" : "Enter the Code", isPresented: Binding(
                get: { hub.challenge != nil }, set: { _ in }
            )) {
                TextField("Code", text: $code).keyboardType(.numberPad)
                Button("Pair") { hub.answer(code); code = "" }
                Button("Cancel", role: .cancel) { hub.cancelPairing(); code = "" }
            } message: {
                Text("Type the code the other device shows.")
            }
            .failureAlert("Devices", message: $hub.failure)
        }
    }

    private func row(_ device: ManagedDevice) -> some View {
        HStack(spacing: 12) {
            Image(systemName: device.model?.hasPrefix("iPad") == true ? "ipad" : "iphone")
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                Text(status(device))
                    .foregroundStyle(device.connectionState == .connected ? AnyShapeStyle(Color.green) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 0)
            Menu {
                if device.authState == .unauthenticated {
                    Button("Pair", systemImage: "link") { hub.pair(device) }
                }
                if device.hasPairingRecord {
                    Button("Remove", systemImage: "trash", role: .destructive) { hub.remove(device) }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 32).contentShape(.rect)
            }
            .accessibilityLabel("Options for \(device.name)")
        }
    }

    private func status(_ device: ManagedDevice) -> String {
        let state = switch device.connectionState {
        case .connected: "Connected"
        case .available: device.authState == .authenticated ? "Available" : "Not paired"
        case .unavailable: "Unavailable"
        }
        return [state, device.osVersion].compactMap(\.self).joined(separator: " · ")
    }
}

/// Announces EXCode so that the other device can start pairing, and shows the code to type there.
private struct BeaconDialog: View {
    @Environment(\.closeDialog) private var close
    @State private var pin: String?
    @State private var pairedName: String?
    @State private var failure: String?

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 16) {
                Text(pairedName == nil ? "Pair a Nearby Device" : "Paired")
                    .dialogTitle()
                    .accessibilityAddTraits(.isHeader)
                if let pairedName {
                    Label(pairedName, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if let failure {
                    Text(failure).foregroundStyle(.secondary)
                } else {
                    Text("On the other device, on the same Wi‑Fi, go to Settings › Privacy & Security › Developer Mode, make sure it is on, and select this one there. Then enter this code. The other device needs iOS 27 or later.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let pin {
                        Text(pin).font(.system(size: 40, weight: .semibold, design: .monospaced)).minimumScaleFactor(0.5).lineLimit(1)
                    } else {
                        ProgressView()
                    }
                }
                Button(pairedName == nil ? "Cancel" : "Done") { close() }
                    .buttonStyle(FlatProminentButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .multilineTextAlignment(.center)
            .padding(28)
            .background(Color(.secondarySystemBackground))
            .clipShape(.rect(cornerRadius: 28))
            .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.separatorLine) }
            .frame(maxWidth: 480)
            .padding(16)
            // Ends with the dialog, which stops the announcing.
            .task {
                guard let events = DeviceHub.shared.beacon() else { return }
                for await event in events {
                    switch event {
                    case .showPIN(let shown, _): pin = shown
                    case .paired(let device): pairedName = device.name
                    case .failed(let message): failure = message
                    case .ended: break
                    }
                }
            }
        }
    }
}
