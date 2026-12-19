import Foundation

enum ProtobufWireType: UInt64 {
    case varint = 0
    case fixed64 = 1
    case lengthDelimited = 2
    case fixed32 = 5
}

struct ProtobufWriter {
    private(set) var data = Data()

    mutating func writeVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    mutating func writeTag(fieldNumber: Int, wireType: ProtobufWireType) {
        let tag = (UInt64(fieldNumber) << 3) | wireType.rawValue
        writeVarint(tag)
    }

    mutating func writeInt32(fieldNumber: Int, value: Int) {
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(UInt64(bitPattern: Int64(value)))
    }

    mutating func writeUInt32(fieldNumber: Int, value: UInt32) {
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(UInt64(value))
    }

    mutating func writeBool(fieldNumber: Int, value: Bool) {
        writeTag(fieldNumber: fieldNumber, wireType: .varint)
        writeVarint(value ? 1 : 0)
    }

    mutating func writeBytes(fieldNumber: Int, value: Data) {
        writeTag(fieldNumber: fieldNumber, wireType: .lengthDelimited)
        writeVarint(UInt64(value.count))
        data.append(value)
    }

    mutating func writeString(fieldNumber: Int, value: String) {
        writeBytes(fieldNumber: fieldNumber, value: Data(value.utf8))
    }

    mutating func writeMessage(fieldNumber: Int, _ build: (inout ProtobufWriter) -> Void) {
        var nested = ProtobufWriter()
        build(&nested)
        writeBytes(fieldNumber: fieldNumber, value: nested.data)
    }

    /// Prefixes a serialized protobuf message with its varint byte length for TCP/TLS streaming.
    static func frame(_ payload: Data) -> Data {
        var framer = ProtobufWriter()
        framer.writeVarint(UInt64(payload.count))
        framer.data.append(payload)
        return framer.data
    }
}

struct ProtobufField {
    let fieldNumber: Int
    let wireType: ProtobufWireType
    let varintValue: UInt64?
    let bytesValue: Data?
}

struct ProtobufReader {
    private let data: Data
    private var offset: Int = 0

    init(data: Data) {
        self.data = Data(data)
    }

    var hasMore: Bool {
        offset < data.count
    }

    mutating func readVarint() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while offset < data.count {
            let byte = data[offset]
            offset += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 64 { return nil }
        }
        return nil
    }

    mutating func nextField() -> ProtobufField? {
        guard hasMore, let tag = readVarint() else { return nil }
        let fieldNumber = Int(tag >> 3)
        guard let wireType = ProtobufWireType(rawValue: tag & 0x07) else { return nil }

        switch wireType {
        case .varint:
            guard let val = readVarint() else { return nil }
            return ProtobufField(fieldNumber: fieldNumber, wireType: wireType, varintValue: val, bytesValue: nil)
        case .fixed64:
            guard offset + 8 <= data.count else { return nil }
            offset += 8
            return ProtobufField(fieldNumber: fieldNumber, wireType: wireType, varintValue: nil, bytesValue: nil)
        case .lengthDelimited:
            guard let length = readVarint() else { return nil }
            let count = Int(length)
            guard count >= 0, offset + count <= data.count else { return nil }
            let subdata = data.subdata(in: offset..<(offset + count))
            offset += count
            return ProtobufField(fieldNumber: fieldNumber, wireType: wireType, varintValue: nil, bytesValue: subdata)
        case .fixed32:
            guard offset + 4 <= data.count else { return nil }
            offset += 4
            return ProtobufField(fieldNumber: fieldNumber, wireType: wireType, varintValue: nil, bytesValue: nil)
        }
    }

    static func parseFields(from data: Data) -> [ProtobufField] {
        var reader = ProtobufReader(data: data)
        var fields: [ProtobufField] = []
        while let field = reader.nextField() {
            fields.append(field)
        }
        return fields
    }

    /// Extracts one length-prefixed protobuf frame from a streaming receive buffer, if complete.
    static func extractFrame(from buffer: inout Data) -> Data? {
        var length: UInt64 = 0
        var shift: UInt64 = 0
        var headerBytes = 0

        for i in 0..<min(buffer.count, 10) {
            let byte = buffer[buffer.startIndex + i]
            length |= UInt64(byte & 0x7F) << shift
            headerBytes += 1
            if (byte & 0x80) == 0 {
                let payloadLen = Int(length)
                let totalLen = headerBytes + payloadLen
                guard buffer.count >= totalLen else { return nil }
                let start = buffer.startIndex + headerBytes
                let end = buffer.startIndex + totalLen
                let payload = Data(buffer[start..<end])
                buffer = Data(buffer.dropFirst(totalLen))
                return payload
            }
            shift += 7
        }
        return nil
    }
}
