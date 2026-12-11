import MonitorPresentation
import Testing

@testable import OpenCineCameraControls

struct TeleprompterDriveLayoutTests {
    @Test(arguments: [42.0, 280.0])
    func portraitReaderUsesSpaceAboveVisibleControls(height: Double) throws {
        let safe = MonitorSafeArea(top: 62, leading: 0, bottom: 34, trailing: 0)
        let layout = FieldMonitorLayout(width: 440, height: 956, safeArea: safe, valueCount: 7)
        let dock = try #require(layout.teleprompterDriveDock)
        let drive = MonitorRect(x: dock.x, y: dock.maxY - height, width: dock.width, height: height)
        let frame = TeleprompterOverlayLayout.frame(
            layout: layout, safeArea: safe,
            shown: [.status, .tools, .aspectToggle, .values, .record],
            motionCluster: false, extraObstacles: [drive])

        #expect(drive.x >= layout.assists.maxX + 8)
        #expect(drive.maxX <= layout.aspectToggle.x - 8)
        #expect(drive.maxY <= layout.values.y - 8)
        #expect(frame.width == 416)
        #expect(frame.maxY == min(layout.assists.y, drive.y) - 8)
        #expect(frame.height >= (height == 42 ? 490 : 300))
    }

    @Test func driveStaysInPlaceInLandscapeOrWithoutSpaceBetweenControls() {
        #expect(FieldMonitorLayout(width: 956, height: 440).teleprompterDriveDock == nil)
        #expect(FieldMonitorLayout(width: 300, height: 720).teleprompterDriveDock == nil)
    }
}
