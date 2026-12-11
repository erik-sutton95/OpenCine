import Foundation

/// Paces the between-frames control polls by what one poll actually COSTS on this link.
///
/// Every poll (a `GetEventEx`, a property read) is a PTP round trip on the same channel that
/// carries the live-view feed, so the next frame fetch queues behind it. On the camera's own
/// access point a round trip is a fraction of a frame period and the pipeline absorbs it
/// invisibly; through a set router the same poll can cost one or two whole frame slots — and a
/// fixed every-N-frames cadence turns into a visible, periodic hitch ("the feed stutters every
/// few frames" from set, router path only). Cadence therefore scales with the measured round
/// trip: it trades event/readout latency, invisible at these magnitudes, for frame delivery —
/// the thing actually being looked at.
public enum LiveViewPollPacing {
    /// Baseline frames between `GetEventEx` polls on a fast link.
    public static let baseEventPollStride = 4

    /// Frames between `GetEventEx` polls given the last measured command round trip.
    /// `nil` (nothing measured yet) keeps the baseline.
    public static func eventPollStride(
        roundTripMilliseconds: Double?,
        framePeriodMilliseconds: Double
    ) -> Int {
        baseEventPollStride
            * strideMultiplier(
                roundTripMilliseconds: roundTripMilliseconds,
                framePeriodMilliseconds: framePeriodMilliseconds)
    }

    /// Multiplier for the announced-property queue's IDLE round-robin stride.
    ///
    /// Announced changes — the operator's own hand on the body — deliberately keep their fast
    /// cadence regardless of link cost: one bounded read is worth a frame slot even on a slow
    /// link. Only the background round-robin, which nobody is waiting on, spreads out.
    public static func idlePollStrideMultiplier(
        roundTripMilliseconds: Double?,
        framePeriodMilliseconds: Double
    ) -> Int {
        strideMultiplier(
            roundTripMilliseconds: roundTripMilliseconds,
            framePeriodMilliseconds: framePeriodMilliseconds)
    }

    /// How many baseline strides one poll is worth, from the poll's cost as a fraction of the
    /// frame period. Below half a frame the pipeline absorbs it (decode overlaps the fetch);
    /// past that each step roughly halves how often the feed pays a whole-slot stall.
    private static func strideMultiplier(
        roundTripMilliseconds: Double?,
        framePeriodMilliseconds: Double
    ) -> Int {
        guard let roundTrip = roundTripMilliseconds, framePeriodMilliseconds > 0 else { return 1 }
        let ratio = roundTrip / framePeriodMilliseconds
        switch ratio {
        case ..<0.5: return 1
        case ..<1.0: return 2
        case ..<2.0: return 3
        default: return 5
        }
    }
}

/// A pump's running answer to "is a body-event poll due after this frame?", paced by
/// ``LiveViewPollPacing``.
///
/// It measures both sides of the ratio itself, so a pump that only knows its own frames and
/// polls can pace like the iOS session does:
/// - The round trip is the `GetEventEx` poll's own, smoothed with the same α the iOS session
///   applies to its command round trip. Frame fetches are not samples: they are the large
///   transfer the poll competes with, not the cost of the poll.
/// - The frame period is the gap between delivered frames, falling back to the configured pull
///   interval until two frames have arrived. A pump that asks for 60 Hz over a link that delivers
///   25 frames a second has 40 ms slots, and a poll costs a share of those.
///
/// Not thread-safe by design: one pump owns one value.
public struct LiveViewEventPollCadence: Equatable, Sendable {
    /// Weight of the newest sample in both running averages. A single outlier used to swing the
    /// iOS stride 4 to 20 in one sample; α = 0.25 follows a real shift within a few samples.
    public static let smoothing = 0.25

    /// Longest gap between two delivered frames that still counts as the stream's period.
    /// Beyond it the pump was holding (a busy body, a stall), and the gap says nothing about
    /// how often frames arrive.
    public static let longestFramePeriodSampleMilliseconds = 500.0

    /// The pull interval the pump was configured for; the period until frames say otherwise.
    public let configuredFramePeriodMilliseconds: Double
    /// Smoothed cost of one body-event poll, or `nil` before the first one answered.
    public private(set) var roundTripMilliseconds: Double?
    private var measuredFramePeriodMilliseconds: Double?
    private var lastFrameAtMilliseconds: Double?
    private var pollSinceLastFrame = false
    private var framesSincePoll = 0

    public init(configuredFramePeriodMilliseconds: Double) {
        self.configuredFramePeriodMilliseconds = configuredFramePeriodMilliseconds
    }

    /// The period polls are weighed against: measured, or the configured interval.
    public var framePeriodMilliseconds: Double {
        measuredFramePeriodMilliseconds ?? configuredFramePeriodMilliseconds
    }

    /// Frames between polls on this link right now.
    public var stride: Int {
        LiveViewPollPacing.eventPollStride(
            roundTripMilliseconds: roundTripMilliseconds,
            framePeriodMilliseconds: framePeriodMilliseconds)
    }

    /// Counts one delivered frame at `now` (a monotonic clock) and answers whether a poll is due.
    public mutating func frameDelivered(atMilliseconds now: Double) -> Bool {
        if let last = lastFrameAtMilliseconds, !pollSinceLastFrame {
            // The frame after a poll waited for that poll; its gap is the poll's cost, which
            // `pollCompleted` already counted.
            let interval = now - last
            if interval > 0, interval <= Self.longestFramePeriodSampleMilliseconds {
                measuredFramePeriodMilliseconds = Self.smoothed(
                    measuredFramePeriodMilliseconds, interval)
            }
        }
        lastFrameAtMilliseconds = now
        pollSinceLastFrame = false
        framesSincePoll += 1
        guard framesSincePoll >= stride else { return false }
        framesSincePoll = 0
        return true
    }

    /// Folds in what one poll cost, from request to answer.
    public mutating func pollCompleted(roundTripMilliseconds sample: Double) {
        guard sample.isFinite, sample >= 0 else { return }
        roundTripMilliseconds = Self.smoothed(roundTripMilliseconds, sample)
        pollSinceLastFrame = true
    }

    private static func smoothed(_ previous: Double?, _ sample: Double) -> Double {
        guard let previous else { return sample }
        return previous + smoothing * (sample - previous)
    }
}
