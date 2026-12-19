import Foundation
import Network
import Darwin

@MainActor
final class TVDiscoveryService: NSObject, ObservableObject {
    @Published private(set) var discoveredDevices: [TVDevice] = []
    @Published private(set) var isScanning = false
    @Published private(set) var lastLocalIP: String?
    @Published var errorMessage: String?

    private var androidTVBrowser: NetServiceBrowser?
    private var googleCastBrowser: NetServiceBrowser?
    private var resolvingServices: [NetService] = []
    private var subnetScanTask: Task<Void, Never>?

    func startScanning() {
        stopScanning()
        discoveredDevices = []
        errorMessage = nil
        isScanning = true
        lastLocalIP = Self.wifiIPv4Address()
        print("[TVDiscovery] Starting Wi-Fi scan. Local IP: \(lastLocalIP ?? "none")")

        let atvBrowser = NetServiceBrowser()
        atvBrowser.delegate = self
        atvBrowser.searchForServices(ofType: "_androidtvremote2._tcp.", inDomain: "local.")
        self.androidTVBrowser = atvBrowser

        let castBrowser = NetServiceBrowser()
        castBrowser.delegate = self
        castBrowser.searchForServices(ofType: "_googlecast._tcp.", inDomain: "local.")
        self.googleCastBrowser = castBrowser

        startBoundedSubnetScan()
    }

    func stopScanning() {
        androidTVBrowser?.stop()
        androidTVBrowser = nil
        googleCastBrowser?.stop()
        googleCastBrowser = nil
        for service in resolvingServices {
            service.stop()
        }
        resolvingServices.removeAll()
        subnetScanTask?.cancel()
        subnetScanTask = nil
        isScanning = false
    }

    /// Scans the local Wi-Fi /24 subnet in bounded batches (no multicast entitlement required).
    private func startBoundedSubnetScan() {
        subnetScanTask = Task.detached(priority: .utility) { [weak self] in
            guard let localIP = Self.wifiIPv4Address() else {
                await MainActor.run {
                    self?.errorMessage = "iPhone is not connected to Wi-Fi."
                    self?.isScanning = false
                }
                return
            }

            let parts = localIP.split(separator: ".")
            guard parts.count == 4 else {
                await MainActor.run { self?.isScanning = false }
                return
            }
            let prefix = "\(parts[0]).\(parts[1]).\(parts[2])"

            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 0.5
            config.timeoutIntervalForResource = 0.6
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }

            let candidates = (1...254)
                .map { "\(prefix).\($0)" }
                .filter { $0 != localIP }

            let batchSize = 48
            for batchStart in stride(from: 0, to: candidates.count, by: batchSize) {
                if Task.isCancelled { break }
                let batchEnd = min(batchStart + batchSize, candidates.count)
                let batch = candidates[batchStart..<batchEnd]

                await withTaskGroup(of: TVDevice?.self) { group in
                    for ip in batch {
                        group.addTask {
                            async let rokuName = Self.quickProbeRoku(host: ip, port: 8060, session: session)
                            async let hasAndroidTV = Self.quickProbeTCPPort(host: ip, port: 6466)

                            if let name = await rokuName {
                                return TVDevice(
                                    name: name,
                                    host: ip,
                                    port: 8060,
                                    platform: .roku,
                                    isPaired: true
                                )
                            }
                            if await hasAndroidTV {
                                return TVDevice(
                                    name: "Android TV (\(ip))",
                                    host: ip,
                                    port: 6466,
                                    platform: .androidTV,
                                    isPaired: false
                                )
                            }
                            return nil
                        }
                    }

                    for await device in group {
                        if let device {
                            print("[TVDiscovery] Subnet found \(device.platform.rawValue) at \(device.host):\(device.port) (\(device.name))")
                            await self?.addDiscoveredDevice(device)
                        }
                    }
                }
            }

            await MainActor.run {
                guard let self else { return }
                print("[TVDiscovery] Scan finished. Found \(self.discoveredDevices.count) TV(s).")
                self.isScanning = false
            }
        }
    }

    nonisolated private static func quickProbeRoku(host: String, port: UInt16, session: URLSession) async -> String? {
        guard let url = URL(string: "http://\(host):\(port)/query/device-info") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 0.5

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let xml = String(data: data, encoding: .utf8) ?? ""
            for tag in ["friendly-device-name", "user-device-name", "model-name"] {
                if let start = xml.range(of: "<\(tag)>"),
                   let end = xml.range(of: "</\(tag)>", range: start.upperBound..<xml.endIndex) {
                    let val = String(xml[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !val.isEmpty { return val }
                }
            }
            return "Westinghouse TV"
        } catch {
            return nil
        }
    }

    nonisolated private static func quickProbeTCPPort(host: String, port: UInt16) async -> Bool {
        await withCheckedContinuation { continuation in
            let endpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host(host),
                port: NWEndpoint.Port(rawValue: port) ?? 6466
            )
            let conn = NWConnection(to: endpoint, using: .tcp)
            let lock = NSLock()
            var finished = false

            func finish(_ result: Bool) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                conn.cancel()
                continuation.resume(returning: result)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }

            let queue = DispatchQueue(label: "com.westinghouse.remote.probe.\(host)")
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 0.45) {
                finish(false)
            }
        }
    }

    nonisolated private static func wifiIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallbackIP: String?
        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            let addr = ptr.pointee.ifa_addr.pointee
            guard (flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) == (IFF_UP | IFF_RUNNING),
                  addr.sa_family == UInt8(AF_INET),
                  let namePtr = ptr.pointee.ifa_name else { continue }

            let name = String(cString: namePtr)
            guard name.hasPrefix("en") else { continue }

            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(ptr.pointee.ifa_addr, socklen_t(addr.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: hostname)
                if name == "en0" { return ip }
                if fallbackIP == nil { fallbackIP = ip }
            }
        }
        return fallbackIP
    }

    private func addDiscoveredDevice(_ device: TVDevice) {
        if let idx = discoveredDevices.firstIndex(where: { $0.host == device.host && $0.platform == device.platform }) {
            if discoveredDevices[idx].name.contains("(\(device.host))") && !device.name.contains("(\(device.host))") {
                discoveredDevices[idx] = device
            }
        } else {
            discoveredDevices.append(device)
        }
    }

    private func extractIPv4Address(from addresses: [Data]) -> String? {
        for addressData in addresses {
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = addressData.withUnsafeBytes { ptr -> Int32 in
                guard let sockaddr = ptr.baseAddress?.assumingMemoryBound(to: sockaddr.self) else {
                    return -1
                }
                guard sockaddr.pointee.sa_family == UInt8(AF_INET) else {
                    return -1
                }
                return getnameinfo(
                    sockaddr,
                    socklen_t(addressData.count),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
            }
            if result == 0 {
                let ip = String(cString: hostname)
                if !ip.isEmpty {
                    return ip
                }
            }
        }
        return nil
    }
}

extension TVDiscoveryService: NetServiceBrowserDelegate {
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor in
            service.delegate = self
            resolvingServices.append(service)
            service.resolve(withTimeout: 5.0)
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        Task { @MainActor in
            discoveredDevices.removeAll { $0.name == service.name }
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        Task { @MainActor in
            print("[TVDiscovery] Bonjour search error: \(errorDict)")
        }
    }
}

extension TVDiscoveryService: NetServiceDelegate {
    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        Task { @MainActor in
            guard let addresses = sender.addresses,
                  let ip = extractIPv4Address(from: addresses) else {
                return
            }
            print("[TVDiscovery] Bonjour resolved \(sender.type) '\(sender.name)' -> \(ip):\(sender.port)")

            if sender.type.contains("_androidtvremote2") {
                let port = sender.port > 0 ? UInt16(sender.port) : 6466
                let device = TVDevice(
                    name: sender.name,
                    host: ip,
                    port: port,
                    platform: .androidTV,
                    isPaired: false
                )
                addDiscoveredDevice(device)
            } else if sender.type.contains("_googlecast") {
                // Probe 6466/8060 on any discovered Google Cast / TV device
                Task.detached { [weak self] in
                    if await Self.quickProbeTCPPort(host: ip, port: 6466) {
                        let device = TVDevice(
                            name: sender.name,
                            host: ip,
                            port: 6466,
                            platform: .androidTV,
                            isPaired: false
                        )
                        await self?.addDiscoveredDevice(device)
                    }
                }
            }
        }
    }
}
