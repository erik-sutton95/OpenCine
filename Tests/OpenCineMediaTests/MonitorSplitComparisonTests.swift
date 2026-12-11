import Testing

@testable import OpenCineMedia

/// #474: the LUT split's draggable divider. Kotlin twin: `MonitorSplitComparisonTest`.
struct MonitorSplitComparisonTests {
    @Test func theBoundaryStaysInsideThePicture() {
        #expect(MonitorSplitComparison.clamped(0.5) == 0.5)
        #expect(MonitorSplitComparison.clamped(0) == 0.05)
        #expect(MonitorSplitComparison.clamped(1.2) == 0.95)
        #expect(MonitorSplitComparison.clamped(.nan) == 0.5)
    }

    /// Log left or top, LUT right or bottom, measured from the top-left of the shown picture.
    @Test func theGradedSideFollowsTheDivider() {
        #expect(MonitorSplitComparison.isGradedSide(x: 0.5, y: 0, vertical: true, boundary: 0.5))
        #expect(!MonitorSplitComparison.isGradedSide(x: 0.49, y: 0, vertical: true, boundary: 0.5))
        #expect(MonitorSplitComparison.isGradedSide(x: 0.3, y: 0, vertical: true, boundary: 0.25))
        #expect(!MonitorSplitComparison.isGradedSide(x: 0.9, y: 0.2, vertical: false, boundary: 0.3))
        #expect(MonitorSplitComparison.isGradedSide(x: 0.1, y: 0.31, vertical: false, boundary: 0.3))
    }

    @Test func aDragMapsOntoTheBoundary() {
        #expect(MonitorSplitComparison.boundary(at: 150, start: 100, length: 200) == 0.25)
        #expect(MonitorSplitComparison.boundary(at: 0, start: 100, length: 200) == 0.05)
        #expect(MonitorSplitComparison.boundary(at: 400, start: 100, length: 0) == 0.5)
    }

    /// The renderers read one float: 0 is no split, anything else is where the line is.
    @Test func theShaderValueCarriesOnAndWhere() {
        #expect(MonitorSplitComparison.shaderValue(enabled: false, boundary: 0.3) == 0)
        #expect(MonitorSplitComparison.shaderValue(enabled: true, boundary: 0.3) == Float(0.3))
        #expect(MonitorSplitComparison.shaderValue(enabled: true, boundary: 0) == Float(0.05))
    }

    @Test func spokenValueNamesTheEdge() {
        #expect(MonitorSplitComparison.spokenValue(0.25, vertical: true) == "25 percent from the left")
        #expect(MonitorSplitComparison.spokenValue(0.5, vertical: false) == "50 percent from the top")
    }
}
