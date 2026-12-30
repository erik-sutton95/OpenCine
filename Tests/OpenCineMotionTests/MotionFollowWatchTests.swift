import OpenCineMotion
import Testing

@Suite struct MotionFollowWatchTests {
    private func pose(_ yaw: Double, _ pitch: Double = 0) -> GimbalWaypoint { .init(yawDeg: yaw, pitchDeg: pitch, zoom: 1) }

    /// The first tick at or after `from` that reports a stall, stepping an eighth of a second.
    private func stall(until end: Double, _ step: (Double) -> (target: GimbalWaypoint?, live: GimbalWaypoint)) -> Double? {
        var watch = MotionFollowWatch()
        return stride(from: 0, through: end, by: 0.125).first { time in
            let (target, live) = step(time)
            return watch.stalled(target: target, live: live, at: time)
        }
    }

    @Test func aGimbalThatIgnoresTargetsIsNoticedAfterTheWindow() {
        // The phone turns 20 degrees a second. The gap reaches 8 degrees at 0.5 s (rounded up).
        #expect(stall(until: 5) { (pose(min(15, 20 * $0)), pose(0)) } == 2)
        #expect(stall(until: 5) { (pose(0, -15 * min(1, $0)), pose(0)) } == 2.125)
    }

    @Test func aFollowingGimbalOrAStillPhoneIsNeverAStall() {
        // Far behind, but moving a degree a second.
        #expect(stall(until: 20) { (pose($0 + 15), pose($0)) } == nil)
        // A still phone, and a gimbal that settles beside its target.
        #expect(stall(until: 20) { _ in (pose(0), pose(0)) } == nil)
        #expect(stall(until: 20) { _ in (pose(7), pose(0)) } == nil)
        // No target, as while armed or counting down.
        #expect(stall(until: 20) { _ in (nil, pose(0)) } == nil)
    }

    @Test func turningBackStartsANewWindow() {
        // Away for a second, back for a moment, then away again from 1.5 s.
        #expect(stall(until: 5) { time in
            ((time < 1 || time >= 1.5) ? pose(12) : pose(1), pose(0))
        } == 3)
    }

    @Test func aWideGapTellsAGimbalThatStandsFromOneThatLags() {
        var watch = MotionFollowWatch()
        #expect(!watch.standsStill(pose(0), at: 0))
        let early = watch.stalled(target: pose(12), live: pose(0), at: 1)
        #expect(!early)
        #expect(watch.standsStill(pose(0), at: 1.125))
        #expect(!watch.standsStill(pose(2), at: 1.125))
        // Too early to tell, and a pause in the reports says nothing about the gimbal.
        #expect(!watch.standsStill(pose(0), at: 1.05))
        #expect(!watch.standsStill(pose(0), at: 1.5))
    }
}
