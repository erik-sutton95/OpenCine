import CoreGraphics
import MonitorUI
import XCTest

/// #474: the Touch AF switch keeps picture touches off the AF point.
@MainActor final class MonitorPictureFocusInteractionTests: XCTestCase {
    func testTouchAFOffRefusesPictureFocusWhileTheSourceIsCurrent() {
        var current = true
        let on = MonitorPictureFocusInteraction(locked: false, current: { current }, tap: { _ in }, toggleLock: {})
        XCTAssertTrue(on.touch, "Touch AF defaults on, as every app had it")
        XCTAssertTrue(on.acceptsTouches)
        let off = MonitorPictureFocusInteraction(locked: false, touch: false, current: { current },
            tap: { _ in }, toggleLock: {})
        XCTAssertFalse(off.acceptsTouches)
        current = false
        XCTAssertFalse(on.acceptsTouches, "a retired source still refuses")
    }
}
