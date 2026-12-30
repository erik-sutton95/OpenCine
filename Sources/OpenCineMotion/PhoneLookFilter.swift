import Foundation

/// Takes hand tremor out of the phone's direction without trailing a real turn: the faster the
/// phone turns, the less it smooths (a One Euro filter). Kotlin twin: PhoneLookFilter.kt.
package struct PhoneLookFilter: Sendable {
    /// Smoothing of a phone held still. Hand tremor sits near 10 Hz.
    private static let restHz = 3.0
    /// How far each degree per second opens the filter.
    private static let hzPerDegPerSec = 0.25
    private static let rateHz = 5.0

    private struct Axis {
        var value: Double
        var rate = 0.0

        mutating func step(_ raw: Double, dt: Double) {
            rate += ((raw - value) / dt - rate) * share(PhoneLookFilter.rateHz, dt)
            value += (raw - value) * share(PhoneLookFilter.restHz + abs(rate) * PhoneLookFilter.hzPerDegPerSec, dt)
        }

        private func share(_ hz: Double, _ dt: Double) -> Double {
            let turns = 2 * .pi * hz * dt
            return turns / (turns + 1)
        }
    }

    private var last: (yaw: Axis, pitch: Axis, at: Double)?

    package init() {}

    /// The first look, and one after a gap, passes unchanged.
    package mutating func smooth(_ look: PhoneLook) -> PhoneLook {
        guard var next = last, case let dt = look.at - next.at, dt > 0, dt <= HeadTrackNative.maxHeadSampleAge else {
            last = (Axis(value: look.yaw), Axis(value: look.pitch), look.at)
            return look
        }
        next.yaw.step(HeadTrack.unwrap(look.yaw, previous: next.yaw.value), dt: dt)
        next.pitch.step(look.pitch, dt: dt)
        next.at = look.at
        last = next
        return PhoneLook(yaw: GimbalPath.wrapAngle(next.yaw.value), pitch: next.pitch.value, at: look.at)
    }
}
