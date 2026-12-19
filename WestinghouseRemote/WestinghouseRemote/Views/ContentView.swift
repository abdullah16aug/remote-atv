import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var deviceStore: TVDeviceStore
    @EnvironmentObject private var discovery: TVDiscoveryService
    @EnvironmentObject private var remoteClient: AndroidTVRemoteClient
    @EnvironmentObject private var rokuClient: RokuRemoteClient
    @Environment(\.scenePhase) private var scenePhase

    @State private var showDiscovery = false
    @State private var pairingDevice: TVDevice?

    var body: some View {
        RemoteControlView(
            onSwitchTV: { showDiscovery = true },
            onRequestPair: {
                if let device = deviceStore.activeDevice, device.platform == .androidTV {
                    pairingDevice = device
                } else {
                    discovery.startScanning()
                }
            }
        )
        .sheet(isPresented: $showDiscovery) {
            DiscoveryView(
                onSelectDevice: { device in
                    showDiscovery = false
                    connectToDevice(device)
                },
                showCloseButton: true,
                onClose: { showDiscovery = false }
            )
        }
        .sheet(item: $pairingDevice) { device in
            PairingSheet(
                device: device,
                onPaired: { pairedDevice in
                    pairingDevice = nil
                    remoteClient.connect(to: pairedDevice)
                },
                onCancel: {
                    pairingDevice = nil
                }
            )
        }
        .onAppear {
            if let device = deviceStore.activeDevice {
                connectToDevice(device)
            } else {
                discovery.startScanning()
            }
        }
        .onChange(of: discovery.discoveredDevices) { devices in
            // Auto-connect to the first TV found on Wi-Fi when none is active/connected
            guard let first = devices.first else { return }
            if deviceStore.activeDevice == nil {
                discovery.stopScanning()
                connectToDevice(first)
            }
        }
        .onChange(of: remoteClient.state) { newState in
            if case .needsPairing = newState,
               let device = deviceStore.activeDevice,
               device.platform == .androidTV {
                pairingDevice = device
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                if let device = deviceStore.activeDevice {
                    switch device.platform {
                    case .roku:
                        if case .disconnected = rokuClient.state {
                            rokuClient.connect(to: device)
                        }
                    case .androidTV:
                        if case .disconnected = remoteClient.state {
                            remoteClient.connect(to: device)
                        }
                    }
                } else {
                    discovery.startScanning()
                }
            }
        }
    }

    private func connectToDevice(_ device: TVDevice) {
        deviceStore.saveDevice(device, setAsActive: true)
        switch device.platform {
        case .roku:
            remoteClient.disconnect()
            rokuClient.connect(to: device)
        case .androidTV:
            rokuClient.disconnect()
            if device.isPaired {
                remoteClient.connect(to: device)
            } else {
                pairingDevice = device
            }
        }
    }
}
