import Testing

@testable import OpenCineApple

/// HDMI capture recovers by itself after a signal drop (S10-017, S14-006): when frames stop,
/// when the session reports a runtime error, and after an interruption, on a manual clock.
@Suite struct UVCCaptureWatchdogTests {
    @Test func aRunningFeedIsLeftAlone() {
        var watchdog = UVCCaptureWatchdog()
        watchdog.sessionStarted(at: 0)
        for tick in stride(from: 0.5, through: 30, by: 0.5) {
            watchdog.frameArrived(at: tick - 0.04)
            do { let result = watchdog.poll(at: tick); #expect(result == .none) }
        }
        #expect(watchdog.restarts == 0)
    }

    /// Opening the camera's menu or changing its format drops HDMI: a capture device that stops
    /// delivering frames is restarted, instead of leaving a frozen monitor until replugged.
    @Test func framesThatStopRestartTheSession() {
        var watchdog = UVCCaptureWatchdog()
        watchdog.sessionStarted(at: 0)
        watchdog.frameArrived(at: 1)
        do { let result = watchdog.poll(at: 1 + watchdog.stallTimeout - 0.1); #expect(result == .none) }
        do { let result = watchdog.poll(at: 1 + watchdog.stallTimeout); #expect(result == .restart(.framesStopped)) }
        #expect(watchdog.restarts == 1)
        // Nothing more until the caller has restarted the session.
        do { let result = watchdog.poll(at: 60); #expect(result == .none) }
    }

    @Test func aSessionThatNeverDeliversIsRestartedWithBackoff() {
        var watchdog = UVCCaptureWatchdog()
        var now = 0.0
        var waits: [Double] = []
        for _ in 0..<5 {
            watchdog.sessionStarted(at: now)
            let started = now
            while watchdog.poll(at: now) == .none { now += 0.5 }
            waits.append(now - started)
        }
        #expect(waits == [4, 8, 16, 16, 16])
        // A frame ends the backoff: the next silence is judged from scratch.
        watchdog.sessionStarted(at: now)
        watchdog.frameArrived(at: now + 1)
        watchdog.frameArrived(at: now + 2)
        do { let result = watchdog.poll(at: now + 2 + watchdog.stallTimeout); #expect(result == .restart(.framesStopped)) }
        watchdog.sessionStarted(at: now + 5)
        do { let result = watchdog.poll(at: now + 5 + 3.9); #expect(result == .none) }
        do { let result = watchdog.poll(at: now + 5 + 4); #expect(result == .restart(.noFirstFrame)) }
    }

    @Test func aRuntimeErrorRestartsAtOnceThenBacksOff() {
        var watchdog = UVCCaptureWatchdog()
        watchdog.sessionStarted(at: 0)
        watchdog.frameArrived(at: 0.5)
        watchdog.runtimeError(at: 1)
        do { let result = watchdog.poll(at: 1); #expect(result == .restart(.runtimeError)) }
        // The restarted session fails again before any frame: wait before the next try.
        watchdog.sessionStarted(at: 1.2)
        watchdog.runtimeError(at: 1.3)
        do { let result = watchdog.poll(at: 1.3 + 3.9); #expect(result == .none) }
        do { let result = watchdog.poll(at: 1.3 + 4); #expect(result == .restart(.runtimeError)) }
    }

    /// While another app holds the camera (Split View, Slide Over) restarting is pointless; the
    /// session resumes by itself when the interruption ends, and is restarted if it does not.
    @Test func anInterruptionHoldsTheWatchdogUntilItEnds() {
        var watchdog = UVCCaptureWatchdog()
        watchdog.sessionStarted(at: 0)
        watchdog.frameArrived(at: 1)
        watchdog.interrupted()
        #expect(watchdog.isInterrupted)
        do { let result = watchdog.poll(at: 120); #expect(result == .none) }
        watchdog.runtimeError(at: 121)
        do { let result = watchdog.poll(at: 121); #expect(result == .none) }
        watchdog.interruptionEnded(at: 200)
        #expect(!watchdog.isInterrupted)
        do { let result = watchdog.poll(at: 203.9); #expect(result == .none) }
        do { let result = watchdog.poll(at: 204); #expect(result == .restart(.noFirstFrame)) }
    }

    @Test func aStoppedSourceNeverRestarts() {
        var watchdog = UVCCaptureWatchdog()
        do { let result = watchdog.poll(at: 100); #expect(result == .none) }
        watchdog.sessionStarted(at: 0)
        watchdog.stopped()
        watchdog.runtimeError(at: 1)
        do { let result = watchdog.poll(at: 100); #expect(result == .none) }
    }

    @Test func theFirstFrameAfterAStartIsReportedOnce() {
        var watchdog = UVCCaptureWatchdog()
        watchdog.sessionStarted(at: 0)
        do { let result = watchdog.frameArrived(at: 0.1); #expect(result) }
        do { let result = watchdog.frameArrived(at: 0.2); #expect(!result) }
        do { let result = watchdog.poll(at: 10); #expect(result == .restart(.framesStopped)) }
        watchdog.sessionStarted(at: 10)
        do { let result = watchdog.frameArrived(at: 10.5); #expect(result) }
    }
}

/// A capture device running faster than the camera repeats frames; only new pictures go on.
@Suite struct CaptureFrameRepeatFilterTests {
    @Test func repeatsAreSkippedAndNewPicturesPass() {
        var filter = CaptureFrameRepeatFilter()
        // 24p on a 60 Hz capture: 3:2 repeats.
        let sequence: [UInt64] = [1, 1, 1, 2, 2, 3, 3, 3, 4, 4]
        let admitted = sequence.enumerated().map { index, print in
            filter.admits(fingerprint: print, at: Double(index) / 60)
        }
        #expect(admitted == [true, false, false, true, false, true, false, false, true, false])
    }

    /// A perfectly still picture (colour bars, a menu card) still reaches the screen twice a
    /// second, so the measured rate never reads as a dead feed.
    @Test func aStillPictureKeepsAKeepalive() {
        var filter = CaptureFrameRepeatFilter()
        let admitted = (0..<60).filter { filter.admits(fingerprint: 7, at: Double($0) / 60) }
        #expect(admitted == [0, 30])
    }

    @Test func anUnreadablePictureAlwaysPasses() {
        var filter = CaptureFrameRepeatFilter()
        do { let result = filter.admits(fingerprint: nil, at: 0); #expect(result) }
        do { let result = filter.admits(fingerprint: nil, at: 0.01); #expect(result) }
        do { let result = filter.admits(fingerprint: 5, at: 0.02); #expect(result) }
        filter.reset()
        do { let result = filter.admits(fingerprint: 5, at: 0.03); #expect(result) }
    }
}
