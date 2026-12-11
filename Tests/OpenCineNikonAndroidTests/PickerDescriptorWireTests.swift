// Wire-level proof that picker option lists come from the connected body (#274, #276).
//
// These drive the real facade session over a socket pair against fakes that advertise different
// descriptor enums, and assert both on the option lists that come back and on what reached the
// wire. The pure mapping rules are covered in `PickerOptionPolicyTests`; what is proven here is
// that the session actually asks the body, writes only the exact advertised raw, and; the part
// that matters most next to the #257/#268 work already on this branch; that REBUILDING a list
// never writes anything.

import Foundation
import OpenCineNikon
import Testing

@testable import OpenCineNikonAndroid

struct PickerDescriptorWireTests {
    /// A Z6III-shaped body: both H.265 depths, the body's own release-mode order, no user banks.
    private func z6iii() throws -> FakeZRServer {
        var options = FakeZRServer.Options()
        options.model = "Z6III"
        options.serialNumber = "6300002"
        options.movieFileTypeEnum = [0x0000_0801, 0x0001_0800, 0x0001_0A00]
        options.movieFileTypeRaw = 0x0001_0A00  // currently on H.265 10-bit
        options.stillCaptureModeEnum = [0x0001, 0x8010, 0x0002, 0x8019]
        options.exposureProgramEnum = [0x8010, 0x0002, 0x0004, 0x0003, 0x0001]
        return try FakeZRServer(options: options)
    }

    /// A body WITH user banks, to prove the rule is "what the body says", not "never banks".
    private func bodyWithUserBanks() throws -> FakeZRServer {
        var options = FakeZRServer.Options()
        options.model = "Z8"
        options.serialNumber = "8000003"
        options.exposureProgramEnum = [0x0002, 0x0004, 0x0003, 0x0001, 0x8050, 0x8051, 0x8052]
        return try FakeZRServer(options: options)
    }

    private func connect(to server: FakeZRServer) throws -> PTPIPClientSession {
        try PTPIPClientSession.connect(
            host: "127.0.0.1",
            port: server.port,
            timeoutMilliseconds: 2_000,
            strategy: .savedProfile,
            onPhase: { _, _ in })
    }

    @Test func bothHEVCDepthsReachTheShellBesideTheirCodecRow() throws {
        let server = try z6iii()
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        let controls = session.refreshAndroidPropertySnapshot(.bootstrap).controls
        // One row per family; the two H.265 depths ride beside their row (#276 follow-up).
        #expect(controls.codecs == ["H.264", "H.265"])
        #expect(controls.codec == "H.265")
        #expect(
            controls.codecBitDepths == [
                "H.265\u{1E}8-bit\u{1E}H.265 8-bit",
                "H.265\u{1E}10-bit\u{1E}H.265 10-bit",
            ])
        // And the pair lights the depth the body is actually on.
        #expect(controls.codecBitDepth == "10-bit")
        let wire = AndroidCameraPropertyReadbackWire.encode(
            session.refreshAndroidPropertySnapshot(.bootstrap))
        // SIMULATED actual native readback: this codec could be SDR, HLG or N-Log.
        #expect(!wire.split(separator: "\n").contains { $0.hasPrefix("tone\t") })
    }

    /// A body with per-codec movie tone properties, on H.265 10-bit in N-Log.
    private func toneBody() throws -> FakeZRServer {
        var options = FakeZRServer.Options()
        options.model = "ZR"
        options.serialNumber = "6002199"
        options.movieFileTypeEnum = [0x0031_0C03, 0x0010_0A00, 0x0001_0A00]
        options.movieFileTypeRaw = 0x0001_0A00
        options.descriptorEnumOverrides = [.movieH265ToneMode: [0, 1, 2], .movieProResToneMode: [0, 1]]
        let server = try FakeZRServer(options: options)
        server.setCameraProperty(.movieH265ToneMode, data: Data([1]))
        return server
    }

    @Test func theActiveCodecsTonesReachTheShellAndAToneWritesItsProperty() throws {
        let server = try toneBody()
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        let controls = session.refreshAndroidPropertySnapshot(.bootstrap).controls
        #expect(controls.movieTones == ["SDR", "HLG", "N-Log"])
        #expect(controls.movieToneEditable)
        let wire = AndroidCameraPropertyReadbackWire.encode(
            session.refreshAndroidPropertySnapshot(.bootstrap))
        #expect(wire.contains("options.movieTone\tSDR\u{1F}HLG\u{1F}N-Log"))
        #expect(wire.contains("movieToneEditable\ttrue"))

        try session.applyAndroidControl(.movieTone, label: "HLG")
        let toneWrites = server.receivedPropertyWrites()
            .filter { $0.property == PTPPropertyCode.movieH265ToneMode.rawValue }
            .map(\.data)
        #expect(toneWrites == [Data([2])])
        #expect(throws: (any Error).self) { try session.applyAndroidControl(.movieTone, label: "Log3G10") }
    }

    /// OpenCine #434: the video EV drum is the body's own 0xD1AB list, low to high, and a pick
    /// writes its thousandths; a side that lists nothing gets the body's step ladder.
    @Test func theBodysEVListReachesTheShellAndAPickWritesItsThousandths() throws {
        var options = FakeZRServer.Options()
        options.model = "ZR"
        options.serialNumber = "6002199"
        options.descriptorEnumOverrides = [
            .movieExposureBiasCompensation: [
                3000, 1500, 500, 0, UInt32(UInt16(bitPattern: -500)),
                UInt32(UInt16(bitPattern: -3000)),
            ]
        ]
        let server = try FakeZRServer(options: options)
        defer { server.stop() }
        server.setCameraProperty(
            .movieExposureBiasCompensation, data: Data(ByteCoding.uint16LE(500)))
        let session = try connect(to: server)
        defer { session.disconnect() }

        let readback = session.refreshAndroidPropertySnapshot(.bootstrap)
        #expect(
            readback.controls.exposureCompensations
                == ["\u{2212}3.0", "\u{2212}0.5", "0.0", "+0.5", "+1.5", "+3.0"])
        // The photo property lists nothing here: its thirds ladder, +5 to -5.
        #expect(readback.controls.stillExposureCompensations.count == 31)
        let wire = AndroidCameraPropertyReadbackWire.encode(
            session.refreshAndroidPropertySnapshot(.bootstrap))
        #expect(
            wire.contains(
                "options.exposureCompensation\t\u{2212}3.0\u{1F}\u{2212}0.5\u{1F}0.0\u{1F}+0.5"))

        try session.applyAndroidControl(.exposureCompensation, label: "+1.5")
        let writes = server.receivedPropertyWrites()
            .filter { $0.property == PTPPropertyCode.movieExposureBiasCompensation.rawValue }
            .map(\.data)
        #expect(writes == [Data(ByteCoding.uint16LE(1500))])
    }

    /// OpenCine #433: a Z9 reaches its own ISO range in video and photo instead of the ZR ladder,
    /// and a pick writes the codec's ISO property.
    @Test func theBodysISOListsReachTheShell() throws {
        var options = FakeZRServer.Options()
        options.model = "Z 9"
        options.movieFileTypeRaw = 0x0001_0A01
        options.descriptorEnumOverrides = [
            .movieExposureIndex: [102_400, 64, 800, 25_600, 64],
            .exposureIndexEx: [32, 100, 102_400],
        ]
        let server = try FakeZRServer(options: options)
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        let readback = session.refreshAndroidPropertySnapshot(.bootstrap)
        #expect(readback.controls.isoValues == ["64", "800", "25600", "102400"])
        #expect(readback.controls.stillIsoValues == ["32", "100", "102400"])
        let wire = AndroidCameraPropertyReadbackWire.encode(readback)
        #expect(wire.contains("options.iso\t64\u{1F}800\u{1F}25600\u{1F}102400"))
        #expect(wire.contains("options.stillIso\t32\u{1F}100\u{1F}102400"))

        try session.applyAndroidControl(.iso, label: "64")
        let writes = server.receivedPropertyWrites()
            .filter { $0.property == PTPPropertyCode.movieExposureIndex.rawValue }
            .map(\.data)
        #expect(writes == [Data(ByteCoding.uint32LE(64))])
    }

    /// OpenCine #433: a codec change lists other ISO values, and the readback that saw the change
    /// already carries them.
    @Test func aCodecChangeRereadsTheISOList() throws {
        var options = FakeZRServer.Options()
        options.model = "Z 9"
        options.movieFileTypeRaw = 0x0001_0A01
        options.descriptorEnumOverrides = [.movieExposureIndex: [100, 800, 25_600]]
        options.descriptorEnumOverridesAfterFirstRead = [.movieExposureIndex: [800, 1_600, 25_600]]
        let server = try FakeZRServer(options: options)
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        #expect(
            session.refreshAndroidPropertySnapshot(.bootstrap).controls.isoValues
                == ["100", "800", "25600"])
        server.setCameraProperty(.movieFileType, data: Data(ByteCoding.uint32LE(0x0002_0C02)))
        let changed = session.refreshAndroidPropertySnapshot(
            .propertyChanged(PTPPropertyCode.movieFileType.rawValue))
        #expect(changed.controls.isoValues == ["800", "1600", "25600"])
    }

    /// OpenCine #433: in R3D NE the body describes only its active base circuit, so the drum takes
    /// that list while it fits the circuit and the circuit ladder otherwise.
    @Test func aZRR3DDrumTakesItsActiveCircuitsList() throws {
        let sixthSteps: [UInt32] = [1_600, 1_800, 2_000, 2_200, 2_500, 6_400, 12_800, 25_600]
        var options = FakeZRServer.Options()
        options.descriptorEnumOverrides = [.movieISOSensitivity: sixthSteps]
        options.descriptorEnumOverridesAfterFirstRead = [.movieISOSensitivity: [200, 400, 800]]
        let server = try FakeZRServer(options: options)
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        let high = session.refreshAndroidPropertySnapshot(.bootstrap).controls
        #expect(high.codec == "R3D NE")
        #expect(high.isoValues == sixthSteps.map(String.init))
        // A low-circuit list while the body still reports the high base is stale.
        let stale = session.refreshAndroidPropertySnapshot(.bootstrap).controls
        #expect(stale.isoValues == ISOPickerPolicy.highBaseOptions)
    }

    @Test func r3dReportsItsFixedToneAndRefusesAToneWrite() throws {
        let server = try toneBody()
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }
        _ = session.refreshAndroidPropertySnapshot(.bootstrap)
        try session.applyControl(.codec, label: "R3D NE")
        let controls = session.refreshAndroidPropertySnapshot(.bootstrap).controls
        #expect(controls.movieTones == ["Log3G10"])
        #expect(controls.movieTone == "Log3G10")
        #expect(!controls.movieToneEditable)
        #expect(throws: (any Error).self) { try session.applyAndroidControl(.movieTone, label: "SDR") }
    }

    @Test func pickingTenBitPutsTheAdvertisedTenBitValueOnTheWire() throws {
        let server = try z6iii()
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }
        _ = session.refreshAndroidPropertySnapshot(.bootstrap)

        // Leave H.265, then come back to it; the exact reported sequence.
        try session.applyControl(.codec, label: "H.264")
        try session.applyControl(.codec, label: "H.265 10-bit")

        let codecWrites = server.receivedPropertyWrites()
            .filter { $0.property == PTPPropertyCode.movieFileType.rawValue }
            .map { ByteCoding.readUInt32LE(Array($0.data), at: 0) }
        #expect(codecWrites == [0x0000_0801, 0x0001_0A00])

        // Authoritative readback keeps it at 10-bit, and reopening the picker lands on the same
        // row with the same depth lit. The old collapse landed here on 8-bit.
        let controls = session.refreshAndroidPropertySnapshot(.bootstrap).controls
        #expect(controls.codec == "H.265")
        #expect(controls.codecBitDepth == "10-bit")
    }

    @Test func settlingTheDrumOnACodecRowKeepsTheDepthTheBodyIsOn() throws {
        let server = try z6iii()
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }
        _ = session.refreshAndroidPropertySnapshot(.bootstrap)

        // H.264 is 8-bit here, so returning to the H.265 ROW records 8-bit; only the depth
        // button moves it to 10. The row must never snap to the first advertised variant.
        try session.applyControl(.codec, label: "H.264")
        try session.applyControl(.codec, label: "H.265")
        #expect(
            session.refreshAndroidPropertySnapshot(.bootstrap).controls.codecBitDepth == "8-bit")

        try session.applyControl(.codec, label: "H.265 10-bit")
        #expect(
            session.refreshAndroidPropertySnapshot(.bootstrap).controls.codecBitDepth == "10-bit")
    }

    @Test func aCodecLabelTheBodyNeverAdvertisedIsRefusedRatherThanGuessed() throws {
        let server = try z6iii()
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }
        _ = session.refreshAndroidPropertySnapshot(.bootstrap)
        let baseline = server.receivedPropertyWrites().count

        // A depth this body does not offer for that codec, and a codec it does not have at all.
        for label in ["H.265 12-bit", "ProRes 422 HQ"] {
            #expect(throws: (any Error).self) {
                try session.applyControl(.codec, label: label)
            }
        }
        #expect(server.receivedPropertyWrites().count == baseline)
    }

    @Test func theBodysDriveOrderAndProgramSetSurviveToTheShell() throws {
        let server = try z6iii()
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        let controls = session.refreshAndroidPropertySnapshot(.bootstrap).controls
        #expect(
            controls.driveModes
                == ["Single", "Continuous L", "Continuous H", "Continuous H+"])
        #expect(controls.exposureModes == ["Auto", "P", "S", "A", "M"])
        #expect(!controls.exposureModes.contains { $0.hasPrefix("U") })
    }

    @Test func aBodyWithUserBanksStillAdvertisesThem() throws {
        let server = try bodyWithUserBanks()
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        let controls = session.refreshAndroidPropertySnapshot(.bootstrap).controls
        #expect(controls.exposureModes == ["P", "S", "A", "M", "U1", "U2", "U3"])
    }

    @Test func rebuildingEveryOptionListWritesNothingToTheBody() throws {
        // The guard that matters next to #257/#268: a descriptor refresh reshapes option lists,
        // and the shells re-resolve an open picker's centred row against the new list. That is
        // the LIST moving, not the operator. Repeated full rebuilds must stay read-only.
        let server = try z6iii()
        defer { server.stop() }
        let session = try connect(to: server)
        defer { session.disconnect() }

        for _ in 0..<4 {
            let controls = session.refreshAndroidPropertySnapshot(.bootstrap).controls
            #expect(!controls.codecs.isEmpty)
        }
        #expect(server.receivedPropertyWrites().isEmpty)
    }

    @Test func swappingBodiesRebuildsTheListsAndWritesNothingToEither() throws {
        // Camera replacement: no list, and no write, may carry from one body to the next.
        let z6 = try z6iii()
        defer { z6.stop() }
        let firstSession = try connect(to: z6)
        let first = firstSession.refreshAndroidPropertySnapshot(.bootstrap).controls
        firstSession.disconnect()
        #expect(first.codecs.contains("H.265"))
        #expect(first.codecBitDepths.contains { $0.hasSuffix("H.265 10-bit") })
        #expect(z6.receivedPropertyWrites().isEmpty)

        let zr = try FakeZRServer()  // default fixture: RAW-first ZR codec set, no banks
        defer { zr.stop() }
        let secondSession = try connect(to: zr)
        defer { secondSession.disconnect() }
        let second = secondSession.refreshAndroidPropertySnapshot(.bootstrap).controls

        // The second body's lists are its own; nothing of the Z6III's survives, including the
        // depth pair, which this body never earns.
        #expect(second.codecBitDepths.isEmpty)
        #expect(second.codecs != first.codecs)
        #expect(zr.receivedPropertyWrites().isEmpty)
    }
}
