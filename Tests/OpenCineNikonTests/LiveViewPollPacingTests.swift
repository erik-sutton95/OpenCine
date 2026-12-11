import Testing

@testable import OpenCineNikon

/// A poll is a PTP round trip on the live-view channel; the next frame queues behind it. These
/// pin the trade: fast links keep the responsive baseline, slow links spread polls out instead
/// of hitching the feed on a fixed cadence (the router-path "stutters every few frames" report).
@Test func pollPacingKeepsTheBaselineOnAFastLink() {
    // ~10 ms round trip against a 33 ms frame period — the camera-AP shape.
    #expect(
        LiveViewPollPacing.eventPollStride(
            roundTripMilliseconds: 10, framePeriodMilliseconds: 33.3) == 4)
    #expect(
        LiveViewPollPacing.idlePollStrideMultiplier(
            roundTripMilliseconds: 10, framePeriodMilliseconds: 33.3) == 1)
}

@Test func pollPacingKeepsTheBaselineBeforeAnythingIsMeasured() {
    #expect(
        LiveViewPollPacing.eventPollStride(
            roundTripMilliseconds: nil, framePeriodMilliseconds: 33.3) == 4)
    #expect(
        LiveViewPollPacing.idlePollStrideMultiplier(
            roundTripMilliseconds: nil, framePeriodMilliseconds: 33.3) == 1)
}

@Test func pollPacingSpreadsPollsAsTheirCostApproachesAFrame() {
    // ~20 ms through a router: more than half a frame slot — halve the cadence.
    #expect(
        LiveViewPollPacing.eventPollStride(
            roundTripMilliseconds: 20, framePeriodMilliseconds: 33.3) == 8)
    // A poll that costs a whole frame slot.
    #expect(
        LiveViewPollPacing.eventPollStride(
            roundTripMilliseconds: 40, framePeriodMilliseconds: 33.3) == 12)
    // A poll that costs two or more frame slots — the congested-router shape.
    #expect(
        LiveViewPollPacing.eventPollStride(
            roundTripMilliseconds: 80, framePeriodMilliseconds: 33.3) == 20)
    #expect(
        LiveViewPollPacing.idlePollStrideMultiplier(
            roundTripMilliseconds: 80, framePeriodMilliseconds: 33.3) == 5)
}

@Test func pollPacingSurvivesADegenerateFramePeriod() {
    #expect(
        LiveViewPollPacing.eventPollStride(
            roundTripMilliseconds: 40, framePeriodMilliseconds: 0) == 4)
}

// MARK: - Running cadence (the Android pump's stride)

/// Frames delivered on a steady clock, `period` apart, starting after `start`.
private func deliver(
    _ count: Int, every period: Double, after start: Double,
    into cadence: inout LiveViewEventPollCadence
) -> (dueAt: [Int], end: Double) {
    var due: [Int] = []
    var now = start
    for frame in 1...count {
        now += period
        if cadence.frameDelivered(atMilliseconds: now) { due.append(frame) }
    }
    return (due, now)
}

@Test func cadenceKeepsTheBaselineStrideBeforeAnyPollIsMeasured() {
    var cadence = LiveViewEventPollCadence(configuredFramePeriodMilliseconds: 1000 / 60)
    let (due, _) = deliver(12, every: 1000 / 60, after: 0, into: &cadence)
    #expect(due == [4, 8, 12])
    #expect(cadence.roundTripMilliseconds == nil)
}

@Test func cadenceSpreadsPollsWhenThePollItselfCostsFrameSlots() {
    // A router path: every GetEventEx answers in ~50 ms against a ~17 ms pull slot.
    var cadence = LiveViewEventPollCadence(configuredFramePeriodMilliseconds: 1000 / 60)
    var now = 0.0
    var polls = 0
    for _ in 1...200 {
        now += 1000 / 60
        if cadence.frameDelivered(atMilliseconds: now) {
            polls += 1
            now += 50
            cadence.pollCompleted(roundTripMilliseconds: 50)
        }
    }
    #expect(cadence.stride == 20)
    // The first poll runs at the baseline; every later one waits out the slow-link stride.
    #expect(polls <= 1 + 200 / 20)
}

@Test func cadenceKeepsTheBaselineWhenThePollIsCheapAgainstTheFrame() {
    // USB-C: a ~2 ms poll is a sliver of a ~17 ms pull slot.
    var cadence = LiveViewEventPollCadence(configuredFramePeriodMilliseconds: 1000 / 60)
    var now = 0.0
    var due: [Int] = []
    for frame in 1...16 {
        now += 1000 / 60
        if cadence.frameDelivered(atMilliseconds: now) {
            due.append(frame)
            now += 2
            cadence.pollCompleted(roundTripMilliseconds: 2)
        }
    }
    #expect(due == [4, 8, 12, 16])
}

/// One slow answer is jitter, not a slow link: the stride follows the same smoothing the iOS
/// session applies to its round trip, so a single outlier does not swing it 4 to 20.
@Test func cadenceAbsorbsOneOutlierPoll() {
    var cadence = LiveViewEventPollCadence(configuredFramePeriodMilliseconds: 33.3)
    for _ in 0..<8 { cadence.pollCompleted(roundTripMilliseconds: 5) }
    cadence.pollCompleted(roundTripMilliseconds: 40)
    #expect(cadence.stride == 4)
    // A sustained shift is followed within a few samples.
    for _ in 0..<6 { cadence.pollCompleted(roundTripMilliseconds: 60) }
    #expect(cadence.stride == 12)
}

/// The cost of a poll is measured against the frames actually arriving, not the requested
/// rate: a pump asking for 60 Hz over a link that delivers 25 frames a second has 40 ms slots.
@Test func cadenceMeasuresThePeriodFromDeliveredFrames() {
    var cadence = LiveViewEventPollCadence(configuredFramePeriodMilliseconds: 1000 / 60)
    cadence.pollCompleted(roundTripMilliseconds: 15)
    // Against the requested 16.7 ms a 15 ms poll is most of a slot.
    #expect(cadence.stride == 8)
    _ = deliver(20, every: 40, after: 0, into: &cadence)
    #expect(abs(cadence.framePeriodMilliseconds - 40) < 1)
    #expect(cadence.stride == 4)
}

/// The frame after a poll waited for that poll, and a frame after a held or stalled stream
/// waited for the body: neither gap is the stream's period.
@Test func cadenceIgnoresGapsThatAreNotTheStreamsPeriod() {
    var cadence = LiveViewEventPollCadence(configuredFramePeriodMilliseconds: 20)
    var (_, now) = deliver(8, every: 20, after: 0, into: &cadence)
    cadence.pollCompleted(roundTripMilliseconds: 300)
    now += 300
    _ = cadence.frameDelivered(atMilliseconds: now)
    #expect(abs(cadence.framePeriodMilliseconds - 20) < 0.5)
    // A two-second busy hold.
    now += 2_000
    _ = cadence.frameDelivered(atMilliseconds: now)
    #expect(abs(cadence.framePeriodMilliseconds - 20) < 0.5)
}

@Test func cadenceIgnoresSamplesThatAreNotDurations() {
    var cadence = LiveViewEventPollCadence(configuredFramePeriodMilliseconds: 33.3)
    cadence.pollCompleted(roundTripMilliseconds: .nan)
    cadence.pollCompleted(roundTripMilliseconds: -3)
    #expect(cadence.roundTripMilliseconds == nil)
    _ = cadence.frameDelivered(atMilliseconds: 100)
    _ = cadence.frameDelivered(atMilliseconds: 100)
    #expect(cadence.framePeriodMilliseconds == 33.3)
}
