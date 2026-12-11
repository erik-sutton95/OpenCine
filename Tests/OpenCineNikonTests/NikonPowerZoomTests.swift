import Foundation
import Testing

@testable import OpenCineNikon

/// Power zoom and Hi-Res Zoom facts from the Nikon MTP spec: `PowerZoomDrive` parameters,
/// the `LensTypeML` power zoom bit, and the Hi-Res Zoom switch.
@Suite struct NikonPowerZoomTests {
    @Test func holdingWOrTStartsAtTheMenuSpeedAndReleaseStops() {
        // The menu centre is drive speed 5; the ends are 0 and 10.
        #expect(NikonPowerZoom.parameters(.tele, speed: 0) == [1, 2, 5])
        #expect(NikonPowerZoom.parameters(.wide, speed: -5) == [1, 1, 0])
        #expect(NikonPowerZoom.parameters(.tele, speed: 5) == [1, 2, 10])
        // Out of range clamps rather than sending an Invalid_Parameter value.
        #expect(NikonPowerZoom.parameters(.wide, speed: 9) == [1, 1, 10])
        #expect(NikonPowerZoom.parameters(.wide, speed: -9) == [1, 1, 0])
        // Stop: parameter 1 is 0; the rest is a valid set the body ignores.
        #expect(NikonPowerZoom.parameters(nil, speed: 2).first == 0)
        #expect(NikonPowerZoom.parameters(nil, speed: 2) == [0, 1, 7])
    }

    @Test func speedsAreTheBodyMenuSteps() {
        #expect(NikonPowerZoom.speeds.count == 11)
        #expect(NikonPowerZoom.speeds.contains(NikonPowerZoom.defaultSpeed))
        #expect(NikonPowerZoom.speedLabel(-5) == "-5")
        #expect(NikonPowerZoom.speedLabel(0) == "0")
        #expect(NikonPowerZoom.speedLabel(3) == "+3")
        #expect(NikonPowerZoom.speedLabel(12) == "+5")
    }

    @Test func onlyBit8MeansAPowerZoomLens() {
        #expect(NikonPowerZoom.isPowerZoomLens(lensTypeML: 1 << 8))
        #expect(NikonPowerZoom.isPowerZoomLens(lensTypeML: (1 << 8) | (1 << 9) | (1 << 10)))
        // PZ2 / PZ3 command support without bit 8, VR, DX or a mount adapter is not a PZ lens.
        #expect(!NikonPowerZoom.isPowerZoomLens(lensTypeML: (1 << 9) | (1 << 10)))
        #expect(!NikonPowerZoom.isPowerZoomLens(lensTypeML: (1 << 4) | (1 << 5) | 1))
        #expect(!NikonPowerZoom.isPowerZoomLens(lensTypeML: 0))
    }

    @Test func theSnapshotReadsTheLensFlagAndHiResZoom() {
        let empty = PTPCameraPropertySnapshot()
        let pz = empty.applying(
            property: .lensTypeML, data: Data(ByteCoding.uint64LE((1 << 8) | (1 << 4))))
        #expect(pz.powerZoomLens == true)
        let plain = pz.applying(property: .lensTypeML, data: Data(ByteCoding.uint64LE(1 << 4)))
        #expect(plain.powerZoomLens == false)
        // A short answer is not a lens fact.
        #expect(
            empty.applying(property: .lensTypeML, data: Data([0, 1, 0, 0])).powerZoomLens == nil)

        #expect(empty.applying(property: .hiResZoom, data: Data([1])).hiResZoom == "On")
        #expect(empty.applying(property: .hiResZoom, data: Data([0])).hiResZoom == "Off")
        #expect(empty.hiResZoom == nil)
    }

    @Test func pollingCoversTheLensFlagAndHiResZoomInStandbyOnly() {
        #expect(PTPPropertyCode.liveMonitorPollOrder.contains(.lensTypeML))
        #expect(PTPPropertyCode.liveMonitorPollOrder.contains(.hiResZoom))
        #expect(StillCapturePolicy.photoMonitorPollOrder.contains(.lensTypeML))
        #expect(!PTPPropertyCode.recordingMonitorPollOrder.contains(.hiResZoom))
    }

    @Test func hiResZoomWritesOnlyOffOrOn() {
        let on = NikonHiResZoom.write(label: "On")
        #expect(on?.property == .hiResZoom)
        #expect(on?.data == Data([1]))
        #expect(NikonHiResZoom.write(label: "Off")?.data == Data([0]))
        #expect(NikonHiResZoom.write(label: "ON") == nil)
        #expect(NikonHiResZoom.toggled("On") == "Off")
        #expect(NikonHiResZoom.toggled(nil) == "On")
        #expect(
            NikonHiResZoom.unavailableReason(isRecording: true) == NikonHiResZoom.recordingReason)
        #expect(NikonHiResZoom.unavailableReason(isRecording: false) == nil)
    }

    @Test func hiResZoomExplainsTheAFAreaAndElectronicVRRefusals() {
        #expect(
            NikonHiResZoom.lockedReason(for: .movieFocusMeteringMode, hiResZoom: "On")?
                .contains("AF-area") == true)
        #expect(
            NikonHiResZoom.lockedReason(for: .electronicVR, hiResZoom: "On")?
                .contains("electronic VR") == true)
        #expect(NikonHiResZoom.lockedReason(for: .movieFocusMeteringMode, hiResZoom: "Off") == nil)
        #expect(NikonHiResZoom.lockedReason(for: .movieFocusMode, hiResZoom: "On") == nil)
    }
}
