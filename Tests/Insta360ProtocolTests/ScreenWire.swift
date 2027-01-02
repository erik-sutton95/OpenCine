import Foundation
@testable import Insta360Protocol

/// Offline reader and writer for the detached-screen capture in ProtocolTests.
enum ScreenWire {
    static let crcInitial: UInt16 = 0xEF4A

    static func crcHQX(_ data: Data, initial: UInt16 = crcInitial) -> UInt16 {
        var crc = initial
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                if crc & 0x8000 != 0 {
                    crc = (crc << 1) ^ 0x1021
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }

    struct Envelope: Equatable, Sendable {
        var kind: UInt8
        var source: UInt16
        var destination: UInt16
        var payload: Data

        func encode() throws -> Data {
            var prefix = Data()
            prefix.append(kind)
            prefix.appendLE(source)
            prefix.appendLE(destination)
            let length = UInt32(payload.count).littleEndian
            withUnsafeBytes(of: length) { prefix.append(contentsOf: $0.prefix(3)) }
            var encoded = prefix
            encoded.appendLE(crcHQX(prefix + Data(count: 4)))
            encoded.appendLE(crcHQX(payload))
            encoded.append(payload)
            return encoded
        }
    }

    static func decodeEnvelope(_ data: Data) throws -> Envelope {
        guard data.count >= 12 else { throw LunaProtocolError.malformedFrame }
        let payloadLength = Int(data[5]) | Int(data[6]) << 8 | Int(data[7]) << 16
        guard payloadLength == data.count - 12 else { throw LunaProtocolError.malformedFrame }
        let headerCRC = data.littleEndian(at: 8, as: UInt16.self)
        let payloadCRC = data.littleEndian(at: 10, as: UInt16.self)
        let header = data.prefix(8) + Data(count: 4)
        guard crcHQX(header) == headerCRC, crcHQX(data.suffix(from: 12)) == payloadCRC else {
            throw LunaProtocolError.malformedFrame
        }
        let source = data.littleEndian(at: 1, as: UInt16.self)
        let destination = data.littleEndian(at: 3, as: UInt16.self)
        return Envelope(
            kind: data[0], source: source, destination: destination,
            payload: Data(data[12...]))
    }

    static func kind2Hello(
        flag: UInt8, transaction: UInt32, conversation: UInt32, tail: UInt32
    ) throws -> Data {
        var payload = Data()
        payload.append(flag)
        payload.appendLE(transaction)
        payload.appendLE(conversation)
        payload.appendLE(tail)
        return try Envelope(kind: 2, source: 0x0800, destination: 0, payload: payload).encode()
    }

    struct Kind2: Equatable, Sendable {
        var flag: UInt8
        var transaction: UInt32
        var conversation: UInt32
        var tail: UInt32
    }

    static func decodeKind2(_ envelope: Envelope) throws -> Kind2 {
        guard envelope.kind == 2, envelope.payload.count == 13 else {
            throw LunaProtocolError.malformedFrame
        }
        let payload = envelope.payload
        return Kind2(
            flag: payload[0],
            transaction: payload.littleEndian(at: 1, as: UInt32.self),
            conversation: payload.littleEndian(at: 5, as: UInt32.self),
            tail: payload.littleEndian(at: 9, as: UInt32.self))
    }
}
