import MonitorPresentation
import Testing

@testable import OpenCineCameraControls

struct TeleprompterDriveLayoutTests {
    @Test func playbackKeepsItsFrameThroughFocusAndStreamChangesUntilPauseOrRotation() {
        let portrait = FieldMonitorLayout(width: 440, height: 956)
        func plate(_ previous: TeleprompterPlate?, playing: Bool, layout: FieldMonitorLayout,
            obstacles: [MonitorRect] = []) -> TeleprompterPlate {
            TeleprompterPlate(previous: previous, playing: playing, viewport: layout.viewport, safeArea: .init()) {
                TeleprompterOverlayLayout.frame(layout: layout, safeArea: .init(),
                    shown: [.status, .tools, .values, .record], motionCluster: false, extraObstacles: obstacles)
            }
        }
        let start = plate(nil, playing: true, layout: portrait)
        let notice = MonitorRect(x: start.frame.maxX - 156, y: start.frame.y, width: 156, height: 64)
        let controls = [portrait.focusReset(motionCluster: false), portrait.aeUnlock(motionCluster: false), notice]
        let reading = plate(start, playing: true, layout: portrait, obstacles: controls)
        #expect(reading.frame == start.frame)
        let paused = plate(reading, playing: false, layout: portrait, obstacles: controls)
        #expect(paused.frame.y >= notice.maxY + 8 || paused.frame.maxX <= notice.x - 8)

        let landscape = FieldMonitorLayout(width: 956, height: 440)
        let rotated = plate(reading, playing: true, layout: landscape)
        #expect(rotated.frame != start.frame)
        #expect(rotated.frame.height > 0 && rotated.frame.maxY <= landscape.viewport.height)
    }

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
