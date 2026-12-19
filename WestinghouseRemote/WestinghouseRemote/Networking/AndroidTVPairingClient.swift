import Foundation
import Network
import Security
import CryptoKit

enum PairingState: Equatable {
    case idle
    case connecting
    case waitingForCode
    case verifyingCode
    case paired
    case failed(String)
}

@MainActor
final class AndroidTVPairingClient: ObservableObject {
    @Published private(set) var state: PairingState = .idle

    private var connection: NWConnection?
    private var receiveBuffer = Data()
    private var serverCertificate: SecCertificate?
    private var negotiatedProtocolVersion: Int = 2
    private let networkQueue = DispatchQueue(label: "com.westinghouse.remote.pairing")

    func startPairing(host: String, port: UInt16 = 6467, clientName: String = "iPhone TV Remote") {
        cancel()
        state = .connecting
        receiveBuffer.removeAll()
        serverCertificate = nil
        negotiatedProtocolVersion = 2

        do {
            let params = try CertificateManager.shared.makeTLSParameters { [weak self] cert in
                Task { @MainActor in
                    self?.serverCertificate = cert
                }
            }
            let endpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host(host),
                port: NWEndpoint.Port(rawValue: port) ?? 6467
            )
            let conn = NWConnection(to: endpoint, using: params)
            self.connection = conn

            conn.stateUpdateHandler = { [weak self] newState in
                Task { @MainActor in
                    guard let self else { return }
                    switch newState {
                    case .ready:
                        print("[Pairing] TLS connected to \(host):\(port), sending PairingRequest")
                        self.startReceiving()
                        self.sendPairingRequest(clientName: clientName)
                    case .waiting(let error):
                        print("[Pairing] Waiting with error: \(error)")
                        conn.cancel()
                        self.state = .failed("Pairing connection waiting/blocked: \(error.localizedDescription)")
                    case .failed(let error):
                        print("[Pairing] Connection failed: \(error)")
                        self.state = .failed("Pairing connection failed: \(error.localizedDescription)")
                    case .cancelled:
                        if case .paired = self.state { return }
                        if case .failed = self.state { return }
                        self.state = .idle
                    default:
                        break
                    }
                }
            }

            conn.start(queue: networkQueue)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func submitPIN(_ rawCode: String) {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 6, let codeData = dataFromHex(code) else {
            state = .failed("Please enter the 6-character hex code shown on your TV.")
            return
        }
        guard let serverCert = serverCertificate else {
            state = .failed("TV certificate not received. Please retry pairing.")
            return
        }

        state = .verifyingCode

        do {
            let clientRSA = try CertificateManager.shared.clientRSAComponents()
            let serverRSA = try CertificateManager.shared.extractRSAComponents(from: serverCert)

            // SHA-256(client_modulus || client_exponent || server_modulus || server_exponent || code[1..])
            var hasher = SHA256()
            hasher.update(data: clientRSA.modulus)
            hasher.update(data: clientRSA.exponent)
            hasher.update(data: serverRSA.modulus)
            hasher.update(data: serverRSA.exponent)
            hasher.update(data: codeData.dropFirst(1))
            let digest = Data(hasher.finalize())

            // Local checksum verification: first byte of SHA-256 must match first byte of hex PIN
            guard digest.first == codeData.first else {
                state = .failed("Incorrect code. Please check the 6-character code on your TV.")
                return
            }

            sendPairingSecret(digest)
        } catch {
            state = .failed("Cryptographic error: \(error.localizedDescription)")
        }
    }

    func cancel() {
        connection?.cancel()
        connection = nil
        receiveBuffer.removeAll()
        state = .idle
    }

    // MARK: - Receiving & Handshake

    private func startReceiving() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { return }
                if let data, !data.isEmpty {
                    let hex = data.map { String(format: "%02x", $0) }.joined()
                    print("[Pairing] Raw recv (\(data.count) bytes): \(hex)")
                    self.receiveBuffer.append(data)
                    while let frame = ProtobufReader.extractFrame(from: &self.receiveBuffer) {
                        self.handlePairingMessage(frame)
                    }
                }
                if let error {
                    print("[Pairing] Receive error: \(error)")
                    if case .paired = self.state { return }
                    self.state = .failed(error.localizedDescription)
                    return
                }
                if isComplete {
                    print("[Pairing] Stream closed by TV (isComplete=true), current state=\(self.state)")
                    if case .paired = self.state { return }
                    if case .failed = self.state { return }
                    self.state = .failed("TV closed the pairing connection.")
                    return
                }
                self.startReceiving()
            }
        }
    }

    private func handlePairingMessage(_ data: Data) {
        let fields = ProtobufReader.parseFields(from: data)
        let summary = fields.map { f -> String in
            if let v = f.varintValue { return "\(f.fieldNumber):\(v)" }
            if let b = f.bytesValue { return "\(f.fieldNumber):bytes(\(b.count))" }
            return "\(f.fieldNumber)"
        }.joined(separator: ", ")
        print("[Pairing] Parsed fields: [\(summary)]")

        if let protoVer = fields.first(where: { $0.fieldNumber == 1 })?.varintValue {
            negotiatedProtocolVersion = Int(protoVer)
        }

        // Status field #2 (200 = STATUS_OK)
        if let status = fields.first(where: { $0.fieldNumber == 2 })?.varintValue, status != 200 {
            print("[Pairing] TV returned non-OK status: \(status)")
            state = .failed("TV rejected pairing (status \(status)).")
            return
        }

        if fields.contains(where: { $0.fieldNumber == 11 }) {
            // Received pairing_request_ack -> send pairing_option
            print("[Pairing] Got pairing_request_ack -> sending PairingOption (v\(negotiatedProtocolVersion))")
            sendPairingOption()
        } else if fields.contains(where: { $0.fieldNumber == 20 }) {
            // Received pairing_option -> send pairing_configuration
            print("[Pairing] Got pairing_option -> sending PairingConfiguration (v\(negotiatedProtocolVersion))")
            sendPairingConfiguration()
        } else if fields.contains(where: { $0.fieldNumber == 31 }) {
            // Received pairing_configuration_ack -> TV is now showing the 6-char PIN
            print("[Pairing] Got pairing_configuration_ack -> TV should show 6-char code now")
            state = .waitingForCode
        } else if fields.contains(where: { $0.fieldNumber == 41 }) {
            // Received pairing_secret_ack -> Pairing complete!
            print("[Pairing] Got pairing_secret_ack -> Paired!")
            state = .paired
            connection?.cancel()
            connection = nil
        }
    }

    // MARK: - Outbound Pairing Messages

    private func sendPairingRequest(clientName: String) {
        var writer = ProtobufWriter()
        writer.writeInt32(fieldNumber: 1, value: 2)   // protocol_version = 2
        writer.writeInt32(fieldNumber: 2, value: 200) // status = STATUS_OK
        writer.writeMessage(fieldNumber: 10) { req in
            req.writeString(fieldNumber: 1, value: "androidtvremote2")
            req.writeString(fieldNumber: 2, value: clientName)
        }
        sendFramed(writer.data)
    }

    private func sendPairingOption() {
        var writer = ProtobufWriter()
        writer.writeInt32(fieldNumber: 1, value: negotiatedProtocolVersion)
        writer.writeInt32(fieldNumber: 2, value: 200)
        writer.writeMessage(fieldNumber: 20) { option in
            // input_encodings (field 1): ENCODING_TYPE_HEXADECIMAL (3), symbol_length 6
            option.writeMessage(fieldNumber: 1) { enc in
                enc.writeInt32(fieldNumber: 1, value: 3)
                enc.writeUInt32(fieldNumber: 2, value: 6)
            }
            // preferred_role (field 3): ROLE_TYPE_INPUT (1)
            option.writeInt32(fieldNumber: 3, value: 1)
        }
        sendFramed(writer.data)
    }

    private func sendPairingConfiguration() {
        var writer = ProtobufWriter()
        writer.writeInt32(fieldNumber: 1, value: negotiatedProtocolVersion)
        writer.writeInt32(fieldNumber: 2, value: 200)
        writer.writeMessage(fieldNumber: 30) { config in
            // encoding (field 1): ENCODING_TYPE_HEXADECIMAL (3), symbol_length 6
            config.writeMessage(fieldNumber: 1) { enc in
                enc.writeInt32(fieldNumber: 1, value: 3)
                enc.writeUInt32(fieldNumber: 2, value: 6)
            }
            // client_role (field 2): ROLE_TYPE_INPUT (1)
            config.writeInt32(fieldNumber: 2, value: 1)
        }
        sendFramed(writer.data)
    }

    private func sendPairingSecret(_ secret: Data) {
        var writer = ProtobufWriter()
        writer.writeInt32(fieldNumber: 1, value: negotiatedProtocolVersion)
        writer.writeInt32(fieldNumber: 2, value: 200)
        writer.writeMessage(fieldNumber: 40) { msg in
            msg.writeBytes(fieldNumber: 1, value: secret)
        }
        sendFramed(writer.data)
    }

    private func sendFramed(_ payload: Data) {
        let framed = ProtobufWriter.frame(payload)
        let hex = framed.map { String(format: "%02x", $0) }.joined()
        print("[Pairing] Sending (\(framed.count) bytes): \(hex)")
        connection?.send(content: framed, completion: .contentProcessed { [weak self] error in
            if let error {
                print("[Pairing] Send error: \(error)")
                Task { @MainActor in
                    self?.state = .failed("Send failed: \(error.localizedDescription)")
                }
            } else {
                print("[Pairing] Send completed")
            }
        })
    }

    private func dataFromHex(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let nextIndex = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<nextIndex], radix: 16) else {
                return nil
            }
            data.append(byte)
            index = nextIndex
        }
        return data
    }
}
