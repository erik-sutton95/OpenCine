import Testing

@testable import OpenCineMedia

@Suite struct MonitorPictureTurnTests {
    @Test func aQuarterTurnNormalizesAnyAngleAndStepsClockwise() {
        #expect(MonitorQuarterTurn(degreesClockwise: -90) == .counterClockwise)
        #expect(MonitorQuarterTurn(degreesClockwise: 90) == .clockwise)
        #expect(MonitorQuarterTurn(degreesClockwise: 540) == .upsideDown)
        #expect(MonitorQuarterTurn(degreesClockwise: 44) == .upright)
        #expect(MonitorQuarterTurn(degreesClockwise: .nan) == .upright)
        #expect(MonitorQuarterTurn.allCases.map(\.next) == [.clockwise, .upsideDown, .counterClockwise, .upright])
        #expect(MonitorQuarterTurn.allCases.map(\.label) == ["0°", "90°", "180°", "270°"])
    }

    @Test func aSidewaysTurnSwapsTheDrawnAspect() {
        #expect(MonitorQuarterTurn.clockwise.isSideways && MonitorQuarterTurn.counterClockwise.isSideways)
        #expect(!MonitorQuarterTurn.upright.isSideways && !MonitorQuarterTurn.upsideDown.isSideways)
        #expect(abs(MonitorQuarterTurn.clockwise.displayAspect(16.0 / 9) - 9.0 / 16) < 1e-9)
        #expect(MonitorQuarterTurn.upsideDown.displayAspect(16.0 / 9) == 16.0 / 9)
        #expect(MonitorQuarterTurn.counterClockwise.displayAspect(0) == 0)
    }

    /// A pan to the right on screen moves a clockwise-turned picture along its own up axis.
    @Test func aScreenPanMapsIntoTheTurnedPicturesAxes() {
        #expect(MonitorQuarterTurn.upright.sourceOffset(x: 10, y: 4) == (10, 4))
        #expect(MonitorQuarterTurn.clockwise.sourceOffset(x: 10, y: 4) == (4, -10))
        #expect(MonitorQuarterTurn.upsideDown.sourceOffset(x: 10, y: 4) == (-10, -4))
        #expect(MonitorQuarterTurn.counterClockwise.sourceOffset(x: 10, y: 4) == (-4, 10))
    }

    @Test func theOverrideHoldsATurnOrFollowsTheCamera() {
        #expect(MonitorRotationOverride.auto.resolved(auto: .clockwise) == .clockwise)
        #expect(MonitorRotationOverride.upsideDown.resolved(auto: .clockwise) == .upsideDown)
        #expect(MonitorRotationOverride.upright.resolved(auto: .counterClockwise) == .upright)
        for value in MonitorRotationOverride.allCases {
            #expect(MonitorRotationOverride(turn: value.turn) == value)
        }
    }

    /// The tray chip steps Auto, 0, 90, 180, 270 and back to Auto; the stored values are the
    /// Kotlin twin's.
    @Test func theChipStepsThroughEveryHoldBackToAuto() {
        #expect(MonitorRotationOverride.allCases.map(\.next) == [.upright, .clockwise, .upsideDown, .counterClockwise, .auto])
        #expect(MonitorRotationOverride.allCases.map(\.label) == ["AUTO", "0°", "90°", "180°", "270°"])
        #expect(MonitorRotationOverride.allCases.map(\.rawValue) == ["auto", "upright", "clockwise", "upsideDown", "counterClockwise"])
        #expect(MonitorRotationOverride.upsideDown.spokenValue.contains("inverted rig"))
    }
}
