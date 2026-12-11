import Testing

@testable import MonitorPresentation

struct TeleprompterOverlayLayoutTests {
    @Test func promptAvailabilityFollowsTheHostWithoutReorderingOfferedTools() {
        let tools: [MonitorAssistSelection] = [.peaking, .teleprompter, .lut]
        #expect(MonitorAssistSelection.offeringTeleprompter(tools, available: false) == [.peaking, .lut])
        #expect(MonitorAssistSelection.offeringTeleprompter(tools, available: true) == tools)
        #expect(MonitorAssistSelection.offeringTeleprompter([.lut], available: true) == [.lut, .teleprompter])
    }

    @Test func landscapeReaderKeepsCameraControlsAndAllEdgesClear() {
        let layout = FieldMonitorLayout(width: 852, height: 393)
        let shown: MonitorScopeChrome = [
            .status, .settings, .media, .record, .display, .values, .tools,
        ]
        let frame = TeleprompterOverlayLayout.frame(
            layout: layout,
            safeArea: .init(top: 0, leading: 44, bottom: 21, trailing: 44), shown: shown,
            motionCluster: false)
        #expect(frame.x >= 44 && frame.maxX <= 808)
        #expect(frame.y >= 0 && frame.maxY <= 372)
        #expect(frame.width >= 180 && frame.height >= 100)
        #expect(frame.y == layout.status.maxY + 8)
        for obstacle in layout.scopeObstacles(shown) {
            #expect(
                !(frame.x < obstacle.maxX && frame.maxX > obstacle.x
                    && frame.y < obstacle.maxY && frame.maxY > obstacle.y))
        }
    }
    @Test(arguments: [false, true])
    func portraitUsesLetterboxSpaceAndKeepsControlsClear(fill: Bool) {
        let safe = MonitorSafeArea(top: 59, leading: 0, bottom: 34, trailing: 0)
        let layout = FieldMonitorLayout(width: 393, height: 852, safeArea: safe, fill: fill)
        let shown: MonitorScopeChrome = [
            .status, .telemetry, .lock, .settings, .media,
            .record, .display, .values, .tools, .aspectToggle,
        ]
        let frame = TeleprompterOverlayLayout.frame(
            layout: layout, safeArea: safe,
            shown: shown, motionCluster: false, extraObstacles: [layout.appBadge])
        #expect(frame.width >= 330)
        #expect(frame.height >= 380)
        if !fill { #expect(frame.y < layout.picture.y && frame.maxY > layout.picture.maxY) }
        expectClear(
            frame, layout: layout, safe: safe,
            obstacles: layout.scopeObstacles(shown) + [layout.appBadge])
    }

    @Test func portraitUsesFullWidthAboveTheFocusAndZoomControls() {
        let safe = MonitorSafeArea(top: 62, leading: 0, bottom: 34, trailing: 0)
        let layout = FieldMonitorLayout(width: 440, height: 956, safeArea: safe, valueCount: 7)
        let shown: MonitorScopeChrome = [.status, .record, .values, .tools, .aspectToggle]
        let drive = MonitorRect(x: 129, y: 338, width: 44, height: 280)
        let frame = TeleprompterOverlayLayout.frame(
            layout: layout, safeArea: safe, shown: shown, motionCluster: false,
            extraObstacles: [drive])
        #expect(frame.x == 12 && frame.maxX == 428)
        #expect(frame.y == layout.status.maxY + 8 && frame.maxY == drive.y - 8)
        expectClear(
            frame, layout: layout, safe: safe, obstacles: layout.scopeObstacles(shown) + [drive])
    }

    @Test func portraitUsesTheSideWhenTheOnlyFullWidthSpaceIsTooShortToRead() {
        let layout = FieldMonitorLayout(width: 360, height: 640)
        let shown: MonitorScopeChrome = [.status, .values, .tools]
        let ruler = MonitorRect(x: 290, y: 154, width: 54, height: 400)
        let frame = TeleprompterOverlayLayout.frame(
            layout: layout, safeArea: .init(), shown: shown, motionCluster: false,
            extraObstacles: [ruler])
        #expect(frame.width >= 180 && frame.height >= 160)
        expectClear(
            frame, layout: layout, safe: .init(), obstacles: layout.scopeObstacles(shown) + [ruler])
    }

    @Test(arguments: [false, true])
    func landscapeUsesSideMarginsWithoutTouchingRailsOrBadges(cutoutOnRight: Bool) {
        let safe = MonitorSafeArea(
            top: 0, leading: cutoutOnRight ? 0 : 62,
            bottom: 21, trailing: cutoutOnRight ? 62 : 0)
        let layout = FieldMonitorLayout(width: 956, height: 440, safeArea: safe)
        let shown: MonitorScopeChrome = [
            .status, .telemetry, .lock, .settings, .media,
            .record, .display, .values, .tools,
        ]
        let frame = TeleprompterOverlayLayout.frame(
            layout: layout, safeArea: safe,
            shown: shown, motionCluster: false, extraObstacles: [layout.appBadge])
        #expect(frame.width > 700)
        #expect(frame.width * frame.height > 190_000)
        expectClear(
            frame, layout: layout, safe: safe,
            obstacles: layout.scopeObstacles(shown) + [layout.appBadge])
    }

    @Test func motionAndNativeAccessoriesKeepTheirTouchTargets() {
        let safe = MonitorSafeArea(top: 0, leading: 59, bottom: 21, trailing: 0)
        let layout = FieldMonitorLayout(width: 852, height: 393, safeArea: safe)
        let shown: MonitorScopeChrome = [
            .status, .telemetry, .lock, .settings, .media,
            .record, .display, .values, .tools, .motion, .focusReset,
        ]
        let extra = [layout.aeUnlock, MonitorRect(x: 400, y: 240, width: 44, height: 44)]
        let frame = TeleprompterOverlayLayout.frame(
            layout: layout, safeArea: safe,
            shown: shown, motionCluster: true, extraObstacles: extra)
        #expect(frame.width >= 300 && frame.height >= 140)
        expectClear(
            frame, layout: layout, safe: safe,
            obstacles: layout.scopeObstacles(shown, motionCluster: true) + extra)
    }

    private func expectClear(
        _ frame: MonitorRect, layout: FieldMonitorLayout, safe: MonitorSafeArea,
        obstacles: [MonitorRect]
    ) {
        #expect(frame.x >= safe.leading && frame.maxX <= layout.viewport.width - safe.trailing)
        #expect(frame.y >= safe.top && frame.maxY <= layout.viewport.height - safe.bottom)
        for obstacle in obstacles {
            #expect(
                !(frame.x < obstacle.maxX + 8 && frame.maxX > obstacle.x - 8
                    && frame.y < obstacle.maxY + 8 && frame.maxY > obstacle.y - 8))
        }
    }

}
