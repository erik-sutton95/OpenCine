#if canImport(CoreImage) && canImport(Metal)
import CoreGraphics
import Testing

@testable import OpenCineApple

/// #474: the Core Image split follows the dragged divider (Core Image y is up).
struct MonitorImageCompositorSplitTests {
    @Test func theGradedSideStartsAtTheDivider() {
        let extent = CGRect(x: 0, y: 0, width: 200, height: 100)
        #expect(MonitorImageCompositor.gradedRect(extent: extent, vertical: true, boundary: 0.5)
            == CGRect(x: 100, y: 0, width: 100, height: 100))
        #expect(MonitorImageCompositor.gradedRect(extent: extent, vertical: true, boundary: 0.25)
            == CGRect(x: 50, y: 0, width: 150, height: 100))
        // Top / Bottom: log on top, so the graded side is the low-y part below the line.
        #expect(MonitorImageCompositor.gradedRect(extent: extent, vertical: false, boundary: 0.25)
            == CGRect(x: 0, y: 0, width: 200, height: 75))
        #expect(MonitorImageCompositor.gradedRect(extent: extent, vertical: true, boundary: 0)
            == CGRect(x: 10, y: 0, width: 190, height: 100), "the divider never leaves the picture")
    }
}
#endif
