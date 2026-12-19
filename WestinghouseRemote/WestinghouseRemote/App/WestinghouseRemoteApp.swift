import SwiftUI

@main
struct WestinghouseRemoteApp: App {
    @StateObject private var deviceStore = TVDeviceStore()
    @StateObject private var discovery = TVDiscoveryService()
    @StateObject private var pairingClient = AndroidTVPairingClient()
    @StateObject private var remoteClient = AndroidTVRemoteClient()
    @StateObject private var rokuClient = RokuRemoteClient()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(deviceStore)
                .environmentObject(discovery)
                .environmentObject(pairingClient)
                .environmentObject(remoteClient)
                .environmentObject(rokuClient)
                .preferredColorScheme(.dark)
        }
    }
}
