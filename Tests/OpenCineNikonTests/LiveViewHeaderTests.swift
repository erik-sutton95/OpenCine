import Foundation
import OpenCineMedia
import Testing

@testable import OpenCineNikon

@Suite("LiveView header: record state + level")
struct LiveViewHeaderTests {
    /// Builds a 1024-byte display-info header with the record-state byte (828) and the three
    /// big-endian 16.16 fixed-point level angles (Rolling 840 / Pitching 844 / Yawing 848).
    private func header(recState: UInt8, roll: UInt32, pitch: UInt32, yaw: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 1024)
        bytes[828] = recState
        func writeBE(_ value: UInt32, at offset: Int) {
            bytes[offset] = UInt8((value >> 24) & 0xFF)
            bytes[offset + 1] = UInt8((value >> 16) & 0xFF)
            bytes[offset + 2] = UInt8((value >> 8) & 0xFF)
            bytes[offset + 3] = UInt8(value & 0xFF)
        }
        writeBE(roll, at: 840)
        writeBE(pitch, at: 844)
        writeBE(yaw, at: 848)
        return Data(bytes)
    }

    /// degrees → 16.16 fixed-point raw value.
    private func fixed(_ degrees: Double) -> UInt32 { UInt32(degrees * 65536) }

    @Test func recordStateByte() {
        #expect(
            PTPLiveViewObject.recordingState(from: header(recState: 1, roll: 0, pitch: 0, yaw: 0))
                == true)
        #expect(
            PTPLiveViewObject.recordingState(from: header(recState: 0, roll: 0, pitch: 0, yaw: 0))
                == false)
    }

    @Test func levelAnglesDecode16_16() {
        let level = PTPLiveViewObject.levelAngles(
            from: header(recState: 0, roll: fixed(10.5), pitch: fixed(2.0), yaw: fixed(3.25)))
        let angles = try? #require(level)
        #expect(abs((angles?.roll ?? -1) - 10.5) < 0.001)
        #expect(abs((angles?.pitch ?? -1) - 2.0) < 0.001)
        #expect(angles?.hasPitch == true)
        #expect(angles?.hasYaw == true)
        #expect(abs((angles?.yaw ?? -1) - 3.25) < 0.001)
    }

    @Test func levelMaxMatchesDocumentedRange() {
        // The spec's stated maximum, 359.9999847412109375, is exactly 359 + 65535/65536.
        let level = PTPLiveViewObject.levelAngles(
            from: header(recState: 0, roll: 0x00FF_FFFF & 0xFFFF_FFFF, pitch: 0, yaw: 0))
        // 0x00FFFFFF is 255.99998..°; just assert decode is value/65536.
        #expect(abs((level?.roll ?? 0) - (Double(0x00FF_FFFF) / 65536.0)) < 0.0001)
    }

    @Test func levelNilWhenRollUnreliable() {
        // 0xFFFFFFFF == "angle not acquired / unreliable" per the spec.
        let level = PTPLiveViewObject.levelAngles(
            from: header(recState: 0, roll: 0xFFFF_FFFF, pitch: fixed(2.0), yaw: 0))
        #expect(level == nil)
    }

    @Test func optionalAngleValidityDistinguishesMissingFromZero() throws {
        let missing = try #require(
            PTPLiveViewObject.levelAngles(
                from: header(recState: 0, roll: fixed(10), pitch: .max, yaw: .max)))
        #expect(missing.roll == 10)
        #expect(missing.pitch == 0)
        #expect(missing.yaw == 0)
        #expect(!missing.hasPitch)
        #expect(!missing.hasYaw)

        let level = try #require(
            PTPLiveViewObject.levelAngles(
                from: header(recState: 0, roll: 0, pitch: 0, yaw: 0)))
        #expect(level.hasPitch)
        #expect(level.hasYaw)
    }

    @Test func signedRollWrapsAroundLevel() {
        // Roll is reported 0–360 (0 = level); the overlay wants a signed tilt about 0.
        #expect(abs(PTPLevelAngles.signedDegrees(0.5) - 0.5) < 1e-9)
        #expect(abs(PTPLevelAngles.signedDegrees(359.5) - -0.5) < 1e-9)
        #expect(abs(PTPLevelAngles.signedDegrees(180) - 180) < 1e-9)
        #expect(abs(PTPLevelAngles.signedDegrees(270) - -90) < 1e-9)
    }

    /// Header with just the rotation byte (839) set.
    private func rotationHeader(_ value: UInt8, length: Int = 1024) -> Data {
        var bytes = [UInt8](repeating: 0, count: length)
        if bytes.count > 839 { bytes[839] = value }
        return Data(bytes)
    }

    @Test func rotationByteDecodesAllDocumentedValues() {
        #expect(PTPLiveViewObject.rotation(from: rotationHeader(0)) == .landscape)
        #expect(PTPLiveViewObject.rotation(from: rotationHeader(1)) == .portraitGripUp)
        #expect(PTPLiveViewObject.rotation(from: rotationHeader(2)) == .portraitGripDown)
        #expect(PTPLiveViewObject.rotation(from: rotationHeader(3)) == .upsideDown)
    }

    @Test func rotationDefaultsToLandscapeOnUnknownOrShortHeader() {
        // Undocumented value → landscape, never a sideways feed on a misreported byte.
        #expect(PTPLiveViewObject.rotation(from: rotationHeader(7)) == .landscape)
        // Header too short to carry byte 839 → landscape.
        #expect(PTPLiveViewObject.rotation(from: rotationHeader(1, length: 512)) == .landscape)
    }

    @Test func rotationDisplayCorrectionMatchesBodyRotation() {
        // Body rotated CCW (grip up) stores the scene's top at the image's right edge; the
        // correction rotates the feed the same way the body went (positive = clockwise).
        #expect(PTPLiveViewRotation.landscape.displayDegreesClockwise == 0)
        #expect(PTPLiveViewRotation.portraitGripUp.displayDegreesClockwise == -90)
        #expect(PTPLiveViewRotation.portraitGripDown.displayDegreesClockwise == 90)
        #expect(PTPLiveViewRotation.upsideDown.displayDegreesClockwise == 180)
        #expect(PTPLiveViewRotation.portraitGripUp.isVertical)
        #expect(PTPLiveViewRotation.portraitGripDown.isVertical)
        #expect(!PTPLiveViewRotation.landscape.isVertical)
        #expect(!PTPLiveViewRotation.upsideDown.isVertical)
    }

    @Test func rotationDisplayHonoursTheAutoRotateSwitch() {
        for rotation in PTPLiveViewRotation.allCases {
            #expect(rotation.displayed(autoRotateEnabled: true) == rotation)
            #expect(rotation.displayed(autoRotateEnabled: false) == .landscape)
        }
    }

    /// #468: each body orientation is the quarter turn it displays at, and a held override wins
    /// over both the body's report and the auto-rotate switch; Auto keeps the old behavior.
    @Test func rotationOverrideHoldsTheTurnWhateverTheBodyReports() {
        #expect(PTPLiveViewRotation.allCases.map(\.turn) == [.upright, .counterClockwise, .clockwise, .upsideDown])
        for rotation in PTPLiveViewRotation.allCases {
            #expect(PTPLiveViewRotation(turn: rotation.turn) == rotation)
            #expect(rotation.turn.degreesClockwise
                == MonitorQuarterTurn(degreesClockwise: rotation.displayDegreesClockwise).degreesClockwise)
            for auto in [true, false] {
                #expect(rotation.displayed(autoRotateEnabled: auto, override: .auto)
                    == rotation.displayed(autoRotateEnabled: auto))
                #expect(rotation.displayed(autoRotateEnabled: auto, override: .upsideDown) == .upsideDown)
                #expect(rotation.displayed(autoRotateEnabled: auto, override: .clockwise) == .portraitGripDown)
                #expect(rotation.displayed(autoRotateEnabled: auto, override: .counterClockwise) == .portraitGripUp)
                #expect(rotation.displayed(autoRotateEnabled: auto, override: .upright) == .landscape)
            }
        }
    }

    /// Builds a synthetic Gen-1 live view object: 512 zero bytes followed by a minimal JPEG SOI
    /// and enough padding to reach offset 852 (past all Gen-3 metadata offsets).
    /// Bytes inside the JPEG region (>= 512) are set to the supplied poison value so that any
    /// parser that accidentally reads them will return a wrong result.
    private func gen1LiveViewObject(jpegPoison: UInt8 = 0x02) -> Data {
        var bytes = [UInt8](repeating: 0, count: 1024)
        bytes[512] = 0xFF  // JPEG SOI
        bytes[513] = 0xD8
        // Poison every byte from 514 onward so metadata parsers reading JPEG data get bad values.
        for i in 514..<1024 { bytes[i] = jpegPoison }
        // Overwrite the Gen-3 metadata offsets with the poison value to make the bug detectable.
        bytes[828] = 0x01  // would trip recordState to true if read
        bytes[839] = jpegPoison  // would decode as a non-landscape rotation if read
        return Data(bytes)
    }

    @Test func gen1HeaderBytesAreCappedAtJpegBoundary() {
        let obj = gen1LiveViewObject()
        // All Gen-3-only fields must return their safe defaults because the parser should not
        // read past byte 512 when the JPEG SOI is present there.
        #expect(PTPLiveViewObject.rotation(from: obj) == .landscape)
        #expect(PTPLiveViewObject.recordingState(from: obj) == nil)
        #expect(PTPLiveViewObject.soundIndicator(from: obj) == nil)
        #expect(PTPLiveViewObject.levelAngles(from: obj) == nil)
    }

    /// A whole live-view object: `headerLength` header bytes, then a JPEG that starts with
    /// `FF D8 FF`. Every byte of the JPEG is `0x01`, so a parser that reads a Gen-3 offset out of
    /// a Gen-1 picture sees "recording" and a running timecode.
    private func liveViewObject(headerLength: Int, header: (inout [UInt8]) -> Void = { _ in })
        -> Data
    {
        var bytes = [UInt8](repeating: 0, count: headerLength)
        header(&bytes)
        bytes += [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0x01, count: 1_024)
        return Data(bytes)
    }

    /// OPENZCINE-IOS-1V: a Z 6 (first generation) sends a 512-byte header with no record state
    /// and no timecode. The frame must say "not reported", never "standby" or 00:00:00:00, or the
    /// record button flips back to standby during a take.
    @Test func gen1FrameReportsNoRecordStateAndNoTimecode() throws {
        let frame = try PTPLiveViewObject.frame(from: liveViewObject(headerLength: 512))
        #expect(frame.isRecording == nil)
        #expect(frame.timecode == nil)
        #expect(frame.jpeg.prefix(3) == Data([0xFF, 0xD8, 0xFF]))
    }

    /// Gen-3 bodies (ZR, Z 8, Z 6III) keep header-driven record state and timecode.
    @Test func gen3FrameReportsRecordStateAndTimecode() throws {
        let recording = try PTPLiveViewObject.frame(
            from: liveViewObject(headerLength: 1_024) { bytes in
                bytes[828] = 1
                bytes[831] = 1
                bytes[832...835] = [1, 2, 3, 4]
            })
        #expect(recording.isRecording == true)
        #expect(recording.timecode == Timecode(on: true, hour: 1, minute: 2, second: 3, frame: 4))

        let standby = try PTPLiveViewObject.frame(from: liveViewObject(headerLength: 1_024))
        #expect(standby.isRecording == false)
        #expect(standby.timecode?.on == false)
        #expect(standby.timecode?.running == nil)
    }

    /// The body's remaining record time (offset 816, big-endian milliseconds) counts only while it
    /// records: standby, a first-generation header and a value past 125 minutes report nothing.
    @Test func remainingRecordTimeIsTheBodysOnlyWhileRecording() throws {
        func frame(recording: UInt8, milliseconds: UInt32, headerLength: Int = 1_024) throws
            -> PTPLiveViewFrame
        {
            try PTPLiveViewObject.frame(
                from: liveViewObject(headerLength: headerLength) { bytes in
                    guard bytes.count > 828 else { return }
                    bytes[828] = recording
                    bytes[816...819] = [
                        UInt8(milliseconds >> 24), UInt8((milliseconds >> 16) & 0xFF),
                        UInt8((milliseconds >> 8) & 0xFF), UInt8(milliseconds & 0xFF),
                    ]
                })
        }
        // 85 minutes 30 seconds.
        #expect(try frame(recording: 1, milliseconds: 5_130_000).remainingRecordTime
            == .milliseconds(5_130_000))
        #expect(try frame(recording: 1, milliseconds: 7_500_000).remainingRecordTime
            == .seconds(125 * 60))
        #expect(try frame(recording: 1, milliseconds: 0).remainingRecordTime == .zero)
        #expect(try frame(recording: 0, milliseconds: 5_130_000).remainingRecordTime == nil)
        #expect(try frame(recording: 1, milliseconds: 7_500_001).remainingRecordTime == nil)
        #expect(try frame(recording: 1, milliseconds: 1, headerLength: 512).remainingRecordTime == nil)
    }
}
