import Foundation
import Testing

@testable import OpenCineMotion

@Suite struct PhoneLookFilterTests {
    private let step = 1.0 / 60

    @Test func aHeldPhoneIsSteadierThanTheHand() {
        var filter = PhoneLookFilter()
        var widest = 0.0
        for i in 0..<180 {
            let time = Double(i) * step
            // SIMULATED tremor: 0.3 degrees at 10 Hz.
            let shake = 0.3 * sin(2 * .pi * 10 * time)
            let look = filter.smooth(.init(yaw: 20 + shake, pitch: 5 - shake, at: time))
            if i > 60 { widest = max(widest, abs(look.yaw - 20), abs(look.pitch - 5)) }
        }
        #expect(widest < 0.15)
    }

    @Test func aTurnIsNotHeldBack() {
        var filter = PhoneLookFilter()
        var look = PhoneLook(yaw: 0, pitch: 0, at: 0)
        // 120 degrees per second for half a second, then still.
        for i in 0...30 {
            let turn = 120 * Double(i) * step
            look = filter.smooth(.init(yaw: turn, pitch: 0, at: Double(i) * step))
            if i > 6 { #expect(turn - look.yaw < 2) }
        }
        for i in 31...37 { look = filter.smooth(.init(yaw: 60, pitch: 0, at: Double(i) * step)) }
        #expect(abs(look.yaw - 60) < 0.2)
    }

    @Test func theHalfTurnIsCrossedTheShortWayAndAGapStartsOver() {
        var filter = PhoneLookFilter()
        _ = filter.smooth(.init(yaw: 179, pitch: 0, at: 0))
        let across = filter.smooth(.init(yaw: -179, pitch: 0, at: step))
        #expect(abs(across.yaw) >= 179)
        let later = filter.smooth(.init(yaw: 30, pitch: -20, at: 1))
        #expect(later.yaw == 30 && later.pitch == -20 && later.at == 1)
    }
}
