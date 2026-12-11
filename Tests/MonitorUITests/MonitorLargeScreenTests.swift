#if os(iOS)
import MonitorPresentation
import SwiftUI
import XCTest

@testable import MonitorUI

/// #476: views inside a monitor screen follow the window's phone or tablet answer
/// (`EnvironmentValues.monitorLargeScreen`); outside one they keep the device's.
@MainActor
final class MonitorLargeScreenTests: XCTestCase {
    func testTheWindowsAnswerWinsAndNoAnswerFallsBackToTheDevice() {
        XCTAssertTrue(MonitorHostDevice.isLargeScreen(window: true))
        XCTAssertFalse(MonitorHostDevice.isLargeScreen(window: false))
        XCTAssertEqual(MonitorHostDevice.isLargeScreen(window: nil), MonitorHostDevice.current.isLargeScreen)
        XCTAssertNil(EnvironmentValues().monitorLargeScreen)
        var values = EnvironmentValues()
        values.monitorLargeScreen = FieldMonitorLayout.isLargeScreen(width: 673, height: 841)
        XCTAssertEqual(values.monitorLargeScreen, true)
        values.monitorLargeScreen = FieldMonitorLayout.isLargeScreen(width: 412, height: 915)
        XCTAssertEqual(values.monitorLargeScreen, false)
    }
}
#endif
