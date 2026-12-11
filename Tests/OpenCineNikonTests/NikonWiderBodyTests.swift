import Foundation
import Testing

@testable import OpenCineNikon

/// #452: older Z bodies, the Z5IIC and the AF-area values they report (Nikon MTP spec, Z 5, Z 6,
/// Z 7, Z 50, Z 6II, Z 5IIC).
@Suite struct NikonWiderBodyTests {
    @Test func secondGenerationPeopleAndAnimalAreasDecodeAndEncode() {
        let values: [(UInt16, String)] = [
            (0x801A, "Wide-L (people)"), (0x801B, "Wide-L (animal)"),
            (0x8020, "Auto (people)"), (0x8021, "Auto (animal)"),
        ]
        for (raw, label) in values {
            #expect(PTPCameraPropertyDecoders.movieFocusArea(raw) == label)
            #expect(PTPCameraPropertyDecoders.stillFocusArea(raw) == label)
            #expect(PTPCameraPropertyDecoders.movieFocusAreaCode(for: label) == raw)
            #expect(PTPCameraPropertyDecoders.stillFocusAreaCode(for: label) == raw)
        }
        // Subject tracking keeps its name: it is not subject detection (#274).
        #expect(PTPCameraPropertyDecoders.movieFocusArea(0x8033) == "Subject tracking")
    }

    @Test func thePhotoFallbackOffersTheCustomWideAreas() {
        let options = StillPickerLadders.focusAreaOptions
        #expect(options.contains("Wide-C1"))
        #expect(options.contains("Wide-C2"))
        for label in options {
            #expect(PTPCameraPropertyDecoders.stillFocusAreaCode(for: label) != nil, "\(label)")
        }
    }

    @Test func firstGenerationStillsAFAreaReadsAndWritesTheStandardProperty() throws {
        #expect(PTPPropertyCode.focusMeteringMode.rawValue == 0x501C)
        let gen1 = PTPCameraPropertySnapshot()
            .applying(property: .liveViewSelector, data: Data([0]))
            .applying(property: .focusMeteringMode, data: Data(ByteCoding.uint16LE(0x0002)))
        #expect(gen1.focusArea == "Dynamic")
        #expect(gen1.stillFocusAreaProperty == .focusMeteringMode)
        let write = try #require(
            PTPCameraPropertyWrite.request(control: .stillFocusArea, label: "Pinpoint", snapshot: gen1))
        #expect(write.property == .focusMeteringMode)
        #expect(write.data == Data(ByteCoding.uint16LE(0x8017)))
        #expect(
            PTPCameraPropertyWrite.requests(control: .stillFocusArea, label: "Dynamic", snapshot: gen1)
                == [
                    PTPCameraPropertyWrite(
                        property: .focusMeteringMode, data: Data(ByteCoding.uint16LE(0x0002)))
                ])

        // Later bodies keep the vendor property.
        let gen3 = PTPCameraPropertySnapshot()
            .applying(property: .stillFocusMeteringMode, data: Data(ByteCoding.uint16LE(0x8018)))
        #expect(gen3.focusArea == "Wide-S")
        #expect(gen3.stillFocusAreaProperty == .stillFocusMeteringMode)
        #expect(
            PTPCameraPropertyWrite.request(control: .stillFocusArea, label: "Pinpoint", snapshot: gen3)?
                .property == .stillFocusMeteringMode)
        #expect(StillCapturePolicy.photoMonitorPollOrder.contains(.focusMeteringMode))
    }

    @Test func firstGenerationFallbackCarriesRecordAndFocusOperations() {
        // StartMovieRecord, EndMovieRecord, AfDrive, MfDrive, ChangeAfArea, AfDriveCancel.
        for op: UInt16 in [0x920A, 0x920B, 0x90C1, 0x9204, 0x9205, 0x9206] {
            #expect(ZCameraOperationPolicy.generation1FallbackOperations.contains(op))
        }
    }

    @Test func theZ5IICIsItsOwnBody() {
        let z5iic = ZCameraBodyGeneration.matchedToken(fromCameraName: "NIKON DSC Z5_2C")
        #expect(z5iic?.token == "Z5IIC")
        #expect(z5iic?.generation == .three)
        #expect(ZCameraBodyGeneration.matchedToken(fromCameraName: "Z5_2C")?.token == "Z5IIC")
        #expect(ZCameraBodyGeneration.matchedToken(fromCameraName: "NIKON DSC Z5_2")?.token == "Z5II")
    }

    // MARK: - First-generation live-view header (version 1.0, 512 bytes)

    /// A version 1.0 header (512 bytes) followed by a JPEG whose bytes are all `0x01`.
    private func gen1Object(_ fill: (inout [UInt8]) -> Void) -> Data {
        var header = [UInt8](repeating: 0, count: 512)
        header[0...3] = [0x00, 0x01, 0x00, 0x00]  // major 1, minor 0
        fill(&header)
        return Data(header + [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0x01, count: 1_024))
    }

    private func be32(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)]
    }

    @Test func aVersionOneHeaderCarriesTheMonitorFields() throws {
        let object = gen1Object { header in
            header[384...387] = ArraySlice(be32(600_000))  // ten minutes left
            header[388...391] = [9, 8, 7, 20]  // peaks L/R, current L/R (20 clamps to 14)
            header[392] = 1  // recording
            header[395] = 1  // timecode on
            header[396...399] = [1, 2, 3, 4]
            header[403] = 2  // rotate clockwise
            header[404...407] = ArraySlice(be32(UInt32(5 * 65_536)))
            header[408...411] = ArraySlice(be32(UInt32(bitPattern: -163_840)))
            header[412...415] = [0xFF, 0xFF, 0xFF, 0xFF]
        }
        let frame = try PTPLiveViewObject.frame(from: object)
        #expect(frame.isRecording == true)
        #expect(frame.timecode == Timecode(on: true, hour: 1, minute: 2, second: 3, frame: 4))
        #expect(frame.remainingRecordTime == .seconds(600))
        #expect(
            frame.sound
                == PTPLiveViewSoundIndicator(peakLeft: 9, peakRight: 8, currentLeft: 7, currentRight: 14))
        #expect(frame.rotation == .portraitGripDown)
        #expect(frame.level?.roll == 5)
        #expect(frame.level?.pitch == -2.5)
        #expect(frame.level?.hasYaw == false)
        #expect(frame.jpeg.prefix(3) == Data([0xFF, 0xD8, 0xFF]))
    }

    @Test func aVersionOneHeaderInStandbyHasNoRemainingTimeAndAZ50HasNoTimecode() throws {
        // Z 50: the timecode bytes are reserved and fixed at zero.
        let standby = try PTPLiveViewObject.frame(from: gen1Object { $0[384...387] = [0, 0, 0x27, 0x10] })
        #expect(standby.isRecording == false)
        #expect(standby.remainingRecordTime == nil)
        #expect(standby.timecode?.on == false)
        #expect(standby.rotation == .landscape)
    }
}
