import Foundation
import Network
import UIKit

enum RemoteConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case needsPairing
    case error(String)
}

@MainActor
final class AndroidTVRemoteClient: ObservableObject {
    @Published private(set) var state: RemoteConnectionState = .disconnected
    @Published private(set) var connectedDevice: TVDevice?

    private var connection: NWConnection?
    private var receiveBuffer = Data()
    private let networkQueue = DispatchQueue(label: "com.westinghouse.remote.control")

    func connect(to device: TVDevice) {
        disconnect()
        connectedDevice = device
        state = .connecting
        receiveBuffer.removeAll()

        do {
            let params = try CertificateManager.shared.makeTLSParameters()
            let endpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host(device.host),
                port: NWEndpoint.Port(rawValue: device.port) ?? 6466
            )
            let conn = NWConnection(to: endpoint, using: params)
            self.connection = conn

            conn.stateUpdateHandler = { [weak self] newState in
                Task { @MainActor in
                    guard let self else { return }
                    switch newState {
                    case .ready:
                        print("[Remote] Connected to \(device.host):\(device.port)")
                        self.startReceiving()
                    case .waiting(let error):
                        print("[Remote] Waiting with error: \(error)")
                        if Self.isTLSCertificateError(error) {
                            print("[Remote] TV requires pairing on port 6467 (waiting TLS).")
                            conn.cancel()
                            self.state = .needsPairing
                        }
                    case .failed(let error):
                        print("[Remote] Connection failed: \(error)")
                        if Self.isTLSCertificateError(error) {
                            print("[Remote] TV requires pairing on port 6467.")
                            self.state = .needsPairing
                        } else {
                            self.state = .error("Connection failed: \(error.localizedDescription)")
                        }
                    case .cancelled:
                        if case .needsPairing = self.state { return }
                        if case .error = self.state { return }
                        self.state = .disconnected
                    default:
                        break
                    }
                }
            }

            conn.start(queue: networkQueue)
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    func disconnect() {
        connection?.cancel()
        connection = nil
        receiveBuffer.removeAll()
        state = .disconnected
    }

    func sendKey(_ key: RemoteKeyCode, direction: RemoteDirection = .short) {
        guard case .connected = state else { return }
        var writer = ProtobufWriter()
        writer.writeMessage(fieldNumber: 10) { inject in
            inject.writeInt32(fieldNumber: 1, value: key.rawValue)
            inject.writeInt32(fieldNumber: 2, value: direction.rawValue)
        }
        sendFramed(writer.data)
    }

    // MARK: - Receiving & Session Handshake

    private func startReceiving() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { return }
                if let data, !data.isEmpty {
                    self.receiveBuffer.append(data)
                    while let frame = ProtobufReader.extractFrame(from: &self.receiveBuffer) {
                        self.handleRemoteMessage(frame)
                    }
                }
                if let error {
                    print("[Remote] Receive error: \(error)")
                    if Self.isTLSCertificateError(error) {
                        self.state = .needsPairing
                    } else {
                        self.state = .error(error.localizedDescription)
                    }
                    return
                }
                if isComplete {
                    self.state = .disconnected
                    return
                }
                self.startReceiving()
            }
        }
    }

    private func handleRemoteMessage(_ data: Data) {
        let fields = ProtobufReader.parseFields(from: data)

        for field in fields {
            switch field.fieldNumber {
            case 1:
                // remote_configure -> respond with client RemoteConfigure
                sendRemoteConfigure()
            case 2:
                // remote_set_active -> respond with RemoteSetActive and mark connected
                sendRemoteSetActive()
                state = .connected
            case 8:
                // remote_ping_request -> respond with remote_ping_response
                if let pingBytes = field.bytesValue {
                    let pingFields = ProtobufReader.parseFields(from: pingBytes)
                    let val1 = pingFields.first(where: { $0.fieldNumber == 1 })?.varintValue ?? 0
                    sendPingResponse(val1: val1)
                }
            default:
                break
            }
        }
    }

    private func sendRemoteConfigure() {
        let deviceName = UIDevice.current.name
        var writer = ProtobufWriter()
        writer.writeMessage(fieldNumber: 1) { cfg in
            cfg.writeInt32(fieldNumber: 1, value: 622) // supported features bitmask
            cfg.writeMessage(fieldNumber: 2) { info in
                info.writeString(fieldNumber: 1, value: deviceName)
                info.writeString(fieldNumber: 2, value: "Apple")
                info.writeInt32(fieldNumber: 3, value: 1)
                info.writeString(fieldNumber: 4, value: "1")
                info.writeString(fieldNumber: 5, value: "com.westinghouse.remote")
                info.writeString(fieldNumber: 6, value: "1.0.0")
            }
        }
        sendFramed(writer.data)
    }

    private func sendRemoteSetActive() {
        var writer = ProtobufWriter()
        writer.writeMessage(fieldNumber: 2) { active in
            active.writeInt32(fieldNumber: 1, value: 622)
        }
        sendFramed(writer.data)
    }

    private func sendPingResponse(val1: UInt64) {
        var writer = ProtobufWriter()
        writer.writeMessage(fieldNumber: 9) { pong in
            pong.writeTag(fieldNumber: 1, wireType: .varint)
            pong.writeVarint(val1)
        }
        sendFramed(writer.data)
    }

    private static func isTLSCertificateError(_ error: NWError) -> Bool {
        if case .tls = error {
            return true
        }
        let msg = error.localizedDescription.lowercased()
        return msg.contains("certificate") || msg.contains("tls") || msg.contains("ssl") || msg.contains("-98")
    }

    private func sendFramed(_ payload: Data) {
        let framed = ProtobufWriter.frame(payload)
        connection?.send(content: framed, completion: .contentProcessed { [weak self] error in
            if let error {
                Task { @MainActor in
                    self?.state = .error(error.localizedDescription)
                }
            }
        })
    }
}
