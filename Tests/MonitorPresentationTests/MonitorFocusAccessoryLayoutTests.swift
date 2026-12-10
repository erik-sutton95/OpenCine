import MonitorPresentation
import Testing

struct MonitorFocusAccessoryLayoutTests {
    /// The live chrome's sizes (`LiveChromeMetrics.focusAccessory`, iOS only).
    private let metrics = MonitorFocusAccessoryMetrics(inset: 12, topGap: 8, width: 300, compactHeight: 112,
        expandedHeight: 420, minimumExpandedHeight: 232)

    /// A stored centre is a canvas fraction, so its round trip may differ in the last bits.
    private func same(_ a: MonitorRect, _ b: MonitorRect) -> Bool {
        abs(a.x - b.x) < 1e-6 && abs(a.y - b.y) < 1e-6 && a.width == b.width && a.height == b.height
    }

    @Test func focusAccessoryClearsAllFourPictureEdgesAndTransport() {
        for (width, height) in [(667.0, 375.0), (852, 393), (956, 440), (393, 852), (1194, 834)] {
            let safe = MonitorSafeArea(top: width < height ? 59 : 0,
                leading: width > height ? 59 : 0, bottom: 34)
            let layout = FieldMonitorLayout(width: width, height: height, safeArea: safe)
            for expanded in [true, false] {
                let accessory = MonitorFocusAccessoryLayout(layout: layout, safeArea: safe, expanded: expanded,
                    metrics: metrics)
                let frame = accessory.frame
                #expect(frame.width <= metrics.width)
                #expect(frame.x >= layout.picture.x + metrics.inset)
                if layout.portrait && expanded {
                    #expect(!accessory.compact)
                    #expect(frame.height >= 300)
                    #expect(frame.y >= layout.status.maxY + metrics.topGap)
                } else {
                    #expect(frame.y >= layout.picture.y + metrics.topGap)
                    #expect(frame.maxY <= layout.picture.maxY - metrics.inset)
                }
                #expect(frame.maxY <= height - safe.bottom - metrics.inset)
                #expect(frame.maxX <= layout.picture.maxX - metrics.inset)
                #expect(frame.maxY <= layout.values.y - metrics.inset || layout.values.height == 0)
                if !layout.portrait { #expect(frame.maxX <= layout.settings.x - metrics.inset) }
                if !expanded { #expect(accessory.compact) }
                // Nothing stored rests it in the top trailing corner of its bounds.
                #expect(frame.maxX == accessory.bounds.maxX && frame.y == accessory.bounds.y)
            }
        }
    }

    @Test func draggedPanelClampsStoresOnTheCanvasAndScopesAvoidIt() {
        let layout = FieldMonitorLayout(width: 956, height: 440)
        let safe = MonitorSafeArea()
        let original = MonitorFocusAccessoryLayout(layout: layout, safeArea: safe, expanded: false, metrics: metrics)
        let far = MonitorScopePoint(x: -10_000, y: -10_000)
        // A drag preview never leaves the bounds, and what it stores is the centre it showed.
        #expect(original.frame(center: far).x == original.bounds.x)
        let stored = original.stored(center: far)
        let left = MonitorFocusAccessoryLayout(layout: layout, safeArea: safe, expanded: false, metrics: metrics,
            stored: stored)
        #expect(same(left.frame, original.frame(center: far)))
        #expect(abs(left.frame.x - (layout.picture.x + metrics.inset)) < 1e-6)
        #expect(left.frame.y >= layout.status.maxY + metrics.topGap)
        #expect(abs(stored.xFraction - left.frame.midX / layout.viewport.width) < 1e-9)
        #expect(left.slot == .landscape)
        let right = MonitorFocusAccessoryLayout(layout: layout, safeArea: safe, expanded: false, metrics: metrics,
            stored: left.stored(center: .init(x: 10_000, y: 10_000)))
        #expect(abs(right.frame.maxX - original.frame.maxX) < 1e-6)
        #expect(right.frame.maxY <= layout.values.y - metrics.inset)
        for accessory in [left, original] {
            let center = MonitorScopeChromeAvoidance.resolve(
                .init(x: accessory.frame.midX, y: accessory.frame.midY), width: 100, height: 60,
                avoiding: [accessory.frame], gap: 8,
                clamp: { .init(x: min(906, max(50, $0.x)), y: min(410, max(30, $0.y))) })
            #expect(center.x + 50 <= accessory.frame.x - 8 || center.x - 50 >= accessory.frame.maxX + 8
                || center.y + 30 <= accessory.frame.y - 8 || center.y - 30 >= accessory.frame.maxY + 8)
        }
    }

    @Test func expandingCollapsingAndRotatingFitTheStoredCentre() {
        let stored = MonitorScopeStoredCenter(xFraction: 0.4, yFraction: 0.5)
        for (width, height) in [(956.0, 440.0), (393.0, 852.0)] {
            let layout = FieldMonitorLayout(width: width, height: height)
            for expanded in [true, false] {
                let placement = MonitorFocusAccessoryLayout(layout: layout, safeArea: .init(),
                    expanded: expanded, metrics: metrics, stored: stored)
                #expect(placement.slot == (height > width ? .portrait : .landscape))
                // The stored centre on this canvas, fitted into the current bounds.
                let wanted = MonitorScopePoint(x: width * stored.xFraction, y: height * stored.yFraction)
                #expect(same(placement.frame, placement.frame(center: wanted)))
            }
        }
    }
}
