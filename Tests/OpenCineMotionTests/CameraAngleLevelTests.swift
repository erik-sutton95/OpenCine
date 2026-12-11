import Foundation
import OpenCineMotion
import Testing

/// Issue #467: a camera that reports its own roll and look-up tilt (a body's own virtual horizon) feeds
/// the same world level, bubble and hysteresis as a gimbal attitude. Kotlin mirror:
/// `CameraAngleLevelTest`.
struct CameraAngleLevelTests {
    private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

    @Test func anglesGiveTheSameGravityAsTheMatchingAttitude() {
        for (tilt, roll) in [(0.0, 0.0), (20, 10), (-35, -25), (-80, 30), (75, -120)] {
            let q = HeadTrack.Quat.axisAngle(x: 1, y: 0, z: 0, deg: -roll)
                .multiply(HeadTrack.Quat.axisAngle(x: 0, y: 0, z: 1, deg: -tilt))
            let attitude = WorldLevel.gravity(q)
            let angles = WorldLevel.gravity(rollDeg: roll, tiltDeg: tilt)
            #expect(close(attitude.x, angles.x) && close(attitude.y, angles.y) && close(attitude.z, angles.z))
        }
    }

    @Test func aLevelCameraReadsItsOwnRollAndTilt() {
        var reading = LevelReading()
        reading.ingest(rollDeg: 12, tiltDeg: -20, now: 0)
        guard case .gauges(let roll, let tilt) = reading.mode(now: 0, viewFlip: false) else {
            Issue.record("expected gauges")
            return
        }
        #expect(close(roll, 12) && close(tilt, -20))
    }

    @Test func nearPlumbTheBubbleShowsTheLensOffsetInPictureAxes() {
        var down = LevelReading()
        down.ingest(rollDeg: 0, tiltDeg: -80, now: 0)
        guard case .bubble(let downX, let downY) = down.mode(now: 0, viewFlip: false) else {
            Issue.record("expected the bubble")
            return
        }
        #expect(close(downX, 0) && close(downY, 10))
        var turned = LevelReading()
        turned.ingest(rollDeg: 90, tiltDeg: -80, now: 0)
        guard case .bubble(let x, let y) = turned.mode(now: 0, viewFlip: false) else {
            Issue.record("expected the bubble")
            return
        }
        #expect(close(x, -10) && close(y, 0))
    }

    @Test func theBubbleEntersAtSixtyFiveAndLeavesBelowSixty() {
        var reading = LevelReading()
        var now = 0.0
        func hold(_ tilt: Double) -> Bool {
            for _ in 0..<40 {
                reading.ingest(rollDeg: 0, tiltDeg: tilt, now: now)
                now += 0.1
            }
            if case .bubble = reading.mode(now: now - 0.1, viewFlip: false) { return true }
            return false
        }
        #expect(!hold(-63))
        #expect(hold(-70))
        #expect(hold(-62))
        #expect(!hold(-58))
    }

    @Test func nonFiniteAnglesAreIgnored() {
        var reading = LevelReading()
        reading.ingest(rollDeg: .nan, tiltDeg: 0, now: 0)
        reading.ingest(rollDeg: 0, tiltDeg: .infinity, now: 0)
        #expect(reading.mode(now: 0, viewFlip: false) == .unavailable)
    }
}
