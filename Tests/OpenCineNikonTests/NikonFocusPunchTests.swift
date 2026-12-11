import Foundation
import Testing

@testable import OpenCineNikon

@Suite("Focus Punch: the camera magnifier")
struct NikonFocusPunchTests {
    @Test func theZRLadderReadsAsMagnifications() {
        let ladder = NikonFocusPunch.ladder(descriptorValues: [0, 300, 600, 1_200, 2_400])
        #expect(ladder.map(\.label) == ["Off", "50%", "100%", "200%", "400%"])
        #expect(ladder.map(\.zoomArea) == [0, 2_400, 1_200, 600, 300])
    }

    /// The Z6III descriptor lists monitor and EVF values; a value for the other display lands on
    /// the same magnification, so the ladder keeps the first one per magnification.
    @Test func aTwoDisplayDescriptorKeepsOneValuePerMagnification() {
        let ladder = NikonFocusPunch.ladder(
            descriptorValues: [0, 512, 800, 1_024, 1_600, 2_048, 3_200])
        #expect(ladder.map(\.label) == ["Off", "50%", "100%", "200%"])
        #expect(ladder.map(\.zoomArea) == [0, 2_048, 1_024, 512])
    }

    @Test func valuesNoSpecListsAreLeftOutAndNoneMeansNoPunch() {
        #expect(NikonFocusPunch.ladder(descriptorValues: [0, 1_456, 70_000]).isEmpty)
        #expect(NikonFocusPunch.ladder(descriptorValues: []).isEmpty)
        #expect(
            NikonFocusPunch.ladder(descriptorValues: [0, 1_456, 720]).map(\.label)
                == ["Off", "100%"])
    }

    @Test func writesTheZoomAreaAsUInt16() {
        let ladder = NikonFocusPunch.ladder(descriptorValues: [0, 300, 600, 1_200, 2_400])
        let step = try? #require(NikonFocusPunch.step(label: "200%", in: ladder))
        let write = step.map(NikonFocusPunch.write)
        #expect(write?.property == .liveViewZoomArea)
        #expect(write?.data == Data([0x58, 0x02]))
        #expect(NikonFocusPunch.exitWrite.data == Data([0, 0]))
        #expect(NikonFocusPunch.step(label: "800%", in: ladder) == nil)
    }

    @Test func theReadbackNamesTheMagnification() {
        let snapshot = PTPCameraPropertySnapshot()
        let punched = snapshot.applying(property: .liveViewZoomArea, data: Data([0xB0, 0x04]))
        #expect(punched.focusPunch == "100%")
        #expect(NikonFocusPunch.isPunched(label: punched.focusPunch))
        let off = punched.applying(property: .liveViewZoomArea, data: Data([0, 0]))
        #expect(off.focusPunch == "Off")
        #expect(!NikonFocusPunch.isPunched(label: off.focusPunch))
        let unknown = snapshot.applying(property: .liveViewZoomArea, data: Data([0xB0, 0x05]))
        #expect(unknown.focusPunch == "On")
        #expect(!NikonFocusPunch.isPunched(label: nil))
    }

    @Test func punchIsAStandbyToolAndRecordingExitsItFirst() {
        #expect(NikonFocusPunch.unavailableReason(isRecording: false) == nil)
        #expect(NikonFocusPunch.unavailableReason(isRecording: true) != nil)
        #expect(NikonFocusPunch.needsExitBeforeRecording(punchLabel: "200%", frameEnlarged: false))
        #expect(NikonFocusPunch.needsExitBeforeRecording(punchLabel: "Off", frameEnlarged: true))
        #expect(!NikonFocusPunch.needsExitBeforeRecording(punchLabel: "Off", frameEnlarged: false))
        #expect(PTPPropertyCode.liveMonitorPollOrder.contains(.liveViewZoomArea))
        #expect(StillCapturePolicy.photoMonitorPollOrder.contains(.liveViewZoomArea))
        #expect(!PTPPropertyCode.recordingMonitorPollOrder.contains(.liveViewZoomArea))
    }

    // MARK: - The header's magnifier window

    /// A 1024-byte header: whole size 6048 x 4032, the magnifier window at 20 to 27, one AF box,
    /// then a JPEG.
    private func liveViewObject(
        window: (width: UInt16, height: UInt16, x: UInt16, y: UInt16)?,
        box: (x: UInt16, y: UInt16) = (3_024, 2_016), recording: Bool = false
    ) -> Data {
        var bytes = [UInt8](repeating: 0, count: 1_024)
        func writeBE(_ value: UInt16, at offset: Int) {
            bytes[offset] = UInt8(value >> 8)
            bytes[offset + 1] = UInt8(value & 0xFF)
        }
        writeBE(6_048, at: 16)
        writeBE(4_032, at: 18)
        if let window {
            writeBE(window.width, at: 20)
            writeBE(window.height, at: 22)
            writeBE(window.x, at: 24)
            writeBE(window.y, at: 26)
        }
        bytes[42] = 2
        bytes[44] = 1
        writeBE(400, at: 48)
        writeBE(300, at: 50)
        writeBE(box.x, at: 52)
        writeBE(box.y, at: 54)
        bytes[828] = recording ? 1 : 0
        bytes += [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0x01, count: 64)
        return Data(bytes)
    }

    @Test func aMagnifiedPictureCarriesItsWindowAndBoxesInWindowCoordinates() throws {
        let frame = try PTPLiveViewObject.frame(
            from: liveViewObject(window: (1_512, 1_008, 3_024, 2_016)))
        let window = try #require(frame.zoomWindow)
        #expect(window.isEnlarged)
        #expect(window.originX == 2_268)
        #expect(window.originY == 1_512)
        let focus = try #require(frame.focus)
        #expect(focus.coordinateWidth == 1_512)
        #expect(focus.coordinateHeight == 1_008)
        #expect(focus.boxes.first?.centerX == 756)
        #expect(focus.boxes.first?.centerY == 504)
        #expect(focus.boxes.first?.width == 400)
        // A tap on the picture goes back to the frame, clamped to it.
        #expect(window.wholePoint(x: 756, y: 504) == (3_024, 2_016))
        #expect(window.wholePoint(x: -5_000, y: 99_999) == (0, 4_032))
    }

    @Test func aBoxOutsideTheWindowIsDroppedWithItsSelection() throws {
        let frame = try PTPLiveViewObject.frame(
            from: liveViewObject(window: (1_512, 1_008, 3_024, 2_016), box: (300, 300)))
        #expect(frame.zoomWindow != nil)
        #expect(frame.focus?.boxes.isEmpty == true)
        #expect(frame.focus?.selectedBoxIndex == nil)
    }

    @Test func theWholeFrameKeepsWholeCoordinates() throws {
        // The display area equals the whole size when not enlarged.
        let whole = try PTPLiveViewObject.frame(
            from: liveViewObject(window: (6_048, 4_032, 3_024, 2_016)))
        #expect(whole.zoomWindow == nil)
        #expect(whole.focus?.coordinateWidth == 6_048)
        #expect(whole.focus?.boxes.first?.centerX == 3_024)
        // No display area reported (older headers, fixtures).
        let unset = try PTPLiveViewObject.frame(from: liveViewObject(window: nil))
        #expect(unset.zoomWindow == nil)
        #expect(PTPLiveViewObject.zoomWindow(from: liveViewObject(window: nil)) == nil)
    }

    /// During a take the remote picture stays whole-frame (Nikon MTP spec), so the boxes stay in
    /// whole coordinates even though the body's screen is magnified.
    @Test func duringATakeThePictureStaysWholeFrame() throws {
        let data = liveViewObject(window: (1_512, 1_008, 3_024, 2_016), recording: true)
        let frame = try PTPLiveViewObject.frame(from: data)
        #expect(frame.zoomWindow == nil)
        #expect(frame.focus?.coordinateWidth == 6_048)
        #expect(PTPLiveViewObject.zoomWindow(from: data)?.isEnlarged == true)
    }
}
