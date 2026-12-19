import SwiftUI

struct DiscoveryView: View {
    @EnvironmentObject private var discovery: TVDiscoveryService
    @EnvironmentObject private var deviceStore: TVDeviceStore

    let onSelectDevice: (TVDevice) -> Void
    let showCloseButton: Bool
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if !deviceStore.savedDevices.isEmpty {
                    Section("Saved TVs") {
                        ForEach(deviceStore.savedDevices) { device in
                            Button {
                                onSelectDevice(device)
                            } label: {
                                HStack {
                                    Image(systemName: "tv.fill")
                                        .foregroundColor(.blue)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(device.name)
                                            .foregroundColor(.white)
                                            .font(.headline)
                                        Text(device.host)
                                            .foregroundColor(.gray)
                                            .font(.caption)
                                    }
                                    Spacer()
                                    if deviceStore.activeDevice?.id == device.id {
                                        Text("Active")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.green.opacity(0.2))
                                            .foregroundColor(.green)
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                deviceStore.removeDevice(deviceStore.savedDevices[index])
                            }
                        }
                    }
                }

                Section {
                    if discovery.discoveredDevices.isEmpty {
                        HStack(spacing: 12) {
                            if discovery.isScanning {
                                ProgressView()
                            } else {
                                Image(systemName: "wifi")
                                    .foregroundColor(.gray)
                            }
                            Text(discovery.isScanning
                                 ? "Scanning your Wi-Fi for Westinghouse TV..."
                                 : "No TVs found on Wi-Fi. Make sure your TV is on the same Wi-Fi.")
                                .font(.subheadline)
                                .foregroundColor(.gray)
                        }
                        .padding(.vertical, 6)
                    } else {
                        ForEach(discovery.discoveredDevices) { device in
                            Button {
                                onSelectDevice(device)
                            } label: {
                                HStack {
                                    Image(systemName: "tv")
                                        .foregroundColor(.blue)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(device.name)
                                            .foregroundColor(.white)
                                            .font(.headline)
                                        Text(device.host)
                                            .foregroundColor(.gray)
                                            .font(.caption)
                                    }
                                    Spacer()
                                    Text(device.platform == .roku ? "Roku" : "Android TV")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(device.platform == .roku ? Color.purple.opacity(0.25) : Color.blue.opacity(0.25))
                                        .foregroundColor(device.platform == .roku ? .purple : .blue)
                                        .clipShape(Capsule())
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundColor(.gray)
                                }
                            }
                        }
                    }

                    if let error = discovery.errorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                } header: {
                    HStack {
                        Text("TVs on Wi-Fi")
                        Spacer()
                        Button(discovery.isScanning ? "Scanning..." : "Rescan") {
                            discovery.startScanning()
                        }
                        .font(.caption.weight(.semibold))
                    }
                } footer: {
                    if let localIP = discovery.lastLocalIP {
                        Text("Scanning local Wi-Fi subnet from iPhone IP \(localIP).")
                    }
                }
            }
            .navigationTitle("Select Your TV")
            .toolbar {
                if showCloseButton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done", action: onClose)
                    }
                }
            }
            .onAppear {
                discovery.startScanning()
            }
            .onDisappear {
                discovery.stopScanning()
            }
        }
    }
}
