import Foundation
import OpenCineMedia
import OpenCineNikon
import Testing

@Suite struct NikonMonitorRelayLookTests {
    /// The cross-platform vector: the Kotlin `MonitorRelayWireLookTest` decodes these exact bytes.
    /// Header `{"builtIn":"Mono","name":"Mono","size":2}`, then 24 float32 LE samples i/23.
    static let vector: Data = {
        let header = Data(#"{"builtIn":"Mono","name":"Mono","size":2}"#.utf8)
        var out = Data([0, 0, 0, UInt8(header.count)])
        out.append(header)
        for index in 0..<24 {
            let bits = (Float(index) / 23).bitPattern.littleEndian
            withUnsafeBytes(of: bits) { out.append(contentsOf: $0) }
        }
        return out
    }()

    @Test func revisionOneAddsTheLookKindWithoutChangingTheVersion() {
        #expect(NikonMonitorRelayProtocol.version == 2)
        #expect(NikonMonitorRelayProtocol.revision == 1)
        #expect(NikonMonitorRelayProtocol.lookRevision == 1)
        #expect(NikonMonitorRelayProtocol.Kind.look.rawValue == 0x06)
        #expect(
            NikonMonitorRelayProtocol.messageKinds
                == [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x10, 0x11, 0x12])
    }

    @Test func helloRevisionIsOptionalBothWays() throws {
        let old = try JSONDecoder().decode(
            NikonMonitorRelayHello.self,
            from: Data(#"{"version":2,"hostName":"Old","cameraName":"Z 6III"}"#.utf8))
        #expect(old.revision == nil)
        let silent = try JSONEncoder().encode(
            NikonMonitorRelayHello(version: 2, hostName: "Old", cameraName: nil))
        #expect(!String(decoding: silent, as: UTF8.self).contains("revision"))
        let declared = try JSONDecoder().decode(
            NikonMonitorRelayHello.self,
            from: JSONEncoder().encode(
                NikonMonitorRelayHello(version: 2, hostName: "New", cameraName: nil, revision: 1)))
        #expect(declared.revision == 1)
    }

    @Test func pinnedVectorDecodesToTheBuiltInLookAndItsCube() throws {
        let look = try NikonMonitorRelayLook.decode(Self.vector)
        #expect(look.builtInID == "Mono" && look.name == "Mono" && !look.isOff)
        let cube = try #require(look.cube)
        #expect(cube.size == 2)
        #expect(cube.rgb == (0..<24).map { Float($0) / 23 })
        #expect(look.encoded() == Self.vector)
    }

    @Test func offAndCustomLooksRoundTrip() throws {
        let off = NikonMonitorRelayLook.off.encoded()
        #expect(String(decoding: off.dropFirst(4), as: UTF8.self) == "{}")
        #expect(try NikonMonitorRelayLook.decode(off) == .off)

        let rgb = (0..<(3 * 27)).map { Float($0) / 80 }
        let custom = NikonMonitorRelayLook(
            builtInID: nil, name: "Show LUT", cube: CubeLUT(size: 3, rgb: rgb))
        let decoded = try NikonMonitorRelayLook.decode(custom.encoded())
        #expect(decoded == custom && decoded.builtInID == nil && decoded.cube?.rgb == rgb)

        let nameOnly = NikonMonitorRelayLook(builtInID: "N-Log→709", name: "N-Log→709", cube: nil)
        #expect(try NikonMonitorRelayLook.decode(nameOnly.encoded()) == nameOnly)
    }

    @Test func oversizedCubeIsResampledToTheRendererLimit() {
        let size = 65
        let rgb = [Float](repeating: 0.5, count: size * size * size * 3)
        let look = NikonMonitorRelayLook(
            builtInID: nil, name: "Big", cube: CubeLUT(size: size, rgb: rgb))
        #expect(look.cube?.size == 64)
    }

    @Test func malformedPayloadsAreRefused() {
        let header = Data(#"{"name":"X","size":2}"#.utf8)
        func payload(_ header: Data, cubeBytes: Int) -> Data {
            var out = Data([0, 0, 0, UInt8(header.count)])
            out.append(header)
            out.append(Data(count: cubeBytes))
            return out
        }
        #expect(throws: NikonMonitorRelayLook.DecodeError.truncated) {
            try NikonMonitorRelayLook.decode(Data([0, 0]))
        }
        #expect(throws: NikonMonitorRelayLook.DecodeError.truncated) {
            try NikonMonitorRelayLook.decode(Data([0, 0, 0, 9, 1]))
        }
        #expect(throws: NikonMonitorRelayLook.DecodeError.malformedHeader) {
            try NikonMonitorRelayLook.decode(payload(Data("nope".utf8), cubeBytes: 0))
        }
        #expect(throws: NikonMonitorRelayLook.DecodeError.cubeLengthMismatch(expected: 96, found: 95)) {
            try NikonMonitorRelayLook.decode(payload(header, cubeBytes: 95))
        }
        #expect(throws: NikonMonitorRelayLook.DecodeError.unsupportedSize(65)) {
            try NikonMonitorRelayLook.decode(
                payload(Data(#"{"name":"X","size":65}"#.utf8), cubeBytes: 0))
        }
        #expect(throws: NikonMonitorRelayLook.DecodeError.malformedHeader) {
            try NikonMonitorRelayLook.decode(payload(Data(#"{"size":2}"#.utf8), cubeBytes: 96))
        }
        #expect(throws: NikonMonitorRelayLook.DecodeError.cubeLengthMismatch(expected: 0, found: 4)) {
            try NikonMonitorRelayLook.decode(payload(Data(#"{"name":"X"}"#.utf8), cubeBytes: 4))
        }
    }
}
