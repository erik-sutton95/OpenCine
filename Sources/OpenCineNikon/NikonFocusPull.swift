import Foundation

/// One focus pull mark: where the AF point goes, normalized 0...1 from the camera frame's top
/// leading corner (the camera's own orientation, never a mirrored monitor's), and how long focus
/// holds there in a sequence before the pull moves on.
public struct NikonFocusPullPoint: Equatable, Sendable, Identifiable {
    /// Stable for the mark's life; the operator sees its position in the list instead.
    public let id: Int
    public fileprivate(set) var x: Double
    public fileprivate(set) var y: Double
    /// Seconds, one of `NikonFocusPullPlan.holdOptions`.
    public fileprivate(set) var hold: Double
}

/// The operator's marks for a focus pull between AF points (the PULL / SEQ panel). Kotlin twin:
/// `NikonFocusPullPlan` in `nikon`.
public struct NikonFocusPullPlan: Equatable, Sendable {
    /// Six covers any real shot; a seventh mark drops the oldest.
    public static let maxPoints = 6
    /// The hold ladder, in seconds.
    public static let holdOptions: [Double] = [0.5, 1, 2, 3, 5, 8]
    public static let defaultHold: Double = 2

    public private(set) var points: [NikonFocusPullPoint] = []
    /// NEW HOLD: the hold a newly added mark takes.
    public private(set) var newHold: Double = defaultHold
    private var nextID = 1

    public init() {}

    /// Adds a mark at the end, clamped to the picture, with the NEW HOLD.
    @discardableResult
    public mutating func add(x: Double, y: Double) -> NikonFocusPullPoint {
        let point = NikonFocusPullPoint(id: nextID, x: Self.unit(x), y: Self.unit(y), hold: newHold)
        nextID += 1
        points.append(point)
        if points.count > Self.maxPoints { points.removeFirst(points.count - Self.maxPoints) }
        return point
    }

    /// Moves a mark (a drag while the pull is idle), clamped to the picture.
    public mutating func move(_ id: Int, x: Double, y: Double) {
        guard let index = points.firstIndex(where: { $0.id == id }) else { return }
        points[index].x = Self.unit(x)
        points[index].y = Self.unit(y)
    }

    /// Sets one mark's hold; a value off the ladder is ignored.
    public mutating func setHold(_ seconds: Double, for id: Int) {
        guard Self.holdOptions.contains(seconds),
            let index = points.firstIndex(where: { $0.id == id })
        else { return }
        points[index].hold = seconds
    }

    /// Sets the NEW HOLD; a value off the ladder is ignored.
    public mutating func setNewHold(_ seconds: Double) {
        guard Self.holdOptions.contains(seconds) else { return }
        newHold = seconds
    }

    public mutating func remove(_ id: Int) {
        points.removeAll { $0.id == id }
    }

    public mutating func removeAll() {
        points.removeAll()
    }

    /// "0.5 s", "2 s".
    public static func holdLabel(_ seconds: Double) -> String {
        let whole = seconds.rounded() == seconds
        return (whole ? String(Int(seconds)) : String(seconds)) + " s"
    }

    /// The ladder hold a label names, or nil.
    public static func hold(label: String) -> Double? {
        holdOptions.first { holdLabel($0) == label }
    }

    private static func unit(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0.5
    }
}

/// How the body lands each mark, from the focus mode the pull starts in.
public enum NikonFocusPullRoute: Equatable, Sendable {
    /// The body's continuous AF chases the moved point; a hold starts when the live view header
    /// says AF stopped driving. From video AF-S the pull runs in AF-F and puts AF-S back after.
    case continuous(restoresAFS: Bool)
    /// `AfDrive` after each area move, and `DeviceReady` answers landed or out of focus. Stills
    /// live view runs no continuous AF without a half-press, so photo mode always takes this.
    case drivePerPoint
    /// Nothing to land a mark with; the reason is operator copy.
    case unavailable(String)

    /// The movie focus mode a pull from AF-S runs in.
    public static let pullFocusMode = "AF-F"

    public var canRun: Bool {
        if case .unavailable = self { false } else { true }
    }

    /// The route for the active side's focus mode (`activeFocusMode(photography:)`).
    public static func resolve(focusMode: String?, photography: Bool) -> NikonFocusPullRoute {
        guard let mode = focusMode, !mode.isEmpty else {
            return .unavailable("Focus mode not read yet.")
        }
        if StillCapturePolicy.isManualFocusMode(mode) {
            return .unavailable("Focus pull needs an AF mode; the body is in MF.")
        }
        if photography { return .drivePerPoint }
        switch mode {
        case "AF-S": return .continuous(restoresAFS: true)
        case "AF-C", "AF-F": return .continuous(restoresAFS: false)
        default: return .drivePerPoint
        }
    }
}

/// PULL steps one mark per press, timed by the operator; SEQ runs every mark with its hold.
public enum NikonFocusPullMode: String, CaseIterable, Equatable, Sendable {
    case pull
    case sequence

    public var label: String {
        switch self {
        case .pull: "PULL"
        case .sequence: "SEQ"
        }
    }
}

/// One focus pull, as a state machine the shell drives from its control safe point: ask `next`
/// for the command to send, send it, report the answer and each live view frame through
/// `handle`. It never sends a second command while one is out. Kotlin twin: `NikonFocusPullRun`.
public struct NikonFocusPullRun: Equatable, Sendable {
    /// Seconds after an area move with no AF drive reported: the mark was already in focus.
    public static let quietLanding: Double = 0.4
    /// Seconds after an area move before the hold starts even if AF still reports driving.
    public static let landingTimeout: Double = 4

    public enum Action: Equatable, Sendable {
        /// Write the movie focus mode before the first mark.
        case setFocusMode(String)
        /// `ChangeAfArea` to the mark; with `drive`, `AfDrive` after it and drain `DeviceReady`.
        case moveArea(index: Int, x: Double, y: Double, drive: Bool)
        /// Put the movie focus mode back.
        case restoreFocusMode(String)
        /// Nothing to send now.
        case wait
        /// The pull is over; the shell drops the run.
        case finished(Outcome)
    }

    public enum Outcome: Equatable, Sendable {
        case completed
        case cancelled
        case failed(String)
    }

    public enum Event: Equatable, Sendable {
        /// The camera accepted the command `next` returned.
        case commandSucceeded
        /// A driven mark's AF answer: landed, or out of focus.
        case afResult(landed: Bool)
        /// The camera refused the command, or the link failed; the reason is operator copy.
        case commandFailed(String)
        /// A live view frame's focus-driving status (`PTPLiveViewFocusInfo.focusDriving`).
        case frame(driving: Bool?)
        /// The operator asked for the next mark (PULL), or to cut a hold short (SEQ).
        case nextMark
        case cancel
    }

    public enum Status: Equatable, Sendable {
        case preparing
        case moving(Int)
        case landing(Int)
        case holding(Int)
        case waitingForNext(Int)
        case restoring
        case finished(Outcome)
    }

    private enum Command: Equatable, Sendable {
        case switchMode
        case move(Int)
        case restore
    }

    private enum Phase: Equatable, Sendable {
        case start
        case move(Int)
        case inFlight(Command)
        case landing(Int, since: Double, sawDriving: Bool)
        case holding(Int, until: Double)
        case waitingForNext(Int)
        case restore
        case done(Outcome)
    }

    public let points: [NikonFocusPullPoint]
    public let route: NikonFocusPullRoute
    public let mode: NikonFocusPullMode
    /// Marks whose AF answered out of focus, by index.
    public private(set) var missed: [Int] = []
    private var phase: Phase = .start
    private var switched = false
    private var stop: Outcome?

    /// Nil when there is no mark or the route cannot run.
    public init?(plan: NikonFocusPullPlan, route: NikonFocusPullRoute, mode: NikonFocusPullMode) {
        guard !plan.points.isEmpty, route.canRun else { return nil }
        points = plan.points
        self.route = route
        self.mode = mode
    }

    public var status: Status {
        switch phase {
        case .start: .preparing
        case .move(let index): .moving(index)
        case .inFlight(.switchMode): .preparing
        case .inFlight(.move(let index)): .moving(index)
        case .inFlight(.restore), .restore: .restoring
        case .landing(let index, _, _): .landing(index)
        case .holding(let index, _): .holding(index)
        case .waitingForNext(let index): .waitingForNext(index)
        case .done(let outcome): .finished(outcome)
        }
    }

    /// False once the pull finished, was cancelled or failed.
    public var isRunning: Bool {
        if case .finished = status { false } else { true }
    }

    /// The mark the pull is on or heading to, for the transport and the picture.
    public var activeIndex: Int? {
        switch status {
        case .moving(let index), .landing(let index), .holding(let index), .waitingForNext(let index):
            index
        default: nil
        }
    }

    /// The next command to send. `focusMode` is the body's current movie focus mode readback,
    /// so the restore can be skipped when the operator changed the mode during the pull.
    public mutating func next(now: Double, focusMode: String?) -> Action {
        switch phase {
        case .start:
            if case .continuous(restoresAFS: true) = route {
                phase = .inFlight(.switchMode)
                return .setFocusMode(NikonFocusPullRoute.pullFocusMode)
            }
            return move(to: 0)
        case .move(let index):
            return move(to: index)
        case .landing(let index, let since, _):
            // A stalled feed or a lens that never settles still moves the pull on.
            guard now - since >= Self.landingTimeout else { return .wait }
            arrive(at: index, now: now)
            return next(now: now, focusMode: focusMode)
        case .holding(let index, let until):
            guard now >= until else { return .wait }
            return move(to: index + 1)
        case .restore:
            if switched, focusMode == NikonFocusPullRoute.pullFocusMode {
                phase = .inFlight(.restore)
                return .restoreFocusMode("AF-S")
            }
            phase = .done(stop ?? .completed)
            return next(now: now, focusMode: focusMode)
        case .inFlight, .waitingForNext:
            return .wait
        case .done(let outcome):
            return .finished(outcome)
        }
    }

    public mutating func handle(_ event: Event, now: Double) {
        switch (phase, event) {
        case (.done, _), (.inFlight(.restore), .cancel), (.restore, .cancel):
            return
        case (.inFlight, .cancel):
            // The command already out finishes first; its answer ends the pull.
            stop = stop ?? .cancelled
        case (_, .cancel):
            stop = .cancelled
            phase = .restore
        case (.inFlight(.restore), .commandSucceeded), (.inFlight(.restore), .afResult):
            phase = .done(stop ?? .completed)
        case (.inFlight(.restore), .commandFailed(let reason)):
            phase = .done(stop ?? .failed(reason))
        case (.inFlight(.switchMode), .commandSucceeded), (.inFlight(.switchMode), .afResult):
            switched = true
            phase = stop == nil ? .move(0) : .restore
        case (.inFlight(.move(let index)), .commandSucceeded):
            if stop != nil {
                phase = .restore
            } else if route == .drivePerPoint {
                arrive(at: index, now: now)
            } else {
                phase = .landing(index, since: now, sawDriving: false)
            }
        case (.inFlight(.move(let index)), .afResult(let landed)):
            if !landed { missed.append(index) }
            if stop != nil { phase = .restore } else { arrive(at: index, now: now) }
        case (.inFlight, .commandFailed(let reason)):
            stop = stop ?? .failed(reason)
            phase = .restore
        case (.landing(let index, let since, let sawDriving), .frame(let driving)):
            if driving == true {
                phase = .landing(index, since: since, sawDriving: true)
            } else if sawDriving || now - since >= Self.quietLanding {
                arrive(at: index, now: now)
            }
        case (.holding(let index, _), .nextMark), (.waitingForNext(let index), .nextMark):
            phase = .move(index + 1)
        default:
            return
        }
    }

    private mutating func move(to index: Int) -> Action {
        guard index < points.count else {
            phase = .restore
            return .wait
        }
        let point = points[index]
        phase = .inFlight(.move(index))
        return .moveArea(index: index, x: point.x, y: point.y, drive: route == .drivePerPoint)
    }

    private mutating func arrive(at index: Int, now: Double) {
        if index >= points.count - 1 {
            phase = .restore
        } else if mode == .pull {
            phase = .waitingForNext(index)
        } else {
            phase = .holding(index, until: now + points[index].hold)
        }
    }
}
