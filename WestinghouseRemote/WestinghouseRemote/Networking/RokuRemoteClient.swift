import Foundation

@MainActor
final class RokuRemoteClient: ObservableObject {
    @Published private(set) var state: RemoteConnectionState = .disconnected
    @Published private(set) var connectedDevice: TVDevice?

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 3.0
        config.timeoutIntervalForResource = 5.0
        return URLSession(configuration: config)
    }()

    func connect(to device: TVDevice) {
        connectedDevice = device
        state = .connecting

        Task {
            if let _ = await Self.probeRokuTV(host: device.host, port: device.port) {
                self.state = .connected
            } else {
                self.state = .error("Could not reach Roku TV at \(device.host):\(device.port)")
            }
        }
    }

    func disconnect() {
        connectedDevice = nil
        state = .disconnected
    }

    func sendKey(_ key: RemoteKeyCode) {
        guard case .connected = state, let device = connectedDevice else { return }
        guard let rokuKey = mapToRokuKey(key) else { return }
        guard let url = URL(string: "http://\(device.host):\(device.port)/keypress/\(rokuKey)") else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"

        Task {
            _ = try? await session.data(for: request)
        }
    }

    /// Probes http://<host>:<port>/query/device-info to check if the TV speaks Roku ECP (no pairing code needed).
    static func probeRokuTV(host: String, port: UInt16 = 8060) async -> String? {
        guard let url = URL(string: "http://\(host):\(port)/query/device-info") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2.0

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let xml = String(data: data, encoding: .utf8) ?? ""
            if let name = extractXMLTag("friendly-device-name", from: xml)
                ?? extractXMLTag("user-device-name", from: xml)
                ?? extractXMLTag("model-name", from: xml) {
                return name
            }
            return "Westinghouse Roku TV"
        } catch {
            return nil
        }
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let startRange = xml.range(of: "<\(tag)>"),
              let endRange = xml.range(of: "</\(tag)>", range: startRange.upperBound..<xml.endIndex) else {
            return nil
        }
        let value = String(xml[startRange.upperBound..<endRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func mapToRokuKey(_ key: RemoteKeyCode) -> String? {
        switch key {
        case .home: return "Home"
        case .back: return "Back"
        case .dpadUp: return "Up"
        case .dpadDown: return "Down"
        case .dpadLeft: return "Left"
        case .dpadRight: return "Right"
        case .dpadCenter: return "Select"
        case .volumeUp: return "VolumeUp"
        case .volumeDown: return "VolumeDown"
        case .volumeMute, .mute: return "VolumeMute"
        case .power: return "Power"
        case .mediaPlayPause: return "Play"
        case .mediaRewind, .mediaPrevious: return "Rev"
        case .mediaFastForward, .mediaNext: return "Fwd"
        case .channelUp: return "ChannelUp"
        case .channelDown: return "ChannelDown"
        case .info, .menu, .settings: return "Info"
        case .search: return "Search"
        case .tvInput: return "InputHDMI1"
        case .mediaStop, .guide: return nil
        }
    }
}
