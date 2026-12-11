import Testing

@testable import OpenCineCameraVocabulary

@Suite struct CaptureLadderTests {
    @Test func recordingAndCameraControlFreezeTheSheet() {
        #expect(CaptureLock.recording.freezesSheet)
        #expect(CaptureLock.cameraControl.freezesSheet)
        #expect(!CaptureLock.auto.freezesSheet)
        #expect(!CaptureLock.exposureProgram.freezesSheet)
    }

    @Test func anUnknownCurrentAndAnOpenLockStayNull() {
        let ladder = CaptureLadder(current: nil, values: ["Wide"])
        #expect(ladder.current == nil)
        #expect(ladder.lock == nil)
        #expect(ladder.marked.isEmpty)
    }

    /// A two-value setting (wind filter, attenuator) toggles on a tap; anything else, an unknown
    /// current value or a lock opens the picker.
    @Test func onlyAKnownUnlockedTwoValueSettingToggles() {
        #expect(CaptureLadder(current: "OFF", values: ["OFF", "ON"]).toggledValue == "ON")
        #expect(CaptureLadder(current: "ON", values: ["OFF", "ON"]).toggledValue == "OFF")
        #expect(CaptureLadder(current: nil, values: ["OFF", "ON"]).toggledValue == nil)
        #expect(CaptureLadder(current: "AUTO", values: ["OFF", "ON"]).toggledValue == nil)
        #expect(CaptureLadder(current: "OFF", values: ["OFF", "ON", "SPORT"]).toggledValue == nil)
        #expect(CaptureLadder(current: "OFF", values: ["OFF", "ON"], lock: .recording).toggledValue == nil)
    }

    @Test func aTintMayOmitTheAmberBlueAxis() {
        let tint = CaptureTint(greenMagenta: 2, amberBlue: nil, range: -6...6)
        #expect(tint.amberBlue == nil)
        #expect(tint.greenMagenta == 2)
    }
}
