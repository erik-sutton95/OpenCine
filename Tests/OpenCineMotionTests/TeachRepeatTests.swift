import Foundation
import OpenCineMotion
import Testing

@Suite struct TeachRepeatTests {
    private let a = GimbalWaypoint(yawDeg: 0, pitchDeg: 0, zoom: 1, nativePitchDeg: 175)
    private let b = GimbalWaypoint(yawDeg: 4, pitchDeg: 0, zoom: 1.5, nativePitchDeg: 175)
    private func phone(_ time: Double) -> PhoneLook { .init(yaw: 179, pitch: 10, at: time) }

    private func take(zoom: Bool = false) throws -> TaughtMove {
        var run = TeachRepeat(capabilities: .testGimbal)
        var point = b
        if !zoom { point.zoom = 1 }
        // Keep the phone still. The recording must follow measured motion, including a hold.
        try #require(run.teach(at: 0, live: a, phone: phone(0)) == true)
        _ = run.tick(at: 0.125, live: point, phone: phone(0.125))
        _ = run.tick(at: 0.375, live: point, phone: phone(0.375))
        let saved = run.save(at: 0.625, live: a)
        return try #require(saved)
    }

    @Test func steeringHasNoTakeOrDeadlineAndCanTeachFromTheCurrentFrame() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        try #require(run.steer(at: 0, live: a, phone: phone(0)) == true)
        for i in 1...480 {
            let time = Double(i) / 4
            #expect(run.tick(at: time, live: a, phone: phone(time)) == a)
        }
        #expect(run.elapsed == 0 && run.save(at: 120, live: a) == nil)
        let right = PhoneLook(yaw: -177, pitch: 10, at: 120.125)
        #expect(run.tick(at: 120.125, live: a, phone: right)?.yawDeg == 4)
        var lagging = a
        lagging.yawDeg = 2
        try #require(run.teach(at: 120.125, live: lagging, phone: right) == true)
        #expect(run.tick(at: 120.25, live: lagging, phone: right)?.yawDeg == 4)
        let saved = run.save(at: 120.375, live: a)
        let move = try #require(saved)
        #expect(move.duration == 0.25)
        try #require(run.play(move, at: 121, live: a, delay: 0, remote: false, maxZoom: nil) == true)
        #expect(run.tick(at: 121.125, live: a)?.yawDeg == 2)
    }

    /// A quick turn arrives when the phone does. The gimbal takes its own time to follow and that
    /// never ends the run.
    @Test func aQuickTurnReachesTheGimbalAtOnce() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        try #require(run.steer(at: 0, live: a, phone: .init(yaw: 0, pitch: 0, at: 0)) == true)
        for i in 1...16 {
            let time = Double(i) / 32
            let turn = PhoneLook(yaw: Double(i) * 6, pitch: Double(-i), at: time)
            let target = run.tick(at: time, live: a, phone: turn)
            #expect(target?.yawDeg == Double(i) * 6 && target?.pitchDeg == Double(-i))
        }
        #expect(run.phase == .steering)
    }

    /// The camera turns the short way to a target, so a target never gets near half a turn ahead.
    @Test func aTargetStaysWithinReachOfTheMeasuredHead() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        try #require(run.steer(at: 0, live: a, phone: .init(yaw: 0, pitch: 0, at: 0)) == true)
        #expect(run.tick(at: 0.125, live: a, phone: .init(yaw: 120, pitch: 0, at: 0.125))?.yawDeg == 120)
        #expect(run.tick(at: 0.25, live: a, phone: .init(yaw: -150, pitch: 0, at: 0.25))?.yawDeg == 120)
        var following = a
        following.yawDeg = 100
        #expect(run.tick(at: 0.375, live: following, phone: .init(yaw: -150, pitch: 0, at: 0.375))?.yawDeg == 210)
    }

    /// Two readings of one report can differ by a hair. A still phone keeps asking for one angle.
    @Test func aStillPhoneKeepsOneTiltTargetThroughReadingNoise() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        try #require(run.steer(at: 0, live: a, phone: phone(0)) == true)
        for i in 1...40 {
            let time = Double(i) / 32
            var noisy = a
            noisy.pitchDeg = i.isMultiple(of: 2) ? 0.2 : -0.2
            #expect(run.tick(at: time, live: noisy, phone: phone(time))?.nativePitchDeg == 175)
        }
        // A grip that really changed the reference is followed.
        var regripped = a
        regripped.nativePitchDeg = 165
        var native = 175.0
        for i in 41...200 {
            let time = Double(i) / 32
            native = try #require(run.tick(at: time, live: regripped, phone: phone(time))?.nativePitchDeg)
        }
        #expect(abs(native - 165) < 1)
    }

    @Test func steeringCannotResumeOrStartATakeAfterFeedbackLoss() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        try #require(run.steer(at: 0, live: a, phone: phone(0)) == true)
        #expect(run.teach(at: 0.5, live: a, phone: phone(0.5)) == false)
        #expect(run.phase == .stopped)
        #expect(run.tick(at: 0.55, live: a, phone: phone(0.55)) == nil)
        try #require(run.steer(at: 1, live: a, phone: phone(1)) == true)
        #expect(run.tick(at: 1.125, live: nil, phone: phone(1.125)) == nil)
        #expect(run.phase == .stopped)
    }

    @Test func reversingAtAStopMovesImmediatelyAndKeepsTheOtherAxisLive() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        let live = GimbalWaypoint(yawDeg: -47, pitchDeg: 69, zoom: 1)
        try #require(run.steer(at: 0, live: live, phone: phone(0)) == true)
        let up = PhoneLook(yaw: -179, pitch: 25, at: 0.125)
        let edgeTarget = run.tick(at: 0.125, live: live, phone: up)
        let edge = try #require(edgeTarget)
        #expect(edge.pitchDeg == 70 && edge.yawDeg == -45 && run.limit == .tilt)
        try #require(run.teach(at: 0.125, live: edge, phone: up) == true)
        let left = PhoneLook(yaw: 170, pitch: 24, at: 0.25)
        let otherTarget = run.tick(at: 0.25, live: edge, phone: left)
        let other = try #require(otherTarget)
        #expect(other.pitchDeg == 69 && other.yawDeg == -48 && run.limit == .pan)
        let back = PhoneLook(yaw: 171, pitch: 24, at: 0.375)
        let freeTarget = run.tick(at: 0.375, live: other, phone: back)
        let free = try #require(freeTarget)
        #expect(free.pitchDeg == 69 && free.yawDeg == -47 && run.limit == nil)
        #expect(run.save(at: 0.5, live: free) != nil)
    }

    @Test func neutralWrapRateLimitsAndRecenter() throws {
        var limits = MotionCapabilities.testGimbal
        limits.maxRateDegPerSec = 20
        var run = TeachRepeat(capabilities: limits)
        try #require(run.teach(at: 0, live: a, phone: phone(0)) == true)
        let look = PhoneLook(yaw: -179, pitch: 11, at: 0.125)
        let target = run.tick(at: 0.125, live: a, phone: look)
        let first = try #require(target)
        #expect(first.yawDeg == 2 && first.pitchDeg == 1 && first.nativePitchDeg == 174)
        run.center(live: a, phone: look)
        #expect(run.tick(at: 0.25, live: a, phone: look) == a)
        let fast = PhoneLook(yaw: -90, pitch: 11, at: 0.375)
        #expect(run.tick(at: 0.375, live: a, phone: fast)?.yawDeg == 2.5)
        #expect(run.tick(at: 0.625, live: a, phone: fast) == nil)
        #expect(run.phase == .stopped)
        #expect(run.save(at: 0.625, live: a) == nil)
    }

    @Test func physicalRecenterSlewsFromTheMeasuredPoseWithANewNeutralGrip() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        try #require(run.steer(at: 0, live: a, phone: phone(0)) == true)
        let grip = PhoneLook(yaw: 20, pitch: -8, at: 0.125)
        let live = GimbalWaypoint(yawDeg: 171, pitchDeg: 0, zoom: 1)
        run.recenter(live: live, phone: grip, selfie: true)
        #expect(run.tick(at: 0.125, live: live, phone: grip)?.yawDeg == 176.625)
        try #require(run.teach(at: 0.125, live: live, phone: grip) == true)
        let tilted = GimbalWaypoint(yawDeg: 3, pitchDeg: 4, zoom: 1)
        run.recenter(live: tilted, phone: phone(0.25), selfie: false)
        #expect(run.tick(at: 0.25, live: tilted, phone: phone(0.25)) == GimbalWaypoint(yawDeg: 0, pitchDeg: 0, zoom: 1))
        #expect(run.save(at: 0.375, live: tilted)?.startFacing == true)
    }

    @Test func approachFromSelfieWaitsForMeasuredFrontBeforeStartingTheClock() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        let front = GimbalWaypoint(yawDeg: -2.2, pitchDeg: 0, zoom: 1)
        let back = GimbalWaypoint(yawDeg: 180, pitchDeg: 0, zoom: 1)
        try #require(run.teach(at: 0, live: front, phone: phone(0)) == true)
        let take = run.save(at: 0.25, live: front)
        let move = try #require(take)
        let legacy = try JSONDecoder().decode(TaughtMove.self, from: JSONEncoder().encode(move))
        #expect(legacy.startFacing == false)
        try #require(run.play(legacy, at: 0, live: back, delay: 0, remote: false, maxZoom: nil) == true)
        let first = run.tick(at: 0.25, live: back)
        var live = try #require(first)
        #expect(live.yawDeg == 168.75)
        #expect(run.tick(at: 0.5, live: back) == live)
        var time = 0.5
        while live.yawDeg > front.yawDeg {
            time += 0.25
            let target = run.tick(at: time, live: live)
            let next = try #require(target)
            #expect(next.yawDeg >= front.yawDeg && (0...11.25).contains(live.yawDeg - next.yawDeg))
            live = next
        }
        #expect(run.phase == .approach && run.elapsed == 0)
        _ = run.tick(at: time + 0.25, live: front)
        #expect(run.phase == .playing && run.elapsed == 0)
        try #require(run.play(move, at: 0, live: back, delay: 0, remote: false, maxZoom: nil) == true)
        for i in 1...49 { _ = run.tick(at: Double(i) / 4, live: back) }
        #expect(run.phase == .stopped)
    }

    @Test func pitchRemainsContinuousAfterCameraWrapsItsReport() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        let level = GimbalWaypoint(yawDeg: 0, pitchDeg: 0, zoom: 1, nativePitchDeg: 179)
        let down = GimbalWaypoint(yawDeg: 0, pitchDeg: -2, zoom: 1, nativePitchDeg: -179)
        try #require(run.teach(at: 0, live: level, phone: phone(0)) == true)
        #expect(run.tick(at: 0.125, live: level, phone: .init(yaw: 179, pitch: 8, at: 0.125))?.nativePitchDeg == 181)
        run.center(live: down, phone: phone(0.125))
        #expect(run.tick(at: 0.25, live: down, phone: .init(yaw: 179, pitch: 9, at: 0.25))?.nativePitchDeg == 182)
    }

    @Test func cachedLensSamplesInterpolateButDistinctEqualReportsHold() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        try #require(run.teach(at: 0, live: a, phone: phone(0)) == true)
        for (i, factor) in [1.0, 1.5, 1.5, 1.5, 2.0].enumerated() {
            let time = Double(i + 1) / 8
            var point = a
            point.zoom = factor
            _ = run.tick(at: time, live: point, phone: phone(time),
                zoomReceivedAt: [0, 0.25, 0.375, 0.375, 0.625][i])
        }
        let saved = run.save(at: 0.625, live: .init(yawDeg: 0, pitchDeg: 0, zoom: 2))
        let move = try #require(saved)
        try #require(run.play(move, at: 1, live: a, delay: 0, remote: false, maxZoom: 2) == true)
        for (i, expected) in [1.0, 1.25, 1.5, 1.5, 1.75].enumerated() {
            _ = run.tick(at: 1 + Double(i) / 8, live: a, maxZoom: 2)
            #expect(run.zoom == expected)
        }
    }

    @Test func timeLimitStopsSteeringAndRetainsTheTakeForExplicitSave() throws {
        var run = TeachRepeat(capabilities: .testGimbal)
        try #require(run.teach(at: 0, live: a, phone: phone(0)) == true)
        for i in 1...479 {
            let t = Double(i) / 4
            _ = run.tick(at: t, live: a, phone: phone(t))
        }
        #expect(run.tick(at: 120.01, live: a, phone: phone(120.01)) == nil)
        #expect(run.tick(at: 121, live: b) == nil)
        #expect(run.save(at: 130, live: nil)?.duration == 120)
    }

    @Test func measuredRoundTripHoldReverseAndZoom() throws {
        let data = try JSONEncoder().encode(take(zoom: true))
        let move = try JSONDecoder().decode(TaughtMove.self, from: data)
        var run = TeachRepeat(capabilities: .testGimbal)
        #expect(run.play(move, at: 0, live: a, delay: 0, remote: false, maxZoom: 1.2) == false)
        try #require(run.play(move, at: 0, live: a, delay: 0, remote: false, maxZoom: 2) == true)
        var mounted = a
        mounted.nativePitchDeg = -85
        var mountedB = b
        mountedB.nativePitchDeg = -85
        #expect(run.tick(at: 0, live: mounted, maxZoom: 2) == mounted)
        #expect(run.tick(at: 0.125, live: mounted, maxZoom: 2)?.yawDeg == 4)
        #expect(run.zoom == 1.5)
        #expect(run.tick(at: 0.375, live: mountedB, maxZoom: 2) == mountedB)
        #expect(run.tick(at: 0.5, live: mountedB, maxZoom: 2)?.yawDeg == 2)
        #expect(run.zoom == 1.25)
        #expect(run.tick(at: 0.625, live: mounted, maxZoom: 2) == nil)
        #expect(run.phase == .finished)
        run.trigger(at: 0.75)
        #expect(run.tick(at: 0.75, live: a) == nil)
    }

    @Test func remoteCountdownApproachAndCancel() throws {
        let move = try take()
        var run = TeachRepeat(capabilities: .testGimbal)
        try #require(run.play(move, at: 0, live: b, delay: 1, remote: true, maxZoom: nil) == true)
        #expect(run.tick(at: 0.25, live: b) == nil)
        #expect(run.phase == .armed)
        run.trigger(at: 0.25)
        for t in [0.5, 0.75, 1] {
            #expect(run.tick(at: t, live: b) == nil)
            #expect(run.remaining == 1)
            run.trigger(at: t)
        }
        #expect(run.tick(at: 1.25, live: b)?.yawDeg == 0)
        #expect(run.phase == .approach && run.zoom == nil)
        _ = run.tick(at: 1.5, live: a)
        #expect(run.phase == .playing && run.elapsed == 0)
        run.cancel()
        #expect(run.tick(at: 1.625, live: a) == nil)
        try #require(run.play(move, at: 2, live: a, delay: 1, remote: false, maxZoom: nil) == true)
        #expect(run.phase == .countdown)
        run.cancel()
        run.trigger(at: 2)
        #expect(run.tick(at: 3, live: a) == nil)
        #expect(run.phase == .stopped)
    }

    @Test func feedbackLossOrChangedLimitsRetireTheRun() throws {
        let move = try take(zoom: true)
        var run = TeachRepeat(capabilities: .testGimbal)
        for remote in [false, true] {
            try #require(run.play(move, at: 0, live: a, delay: 0, remote: remote, maxZoom: 2) == true)
            #expect(run.tick(at: 0.1, live: nil, maxZoom: 2) == nil)
            run.trigger(at: 0.15)
            #expect(run.tick(at: 0.2, live: a, maxZoom: 2) == nil)
            #expect(run.phase == .stopped)
        }
        try #require(run.play(move, at: 0, live: a, delay: 0, remote: false, maxZoom: 2) == true)
        #expect(run.tick(at: 0.1, live: a, maxZoom: nil) == nil)
        #expect(run.phase == .stopped)
        var limited = MotionCapabilities.testGimbal
        limited.axes.remove(.zoom)
        run = TeachRepeat(capabilities: limited)
        #expect(run.play(move, at: 0, live: a, delay: 0, remote: false, maxZoom: 2) == false)
        let plain = try take()
        try #require(run.play(plain, at: 0, live: a, delay: 0, remote: false, maxZoom: nil) == true)
        #expect(run.tick(at: 0.5, live: a) == nil)
        #expect(run.phase == .stopped)
    }
}
