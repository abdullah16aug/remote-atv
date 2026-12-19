import Foundation

enum TVPlatform: String, Codable, Hashable {
    case androidTV
    case roku
}

struct TVDevice: Identifiable, Codable, Hashable {
    let id: String
    var name: String
    var host: String
    var port: UInt16
    var platform: TVPlatform
    var isPaired: Bool

    init(
        id: String? = nil,
        name: String,
        host: String,
        port: UInt16? = nil,
        platform: TVPlatform = .androidTV,
        isPaired: Bool = false
    ) {
        let resolvedPort = port ?? (platform == .roku ? 8060 : 6466)
        self.id = id ?? "\(platform.rawValue):\(host):\(resolvedPort)"
        self.name = name
        self.host = host
        self.port = resolvedPort
        self.platform = platform
        self.isPaired = platform == .roku ? true : isPaired
    }
}

@MainActor
final class TVDeviceStore: ObservableObject {
    @Published private(set) var savedDevices: [TVDevice] = []
    @Published var activeDevice: TVDevice?

    private let savedKey = "westinghouse_remote_saved_devices_v2"
    private let lastActiveKey = "westinghouse_remote_last_active_id_v2"

    init() {
        load()
    }

    func load() {
        if let data = UserDefaults.standard.data(forKey: savedKey),
           let decoded = try? JSONDecoder().decode([TVDevice].self, from: data) {
            savedDevices = decoded
        }
        if let lastId = UserDefaults.standard.string(forKey: lastActiveKey) {
            activeDevice = savedDevices.first(where: { $0.id == lastId })
        } else {
            activeDevice = savedDevices.first(where: { $0.isPaired })
        }
    }

    func saveDevice(_ device: TVDevice, setAsActive: Bool = true) {
        if let index = savedDevices.firstIndex(where: { $0.host == device.host || $0.id == device.id }) {
            savedDevices[index] = device
        } else {
            savedDevices.insert(device, at: 0)
        }
        if setAsActive {
            activeDevice = device
            UserDefaults.standard.set(device.id, forKey: lastActiveKey)
        }
        persist()
    }

    func markPaired(host: String, name: String? = nil) {
        if let index = savedDevices.firstIndex(where: { $0.host == host }) {
            savedDevices[index].isPaired = true
            if let name { savedDevices[index].name = name }
            activeDevice = savedDevices[index]
            UserDefaults.standard.set(savedDevices[index].id, forKey: lastActiveKey)
        } else {
            let newDevice = TVDevice(name: name ?? "Westinghouse TV", host: host, port: 6466, platform: .androidTV, isPaired: true)
            savedDevices.insert(newDevice, at: 0)
            activeDevice = newDevice
            UserDefaults.standard.set(newDevice.id, forKey: lastActiveKey)
        }
        persist()
    }

    func removeDevice(_ device: TVDevice) {
        savedDevices.removeAll { $0.id == device.id }
        if activeDevice?.id == device.id {
            activeDevice = savedDevices.first
            UserDefaults.standard.set(activeDevice?.id, forKey: lastActiveKey)
        }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(savedDevices) {
            UserDefaults.standard.set(data, forKey: savedKey)
        }
    }
}
