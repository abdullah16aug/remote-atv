import SwiftUI

struct PairingSheet: View {
    @EnvironmentObject private var pairingClient: AndroidTVPairingClient
    @EnvironmentObject private var deviceStore: TVDeviceStore

    let device: TVDevice
    let onPaired: (TVDevice) -> Void
    let onCancel: () -> Void

    @State private var pinCode = ""
    @FocusState private var isPinFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Image(systemName: "tv.and.mediabox")
                    .font(.system(size: 52))
                    .foregroundColor(.blue)
                    .padding(.top, 20)

                VStack(spacing: 8) {
                    Text("Pair with \(device.name)")
                        .font(.title2.weight(.bold))
                    Text("Look at your TV screen and enter the 6-character pairing code.")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                statusSection

                TextField("e.g. A1B2C3", text: $pinCode)
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($isPinFocused)
                    .padding()
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 32)
                    .onChange(of: pinCode) { newValue in
                        let filtered = String(newValue.uppercased().filter { $0.isHexDigit }.prefix(6))
                        if filtered != newValue {
                            pinCode = filtered
                        }
                    }

                Button {
                    pairingClient.submitPIN(pinCode)
                } label: {
                    Text("Pair TV")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(canSubmit ? Color.blue : Color.gray.opacity(0.4))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .disabled(!canSubmit)
                .padding(.horizontal, 32)

                Spacer()
            }
            .navigationTitle("TV Pairing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        pairingClient.cancel()
                        onCancel()
                    }
                }
            }
            .onAppear {
                pairingClient.startPairing(host: device.host)
            }
            .onChange(of: pairingClient.state) { newState in
                if case .waitingForCode = newState {
                    isPinFocused = true
                } else if case .paired = newState {
                    deviceStore.markPaired(host: device.host, name: device.name)
                    var updated = device
                    updated.isPaired = true
                    onPaired(updated)
                }
            }
        }
    }

    private var canSubmit: Bool {
        if case .waitingForCode = pairingClient.state {
            return pinCode.count == 6
        }
        if case .failed = pairingClient.state {
            return pinCode.count == 6
        }
        return false
    }

    @ViewBuilder
    private var statusSection: some View {
        switch pairingClient.state {
        case .idle, .connecting:
            HStack(spacing: 8) {
                ProgressView()
                Text("Requesting pairing code from TV...")
                    .font(.caption)
                    .foregroundColor(.gray)
            }
        case .waitingForCode:
            Text("Code is visible on your TV screen")
                .font(.caption.weight(.medium))
                .foregroundColor(.green)
        case .verifyingCode:
            HStack(spacing: 8) {
                ProgressView()
                Text("Verifying code...")
                    .font(.caption)
                    .foregroundColor(.gray)
            }
        case .paired:
            Text("Paired successfully!")
                .font(.caption.weight(.bold))
                .foregroundColor(.green)
        case .failed(let message):
            VStack(spacing: 8) {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
                Button("Retry Connection") {
                    pinCode = ""
                    pairingClient.startPairing(host: device.host)
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal)
        }
    }
}
