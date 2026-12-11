import MonitorPresentation
import OpenCineMedia
import Testing

/// #474: the live tray's operator switches. Kotlin twin: `MonitorLiveSwitchToolTest`.
@Suite struct MonitorLiveSwitchToolTests {
    /// AF joins the tray only where the app stores the Touch AF switch, ROT only where the screen
    /// can hold its turn; AF comes first.
    @Test func theTrayOffersOnlyTheSwitchesTheHostCanKeep() {
        #expect(MonitorLiveSwitchTool.offered(touchFocus: true, rotationLock: true) == [.touchFocus, .rotationLock])
        #expect(MonitorLiveSwitchTool.offered(touchFocus: false, rotationLock: true) == [.rotationLock])
        #expect(MonitorLiveSwitchTool.offered(touchFocus: true, rotationLock: false) == [.touchFocus])
        #expect(MonitorLiveSwitchTool.offered(touchFocus: false, rotationLock: false).isEmpty)
    }

    /// The chips' ids never collide with a view assist's, and a tray id finds its switch again.
    @Test func chipIdsStayApartFromTheAssistTools() {
        let assists = Set(MonitorAssistTool.allCases.map(\.rawValue))
        for tool in MonitorLiveSwitchTool.allCases {
            #expect(!assists.contains(tool.id))
            #expect(MonitorLiveSwitchTool(id: tool.id) == tool)
        }
        #expect(MonitorLiveSwitchTool(id: MonitorAssistTool.lut.rawValue) == nil)
        #expect(MonitorLiveSwitchTool.touchFocus.chipLabel == "AF")
        #expect(MonitorLiveSwitchTool.rotationLock.chipLabel == "ROT")
        #expect(MonitorLiveSwitchTool.touchFocus.title == "Touch AF")
        #expect(MonitorLiveSwitchTool.rotationLock.title == "Rotation Lock")
    }

    /// #468: TURN joins after AF and ROT where the app stores the rotation override. It reads
    /// TURN while the picture follows the camera and the held angle otherwise.
    @Test func theTurnChipShowsTheHeldAngle() {
        #expect(MonitorLiveSwitchTool.offered(touchFocus: true, rotationLock: true, pictureTurn: true)
            == [.touchFocus, .rotationLock, .pictureTurn])
        #expect(MonitorLiveSwitchTool.offered(touchFocus: false, rotationLock: false, pictureTurn: true) == [.pictureTurn])
        #expect(MonitorLiveSwitchTool.pictureTurn.title == "Picture Rotation")
        #expect(MonitorLiveSwitchTool.pictureTurn.accessibilityIdentifier == "monitor.tool.pictureTurn")
        #expect(MonitorLiveSwitchTool.turnLabel(.auto) == "TURN")
        #expect(MonitorLiveSwitchTool.turnLabel(.upsideDown) == "180°")
        #expect(MonitorLiveSwitchTool.turnLabel(.counterClockwise) == "270°")
    }

    /// The spoken state says what the switch does now, not just on or off.
    @Test func spokenValueSaysWhatTheSwitchDoes() {
        #expect(MonitorLiveSwitchTool.touchFocus.spokenValue(on: true) == "On, tapping the picture moves focus")
        #expect(MonitorLiveSwitchTool.touchFocus.spokenValue(on: false) == "Off, the picture ignores focus taps")
        #expect(MonitorLiveSwitchTool.rotationLock.spokenValue(on: true) == "On, the screen keeps its rotation")
        #expect(MonitorLiveSwitchTool.rotationLock.spokenValue(on: false) == "Off, the screen turns with the device")
    }
}
