import SwiftUI
import UIKit

struct RemoteControlView: View {
    @EnvironmentObject private var remoteClient: AndroidTVRemoteClient
    @EnvironmentObject private var rokuClient: RokuRemoteClient
    @EnvironmentObject private var deviceStore: TVDeviceStore
    @EnvironmentObject private var discovery: TVDiscoveryService

    let onSwitchTV: () -> Void
    let onRequestPair: () -> Void

    private let hapticLight = UIImpactFeedbackGenerator(style: .light)
    private let hapticMedium = UIImpactFeedbackGenerator(style: .medium)

    private var activeState: RemoteConnectionState {
        if deviceStore.activeDevice?.platform == .roku {
            return rokuClient.state
        }
        return remoteClient.state
    }

    private var isConnected: Bool {
        if case .connected = activeState { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 18) {
            headerBar

            statusBanner

            // Top Utility Row
            HStack(spacing: 14) {
                UtilityButton(icon: "rectangle.on.rectangle", label: "Input") {
                    send(.tvInput)
                }
                UtilityButton(icon: "line.3.horizontal", label: "Menu") {
                    send(.menu)
                }
                UtilityButton(icon: "magnifyingglass", label: "Search") {
                    send(.search)
                }
                UtilityButton(icon: "gearshape", label: "Settings") {
                    send(.settings)
                }
            }

            Spacer(minLength: 4)

            // D-Pad
            dPadSection

            // Unified Back / Home / Mute / Info
            HStack(spacing: 18) {
                CircleActionButton(icon: "arrow.uturn.backward", label: "Back", size: 54) {
                    send(.back)
                }
                CircleActionButton(icon: "house.fill", label: "Home", size: 60, highlighted: true) {
                    send(.home)
                }
                CircleActionButton(icon: "speaker.slash.fill", label: "Mute", size: 54) {
                    send(.volumeMute)
                }
                CircleActionButton(icon: "info.circle", label: "Info", size: 54) {
                    send(.info)
                }
            }

            Spacer(minLength: 4)

            // Volume & Channel
            HStack(spacing: 28) {
                RockerControl(
                    title: "VOL",
                    topIcon: "plus",
                    bottomIcon: "minus",
                    onTop: { send(.volumeUp) },
                    onBottom: { send(.volumeDown) }
                )

                CircleActionButton(icon: "playpause.fill", label: "Play/Pause", size: 58, highlighted: true) {
                    send(.mediaPlayPause)
                }

                RockerControl(
                    title: "CH",
                    topIcon: "chevron.up",
                    bottomIcon: "chevron.down",
                    onTop: { send(.channelUp) },
                    onBottom: { send(.channelDown) }
                )
            }
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .background(Color(red: 0.07, green: 0.08, blue: 0.10).ignoresSafeArea())
    }

    private var headerBar: some View {
        HStack {
            Button(action: onSwitchTV) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(deviceStore.activeDevice?.name ?? (discovery.isScanning ? "Scanning Wi-Fi..." : "No TV Found"))
                            .font(.headline)
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(statusText)
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.gray)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
            }

            Spacer()

            Button {
                hapticMedium.impactOccurred()
                send(.power)
            } label: {
                Image(systemName: "power")
                    .font(.title3.weight(.bold))
                    .foregroundColor(.white)
                    .frame(width: 48, height: 48)
                    .background(Color.red.opacity(0.85))
                    .clipShape(Circle())
            }
            .disabled(!isConnected)
            .opacity(isConnected ? 1.0 : 0.45)
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        if deviceStore.activeDevice == nil {
            HStack {
                if discovery.isScanning {
                    ProgressView()
                        .scaleEffect(0.85)
                    Text("Scanning Wi-Fi \(discovery.lastLocalIP ?? "") for your TV...")
                        .font(.caption)
                        .foregroundColor(.gray)
                } else {
                    Text(discovery.errorMessage ?? "No TV found on Wi-Fi (\(discovery.lastLocalIP ?? "unknown")).")
                        .font(.caption)
                        .foregroundColor(.orange)
                    Spacer()
                    Button("Rescan") {
                        discovery.startScanning()
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        } else {
            switch activeState {
        case .needsPairing:
            HStack {
                Text("TV needs pairing before sending commands.")
                    .font(.caption)
                    .foregroundColor(.white)
                Spacer()
                Button("Pair Now", action: onRequestPair)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }
            .padding(10)
            .background(Color.orange.opacity(0.25))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        case .error(let msg):
            HStack {
                Text(msg)
                    .font(.caption)
                    .foregroundColor(.white)
                    .lineLimit(2)
                Spacer()
                if let device = deviceStore.activeDevice {
                    Button("Retry") {
                        reconnect(device)
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                }
            }
            .padding(10)
            .background(Color.red.opacity(0.25))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        case .disconnected:
            if let device = deviceStore.activeDevice {
                HStack {
                    Text("Disconnected from \(device.name)")
                        .font(.caption)
                        .foregroundColor(.gray)
                    Spacer()
                    Button("Connect") {
                        reconnect(device)
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                }
                .padding(10)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        default:
            EmptyView()
        }
        }
    }

    private var dPadSection: some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.07))
                .frame(width: 224, height: 224)
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )

            VStack(spacing: 0) {
                DPadButton(icon: "chevron.up") { send(.dpadUp) }
                HStack(spacing: 0) {
                    DPadButton(icon: "chevron.left") { send(.dpadLeft) }

                    Button {
                        hapticMedium.impactOccurred()
                        send(.dpadCenter)
                    } label: {
                        Text("OK")
                            .font(.headline.weight(.bold))
                            .foregroundColor(.white)
                            .frame(width: 78, height: 78)
                            .background(Color.blue.opacity(0.85))
                            .clipShape(Circle())
                            .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                    }
                    .disabled(!isConnected)

                    DPadButton(icon: "chevron.right") { send(.dpadRight) }
                }
                DPadButton(icon: "chevron.down") { send(.dpadDown) }
            }
        }
        .opacity(isConnected ? 1.0 : 0.5)
    }

    private var statusColor: Color {
        if deviceStore.activeDevice == nil && discovery.isScanning {
            return .yellow
        }
        switch activeState {
        case .connected: return .green
        case .connecting: return .yellow
        case .needsPairing: return .orange
        case .disconnected, .error: return .red
        }
    }

    private var statusText: String {
        if deviceStore.activeDevice == nil {
            return discovery.isScanning ? "Looking for your TV on Wi-Fi..." : "Tap to scan Wi-Fi"
        }
        switch activeState {
        case .connected: return "Connected via Wi-Fi"
        case .connecting: return "Connecting..."
        case .needsPairing: return "Tap Pair Now"
        case .disconnected: return "Disconnected"
        case .error: return "Connection Error"
        }
    }

    private func reconnect(_ device: TVDevice) {
        if device.platform == .roku {
            rokuClient.connect(to: device)
        } else {
            remoteClient.connect(to: device)
        }
    }

    private func send(_ key: RemoteKeyCode) {
        hapticLight.impactOccurred()
        if deviceStore.activeDevice?.platform == .roku {
            rokuClient.sendKey(key)
        } else {
            remoteClient.sendKey(key, direction: .short)
        }
    }
}

// MARK: - Subcomponents

private struct UtilityButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(label)
                    .font(.caption2)
            }
            .foregroundColor(.white.opacity(0.9))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

private struct DPadButton: View {
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title2.weight(.semibold))
                .foregroundColor(.white)
                .frame(width: 68, height: 68)
                .contentShape(Rectangle())
        }
    }
}

private struct CircleActionButton: View {
    let icon: String
    let label: String
    var size: CGFloat = 54
    var highlighted: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: size, height: size)
                    .background(highlighted ? Color.white.opacity(0.16) : Color.white.opacity(0.08))
                    .clipShape(Circle())
                Text(label)
                    .font(.caption2)
                    .foregroundColor(.gray)
            }
        }
    }
}

private struct RockerControl: View {
    let title: String
    let topIcon: String
    let bottomIcon: String
    let onTop: () -> Void
    let onBottom: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onTop) {
                Image(systemName: topIcon)
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(width: 74, height: 54)
                    .contentShape(Rectangle())
            }

            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundColor(.gray)
                .padding(.vertical, 2)

            Button(action: onBottom) {
                Image(systemName: bottomIcon)
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(width: 74, height: 54)
                    .contentShape(Rectangle())
            }
        }
        .background(Color.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 24))
    }
}
