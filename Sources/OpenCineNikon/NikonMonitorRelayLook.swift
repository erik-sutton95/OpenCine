import Foundation
import OpenCineMedia

/// Host → viewer (``NikonMonitorRelayProtocol/Kind/look``): the host's monitoring look, so a
/// viewer can show the picture the operator sees.
///
/// Payload: `[4-byte big-endian header length][header JSON][cube bytes]`, the frame payload's
/// layout. Header keys: `builtIn`, the host's built-in look id (absent for an imported cube);
/// `name`, what the viewer shows (absent when the host's LUT is off); `size`, the cube's edge
/// length (absent when no cube follows). The cube is `size³` RGB triplets of float32
/// little-endian in red-fastest order (`index = r + g·size + b·size²`), the `.cube` order.
/// A host sends the cube whenever its LUT is on, built-in looks included, so a viewer whose
/// build lacks that built-in still renders it.
public struct NikonMonitorRelayLook: Equatable, Sendable {
    /// Cube edge lengths a look carries: the range every viewer renderer accepts
    /// (`CIColorCube` and the Android cube textures stop at 64).
    public static let cubeSizeRange = 2...64

    /// The host's LUT is off: viewers that follow it show the ungraded picture.
    public static let off = NikonMonitorRelayLook(header: .init(), cube: nil)

    /// The host's built-in look identifier, nil for an imported cube or when the LUT is off.
    public let builtInID: String?
    /// The look's name as the viewer shows it; nil exactly when the host's LUT is off.
    public let name: String?
    /// The cube the host renders, nil when off.
    public let cube: CubeLUT?

    public var isOff: Bool { name == nil }

    /// A look that is on. A cube larger than ``cubeSizeRange`` is resampled to its top.
    public init(builtInID: String?, name: String, cube: CubeLUT?) {
        self.builtInID = builtInID
        self.name = name
        self.cube = cube.map {
            precondition(
                $0.size >= Self.cubeSizeRange.lowerBound
                    && $0.rgb.count == $0.size * $0.size * $0.size * 3,
                "A look cube needs size³ RGB samples.")
            return $0.size > Self.cubeSizeRange.upperBound
                ? $0.resampled(to: Self.cubeSizeRange.upperBound) : $0
        }
    }

    private init(header: Header, cube: CubeLUT?) {
        builtInID = header.builtIn
        name = header.name
        self.cube = cube
    }

    public enum DecodeError: Error, Equatable, Sendable {
        case truncated
        case malformedHeader
        case unsupportedSize(Int)
        case cubeLengthMismatch(expected: Int, found: Int)
    }

    /// The wire payload. Header keys are sorted, so equal looks encode to equal bytes.
    public func encoded() -> Data {
        let header = Header(
            builtIn: isOff ? nil : builtInID, name: name, size: isOff ? nil : cube?.size)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // A flat struct of optional strings and an integer always encodes.
        let json = (try? encoder.encode(header)) ?? Data("{}".utf8)
        var out = Data(capacity: 4 + json.count + (header.size.map { $0 * $0 * $0 * 12 } ?? 0))
        let length = UInt32(json.count).bigEndian
        withUnsafeBytes(of: length) { out.append(contentsOf: $0) }
        out.append(json)
        if header.size != nil, let cube {
            for sample in cube.rgb {
                let bits = sample.bitPattern.littleEndian
                withUnsafeBytes(of: bits) { out.append(contentsOf: $0) }
            }
        }
        return out
    }

    public static func decode(_ payload: Data) throws -> NikonMonitorRelayLook {
        let bytes = [UInt8](payload)
        guard bytes.count >= 4 else { throw DecodeError.truncated }
        let length =
            Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        guard bytes.count - 4 >= length else { throw DecodeError.truncated }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: Data(bytes[4..<(4 + length)]))
        } catch { throw DecodeError.malformedHeader }
        let body = bytes[(4 + length)...]
        guard header.name != nil else {
            // Off carries nothing else; a stray cube or id means a confused sender.
            guard header.builtIn == nil, header.size == nil, body.isEmpty else {
                throw DecodeError.malformedHeader
            }
            return .off
        }
        guard let size = header.size else {
            guard body.isEmpty else {
                throw DecodeError.cubeLengthMismatch(expected: 0, found: body.count)
            }
            return NikonMonitorRelayLook(header: header, cube: nil)
        }
        guard cubeSizeRange.contains(size) else { throw DecodeError.unsupportedSize(size) }
        let expected = size * size * size * 12
        guard body.count == expected else {
            throw DecodeError.cubeLengthMismatch(expected: expected, found: body.count)
        }
        var rgb = [Float]()
        rgb.reserveCapacity(size * size * size * 3)
        var index = body.startIndex
        while index < body.endIndex {
            let bits =
                UInt32(body[index]) | UInt32(body[index + 1]) << 8 | UInt32(body[index + 2]) << 16
                | UInt32(body[index + 3]) << 24
            rgb.append(Float(bitPattern: bits))
            index += 4
        }
        return NikonMonitorRelayLook(header: header, cube: CubeLUT(size: size, rgb: rgb))
    }

    private struct Header: Codable, Equatable {
        var builtIn: String?
        var name: String?
        var size: Int?
    }
}
