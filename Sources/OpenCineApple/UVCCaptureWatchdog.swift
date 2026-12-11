#if canImport(Foundation)
    import Foundation

    /// Decides when an HDMI capture session must be restarted (S10-017, S14-006).
    ///
    /// Changing the format or opening a menu on the camera drops its HDMI output for a moment,
    /// and many capture devices then stop delivering frames without any error until replugged.
    /// The watchdog restarts the session when frames stop, when the session reports a runtime
    /// error, and when an interruption ends without the session resuming. A session that keeps
    /// failing is retried less and less often, so a device with no signal behind it is not
    /// restarted many times a second.
    ///
    /// A value on a manual clock: the owner passes monotonic seconds, polls it, and restarts the
    /// session when it answers `.restart`, then reports `sessionStarted`.
    public struct UVCCaptureWatchdog: Equatable, Sendable {
        public enum Reason: Equatable, Sendable {
            /// The session started but no frame arrived.
            case noFirstFrame
            /// Frames were arriving and stopped.
            case framesStopped
            /// The session reported a runtime error.
            case runtimeError
        }

        public enum Action: Equatable, Sendable {
            case none
            case restart(Reason)
        }

        private enum Phase: Equatable, Sendable {
            /// No session wanted (stopped, or no device attached).
            case idle
            case waitingForFirstFrame(since: Double)
            case streaming(lastFrame: Double)
            case failed(since: Double)
            case interrupted
            /// A restart was answered and the owner has not reported the new session yet.
            case restarting
        }

        /// How long a started session may take to deliver its first frame.
        public var startupTimeout: Double = 4
        /// How long a streaming session may go without a frame. Long against any frame interval
        /// a monitor feed has (24p is 42 ms), short against an operator staring at a frozen frame.
        public var stallTimeout: Double = 2
        /// The longest wait between restarts of a session that keeps failing.
        public var maximumBackoff: Double = 16

        private var phase: Phase = .idle
        /// Restarts in a row that did not bring a frame back.
        private var failedRestarts = 0
        /// Every restart this watchdog asked for, for diagnostics.
        public private(set) var restarts = 0

        public init() {}

        /// Whether the session is interrupted (another app holds the camera).
        public var isInterrupted: Bool { phase == .interrupted }

        /// A session was started, or restarted, at `now`.
        public mutating func sessionStarted(at now: Double) {
            phase = .waitingForFirstFrame(since: now)
        }

        /// A frame arrived at `now`. Returns true for the first frame since the session started,
        /// the moment the picture is really live.
        @discardableResult
        public mutating func frameArrived(at now: Double) -> Bool {
            let first: Bool
            switch phase {
            case .waitingForFirstFrame, .failed, .restarting, .idle: first = true
            case .streaming, .interrupted: first = false
            }
            phase = .streaming(lastFrame: now)
            failedRestarts = 0
            return first
        }

        /// The session reported a runtime error at `now`.
        public mutating func runtimeError(at now: Double) {
            switch phase {
            case .idle, .interrupted, .restarting: return
            case .waitingForFirstFrame, .streaming, .failed: phase = .failed(since: now)
            }
        }

        /// The session was interrupted: nothing is restarted until the interruption ends.
        public mutating func interrupted() {
            guard phase != .idle else { return }
            phase = .interrupted
        }

        /// The interruption ended at `now`: the session should resume by itself, and is restarted
        /// if no frame follows.
        public mutating func interruptionEnded(at now: Double) {
            guard phase == .interrupted else { return }
            phase = .waitingForFirstFrame(since: now)
        }

        /// No session is wanted any more: the source stopped or the device went away.
        public mutating func stopped() {
            phase = .idle
            failedRestarts = 0
        }

        /// What to do at `now`.
        public mutating func poll(at now: Double) -> Action {
            switch phase {
            case .idle, .interrupted, .restarting:
                return .none
            case .streaming(let lastFrame):
                guard now - lastFrame >= stallTimeout else { return .none }
                return restart(.framesStopped, counted: false)
            case .waitingForFirstFrame(let since):
                guard now - since >= backoff(after: failedRestarts) else { return .none }
                return restart(.noFirstFrame, counted: true)
            case .failed(let since):
                let wait = failedRestarts == 0 ? 0 : backoff(after: failedRestarts - 1)
                guard now - since >= wait else { return .none }
                return restart(.runtimeError, counted: true)
            }
        }

        private func backoff(after failures: Int) -> Double {
            min(startupTimeout * pow(2, Double(min(failures, 16))), maximumBackoff)
        }

        private mutating func restart(_ reason: Reason, counted: Bool) -> Action {
            phase = .restarting
            restarts += 1
            if counted { failedRestarts += 1 }
            return .restart(reason)
        }
    }

    /// Passes each new picture and drops the repeats a capture device sends when it runs faster
    /// than the camera (S10-016): 24p captured at 60 Hz arrives as 3:2 repeats. The repeats cost
    /// a render each and inflate the measured rate; dropping them leaves only the camera's own
    /// frames, so the measured rate is the source's real rate.
    ///
    /// A still picture (colour bars, a menu card) is still passed every `keepaliveInterval`, so
    /// a still feed never reads as a dead one. Pictures are compared by `CaptureFrameFingerprint`.
    public struct CaptureFrameRepeatFilter: Equatable, Sendable {
        public var keepaliveInterval: Double = 0.5
        private var lastFingerprint: UInt64?
        private var lastPassedAt: Double?

        public init() {}

        /// Whether the picture with `fingerprint`, arriving at `now` (monotonic seconds), goes on.
        /// A nil fingerprint (an unreadable layout) always goes on.
        public mutating func admits(fingerprint: UInt64?, at now: Double) -> Bool {
            if let fingerprint, fingerprint == lastFingerprint, let lastPassedAt,
                now - lastPassedAt < keepaliveInterval
            {
                return false
            }
            lastFingerprint = fingerprint
            lastPassedAt = now
            return true
        }

        /// Forgets the last picture: the next one always passes.
        public mutating func reset() {
            lastFingerprint = nil
            lastPassedAt = nil
        }
    }
#endif
