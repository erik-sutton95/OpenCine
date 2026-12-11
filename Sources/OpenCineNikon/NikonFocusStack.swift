import Foundation

/// Which way an app-driven focus stack walks the lens.
public enum NikonFocusStackDirection: String, CaseIterable, Sendable {
    case near
    case infinity

    public var label: String {
        switch self {
        case .near: "Near"
        case .infinity: "Infinity"
        }
    }

    /// MfDrive p1: 1 drives toward the nearest distance, 2 toward infinity.
    public var towardNear: Bool { self == .near }
}

/// The operator's choices for an app-driven focus stack (#458): how many frames, how far the lens
/// moves between them, and which way. App state, not camera state: no Nikon property sets them. The
/// body's own focus shift keeps its settings in the camera menu (see `NikonOpenCapture`).
///
/// Kotlin twin: `NikonFocusStack`, checked against `Fixtures/nikon-focus-stack.tsv`.
public struct NikonFocusStackSettings: Equatable, Sendable {
    public static let frameRange = 2...100
    public static let defaultFrames = 5
    public static let stepOptions = [1, 2, 4, 8, 16, 32]
    public static let defaultStep = 4
    /// MfDrive pulses per step unit, so step 4 moves the lens 40 pulses. [verify-on-HW: depth of
    /// field overlap at each step on a macro and a standard lens]
    public static let pulsesPerStep: UInt32 = 10

    public let frames: Int
    public let step: Int
    public let direction: NikonFocusStackDirection

    /// Frames are clamped to 2...100; a step off the ladder snaps to the largest rung not above
    /// it (1 at least).
    public init(
        frames: Int = defaultFrames, step: Int = defaultStep,
        direction: NikonFocusStackDirection = .infinity
    ) {
        self.frames = min(max(frames, Self.frameRange.lowerBound), Self.frameRange.upperBound)
        self.step = Self.stepOptions.last { $0 <= step } ?? Self.stepOptions[0]
        self.direction = direction
    }

    /// The MfDrive amount between two frames.
    public var pulses: UInt32 { UInt32(step) * Self.pulsesPerStep }

    /// The rung `delta` places along the step ladder from `step`, held at both ends.
    public static func step(after step: Int, by delta: Int) -> Int {
        let index = stepOptions.lastIndex { $0 <= step } ?? 0
        return stepOptions[min(max(index + delta, 0), stepOptions.count - 1)]
    }

    /// Why a stack cannot start now, or nil when it can. The app steps the lens with MfDrive, which
    /// the body only accepts in AF-S and AF-C (`MFDriveEligibility`); frames are released without
    /// the AF step so each one keeps the focus the drive set.
    public static func blockedReason(isPhotography: Bool, focusMode: String?) -> String? {
        guard isPhotography else {
            return "Focus stacking takes stills: switch the camera to photo mode."
        }
        switch MFDriveEligibility.resolve(focusMode: focusMode) {
        case .drivable: return nil
        case .blockedByContinuousAF:
            return "Set focus to AF-S or AF-C: AF-F refocuses between frames."
        case .unavailable:
            return focusMode == nil
                ? "Waiting for the camera's focus mode."
                : "Set focus to AF-S or AF-C: in MF the lens ring owns focus and the app cannot"
                    + " step it."
        }
    }
}

/// How one lens step ended, as a focus stack sees it.
public enum NikonFocusStackDrive: Equatable, Sendable {
    /// The lens moved the whole step.
    case moved
    /// MfDrive_Step_End: the lens reached the end of its travel.
    case reachedLimit
    /// MfDrive_Step_Insufficiency: the step is below what the lens can move.
    case stepTooSmall
    /// The body refused or did not confirm the drive.
    case refused
}

#if canImport(Darwin) && canImport(os)
    extension NikonFocusStackDrive {
        public init(_ outcome: NativeCameraSession.MFDriveOutcome) {
            switch outcome {
            case .complete: self = .moved
            case .endOfTravel: self = .reachedLimit
            case .stepTooSmall: self = .stepTooSmall
            case .refused: self = .refused
            }
        }
    }
#endif

/// How a focus stack ended.
public enum NikonFocusStackOutcome: Equatable, Sendable {
    public enum Failure: Equatable, Sendable {
        case releaseFailed
        case lensDidNotMove
        case stepTooSmall
    }

    case completed(frames: Int)
    /// The lens reached the end of its travel; the frame there was taken.
    case reachedFocusLimit(frames: Int)
    case cancelled(frames: Int)
    case failed(frames: Int, reason: Failure)

    /// Frames taken before the end.
    public var frames: Int {
        switch self {
        case .completed(let frames), .reachedFocusLimit(let frames), .cancelled(let frames),
            .failed(let frames, _):
            frames
        }
    }

    /// The notice the shells show when the stack ends.
    public var message: String {
        let count = "\(frames) frame\(frames == 1 ? "" : "s")"
        switch self {
        case .completed: return "Focus stack done: \(count)."
        case .reachedFocusLimit: return "Focus stack reached the focus limit after \(count)."
        case .cancelled:
            return frames == 0
                ? "Focus stack cancelled before the first frame."
                : "Focus stack cancelled after \(count)."
        case .failed(_, let reason):
            let why =
                switch reason {
                case .releaseFailed: "the camera refused the release."
                case .lensDidNotMove:
                    "the lens did not move. Check the focus mode is AF-S or AF-C."
                case .stepTooSmall:
                    "the step is too small for this lens. Choose a larger step."
                }
            return "Focus stack stopped after \(count): \(why)"
        }
    }
}

/// One app-driven focus stack (#458, S07-014): take a frame, step the lens, repeat, and stop at
/// the frame count, at the focus limit, on Cancel or on a failure.
///
/// The shell performs each action and reports how it ended; the answer is the next action. Shoot
/// with `preserveFocus` so the release skips its AF step. A cancel never interrupts the action in
/// flight: the frame being taken is kept and the lens finishes its step, then the run ends. At the
/// focus limit one more frame is taken there, since the lens moved part of a step to reach it.
/// A refused drive is retried after a short pause, up to `driveAttempts` tries per step.
///
/// Kotlin twin: `NikonFocusStack.Run`, checked against `Fixtures/nikon-focus-stack.tsv`.
public struct NikonFocusStackRun: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Release one frame (1-based) and report `shotEnded`.
        case shoot(frame: Int)
        /// Run MfDrive and report `driveEnded`.
        case drive(towardNear: Bool, pulses: UInt32)
        /// Wait `NikonFocusStackRun.retryPauseSeconds`, then report `pauseEnded`.
        case pause
        /// The run is over.
        case finished(NikonFocusStackOutcome)
    }

    /// Tries per step before a refusing lens ends the stack.
    public static let driveAttempts = 3
    /// The pause between a refused drive and its retry.
    public static let retryPauseSeconds = 0.5

    public let settings: NikonFocusStackSettings
    public private(set) var framesTaken = 0
    public private(set) var outcome: NikonFocusStackOutcome?
    public private(set) var isCancelRequested = false
    private var started = false
    private var atFocusLimit = false
    private var driveTries = 0

    public init(settings: NikonFocusStackSettings) {
        self.settings = settings
    }

    /// Started and not yet finished.
    public var isRunning: Bool { started && outcome == nil }

    /// "3/5": frames taken of the frames asked for.
    public var progressLabel: String { "\(framesTaken)/\(settings.frames)" }

    /// The first action; nil when this run already started.
    public mutating func start() -> Action? {
        guard !started else { return nil }
        started = true
        return .shoot(frame: 1)
    }

    /// Asks the run to end after the action in flight.
    public mutating func cancel() {
        guard isRunning else { return }
        isCancelRequested = true
    }

    public mutating func shotEnded(succeeded: Bool) -> Action? {
        guard isRunning else { return nil }
        guard succeeded else { return finish(.failed(frames: framesTaken, reason: .releaseFailed)) }
        framesTaken += 1
        if framesTaken >= settings.frames { return finish(.completed(frames: framesTaken)) }
        if atFocusLimit { return finish(.reachedFocusLimit(frames: framesTaken)) }
        if isCancelRequested { return finish(.cancelled(frames: framesTaken)) }
        driveTries = 1
        return drive
    }

    public mutating func driveEnded(_ result: NikonFocusStackDrive) -> Action? {
        guard isRunning else { return nil }
        if isCancelRequested { return finish(.cancelled(frames: framesTaken)) }
        switch result {
        case .moved:
            return .shoot(frame: framesTaken + 1)
        case .reachedLimit:
            atFocusLimit = true
            return .shoot(frame: framesTaken + 1)
        case .stepTooSmall:
            return finish(.failed(frames: framesTaken, reason: .stepTooSmall))
        case .refused:
            guard driveTries < Self.driveAttempts else {
                return finish(.failed(frames: framesTaken, reason: .lensDidNotMove))
            }
            return .pause
        }
    }

    public mutating func pauseEnded() -> Action? {
        guard isRunning else { return nil }
        if isCancelRequested { return finish(.cancelled(frames: framesTaken)) }
        driveTries += 1
        return drive
    }

    private var drive: Action {
        .drive(towardNear: settings.direction.towardNear, pulses: settings.pulses)
    }

    private mutating func finish(_ result: NikonFocusStackOutcome) -> Action {
        outcome = result
        return .finished(result)
    }
}
