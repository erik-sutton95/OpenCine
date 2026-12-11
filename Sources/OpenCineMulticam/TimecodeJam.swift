import Foundation
import OpenCineCore

/// Timecode jam (#454): one start written to every ready camera, then checked against what each
/// camera reports.
///
/// No supported body has a jam or sync operation: a jam is each camera's own timecode origin
/// write, dispatched together, so the cameras agree to within their write latency (a few frames),
/// never to a genlock. An integration supplies one `TimecodeJamTarget` per camera (its readiness,
/// its write and its read-back); this type plans, runs and verifies, the same for every app.
/// The rules are pinned by `Fixtures/multicam-timecode-jam.tsv`, which the Kotlin twin reads too.
public enum TimecodeJam {
    /// How long the runner waits after the writes before it reads each camera back: a picture
    /// header or two must arrive with the new count.
    public static let settle: Duration = .milliseconds(1500)

    /// The value written to a camera counting `framesPerSecond` (nil while unknown): a manual
    /// start's frame clamped to the rate (24 when unknown, the lowest, so the write is never out
    /// of range), or the phone's local time of day at `phoneSecondsOfDay`.
    public static func value(
        _ start: TimecodeJamStart, framesPerSecond: Int?, phoneSecondsOfDay: Double
    ) -> CameraTimecode {
        let rate = rate(framesPerSecond)
        switch start {
        case .manual(let value):
            return CameraTimecode(
                hours: value.hours, minutes: value.minutes, seconds: value.seconds,
                frames: min(value.frames, rate - 1))
        case .currentTime:
            return timecode(secondsOfDay: phoneSecondsOfDay, rate: rate)
        }
    }

    /// What one written camera's read-back says. The running timecode must be within a second of
    /// the expected count under Free Run (the write and the picture header each take a few frames)
    /// and within a frame under Rec Run (the count holds between takes). Without a running
    /// timecode, a stored origin that echoes the write is `stored`, anything else `written`.
    public static func verify(
        written: CameraTimecode, mode: TimecodeJamMode, framesPerSecond: Int?,
        elapsed: Duration, observed: CameraTimecode?, stored: Bool?
    ) -> TimecodeJamOutcome {
        guard let observed else { return stored == true ? .stored(written) : .written(written) }
        let rate = rate(framesPerSecond)
        let elapsedSeconds = mode == .freeRun ? seconds(elapsed) : 0
        let expected = (secondsOfDay(written, rate: rate) + elapsedSeconds)
            .truncatingRemainder(dividingBy: day)
        var difference = secondsOfDay(observed, rate: rate) - expected
        if difference > day / 2 { difference -= day }
        if difference <= -day / 2 { difference += day }
        let offset = roundHalfUp(difference * Double(rate))
        let tolerance = mode == .freeRun ? rate : 1
        guard abs(offset) <= tolerance else {
            return .mismatch(
                expected: timecode(secondsOfDay: expected, rate: rate), observed: observed)
        }
        return .verified(written, offsetFrames: offset)
    }

    /// The line under the panel: how many cameras took the jam, and how close the verified ones
    /// read to each other.
    public static func summary(_ outcomes: [TimecodeJamOutcome]) -> String {
        let jammed = outcomes.filter(\.isJammed).count
        guard jammed > 0 else {
            let tried = outcomes.contains {
                if case .skipped = $0 { return false }
                return true
            }
            return tried ? "No camera took the jam." : "No camera was ready to jam."
        }
        let noun = outcomes.count == 1 ? "camera" : "cameras"
        var line = "Jammed \(jammed) of \(outcomes.count) \(noun)"
        if let spread = spreadFrames(outcomes) {
            line +=
                spread == 0
                ? " · on the same frame" : " · within \(spread) frame\(spread == 1 ? "" : "s")"
        }
        return line
    }

    /// How far apart the verified cameras read, in frames; nil with fewer than two verified.
    public static func spreadFrames(_ outcomes: [TimecodeJamOutcome]) -> Int? {
        let offsets = outcomes.compactMap(\.offsetFrames)
        guard offsets.count > 1, let low = offsets.min(), let high = offsets.max() else {
            return nil
        }
        return high - low
    }

    /// Runs one jam: reads every target's readiness, writes the start to the ready ones together,
    /// waits `settle`, reads each written camera back and verifies it.
    ///
    /// - `phoneSecondsOfDay`: the phone's local time of day, read again right before each write so
    ///   a Current Time start is the moment that camera's write goes out.
    @MainActor
    public static func run(
        _ request: TimecodeJamRequest, targets: [any TimecodeJamTarget],
        clock: HostClock = .live, settle: Duration = TimecodeJam.settle,
        phoneSecondsOfDay: @escaping @MainActor @Sendable () -> Double
    ) async -> TimecodeJamReport {
        var cameras: [TimecodeJamCamera] = []
        for target in targets { cameras.append(await target.prepare()) }
        var outcomes: [Int: TimecodeJamOutcome] = [:]
        for camera in cameras where camera.readiness != .ready {
            outcomes[camera.slot] = .skipped(camera.readiness)
        }
        // Every write starts before any is awaited, so the cameras' counts start together.
        let writes = zip(targets, cameras).filter { $0.1.readiness == .ready }.map {
            target, camera in
            Task { @MainActor in
                let value = Self.value(
                    request.start, framesPerSecond: camera.framesPerSecond,
                    phoneSecondsOfDay: phoneSecondsOfDay())
                do {
                    try await target.write(mode: request.mode, origin: value)
                    return JamWrite(slot: camera.slot, value: value, at: clock.now())
                } catch {
                    let message = (error as? TimecodeJamRefusal)?.message
                    return JamWrite(
                        slot: camera.slot, value: value,
                        refusal: message ?? TimecodeJamRefusal.generic)
                }
            }
        }
        var written: [Int: JamWrite] = [:]
        for write in writes {
            let result = await write.value
            if let refusal = result.refusal {
                outcomes[result.slot] = .refused(refusal)
            } else {
                written[result.slot] = result
            }
        }
        if !written.isEmpty { try? await clock.sleep(settle) }
        for (target, camera) in zip(targets, cameras) {
            guard let write = written[camera.slot] else { continue }
            let readBack = await target.readBack(origin: write.value)
            outcomes[camera.slot] = verify(
                written: write.value, mode: request.mode, framesPerSecond: camera.framesPerSecond,
                elapsed: clock.now() - (write.at ?? clock.now()), observed: readBack.running,
                stored: readBack.stored)
        }
        return TimecodeJamReport(request: request, cameras: cameras, outcomes: outcomes)
    }

    /// One camera's write: when it was taken, or why not.
    private struct JamWrite: Sendable {
        var slot: Int
        var value: CameraTimecode
        var at: MonotonicInstant?
        var refusal: String?
    }

    // MARK: Arithmetic

    private static let day: Double = 86_400

    private static func rate(_ framesPerSecond: Int?) -> Int {
        guard let framesPerSecond, framesPerSecond > 0 else { return 24 }
        return framesPerSecond
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private static func secondsOfDay(_ value: CameraTimecode, rate: Int) -> Double {
        Double(value.hours * 3600 + value.minutes * 60 + value.seconds)
            + Double(value.frames) / Double(rate)
    }

    /// Time of day as a timecode at `rate`, the frame rounded down (a hair of slack keeps a
    /// decimal fraction such as 0.6 s at 25 fps on its frame).
    private static func timecode(secondsOfDay: Double, rate: Int) -> CameraTimecode {
        var seconds = secondsOfDay.truncatingRemainder(dividingBy: day)
        if seconds < 0 { seconds += day }
        let whole = Int(seconds.rounded(.down))
        let fraction = (seconds - Double(whole)) * Double(rate) + 1e-6
        let frames = min(Int(fraction.rounded(.down)), rate - 1)
        return CameraTimecode(
            hours: whole / 3600, minutes: whole / 60 % 60, seconds: whole % 60, frames: frames)
    }

    /// Rounds half up on both platforms (Kotlin's `roundToInt` and Swift's `rounded()` differ at
    /// a half).
    private static func roundHalfUp(_ value: Double) -> Int { Int((value + 0.5).rounded(.down)) }

    /// `HH:MM:SS:FF`.
    public static func label(_ value: CameraTimecode) -> String {
        [value.hours, value.minutes, value.seconds, value.frames]
            .map { $0 < 10 ? "0\($0)" : String($0) }.joined(separator: ":")
    }
}

/// Rec Run counts only while recording; Free Run counts all the time.
public enum TimecodeJamMode: String, CaseIterable, Hashable, Sendable {
    case recRun = "Rec Run"
    case freeRun = "Free Run"

    public var label: String { rawValue }
}

/// Where the jammed count starts: a manual `HH:MM:SS:FF` or the phone's time of day.
public enum TimecodeJamStart: Hashable, Sendable {
    case manual(CameraTimecode)
    /// The phone's local time of day at each camera's write.
    case currentTime

    /// The panel's presets: 00:00:00:00, 01:00:00:00, 10:00:00:00 and Current Time.
    public static let presets: [TimecodeJamStart] = [
        .manual(CameraTimecode(hours: 0, minutes: 0, seconds: 0, frames: 0)),
        .manual(CameraTimecode(hours: 1, minutes: 0, seconds: 0, frames: 0)),
        .manual(CameraTimecode(hours: 10, minutes: 0, seconds: 0, frames: 0)),
        .currentTime,
    ]

    public static let currentTimeLabel = "Current Time"

    /// `HH:MM:SS:FF`, or `Current Time`.
    public var label: String {
        switch self {
        case .manual(let value): TimecodeJam.label(value)
        case .currentTime: Self.currentTimeLabel
        }
    }

    /// The start a label names: `Current Time` (any case), or `HH:MM:SS:FF` with two digits a
    /// field inside hour 0 to 23, minute and second 0 to 59 and frame 0 to 29 (each camera clamps
    /// the frame to its rate when written).
    public init?(label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased() == Self.currentTimeLabel.lowercased() {
            self = .currentTime
            return
        }
        let fields = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 4,
            fields.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else { return nil }
        let values = fields.compactMap { Int($0) }
        guard values.count == 4, values[0] < 24, values[1] < 60, values[2] < 60, values[3] < 30
        else { return nil }
        self = .manual(
            CameraTimecode(
                hours: values[0], minutes: values[1], seconds: values[2], frames: values[3]))
    }
}

/// One jam: the mode and the start.
public struct TimecodeJamRequest: Hashable, Sendable {
    public var mode: TimecodeJamMode
    public var start: TimecodeJamStart

    public init(mode: TimecodeJamMode = .freeRun, start: TimecodeJamStart = .currentTime) {
        self.mode = mode
        self.start = start
    }
}

/// Whether a camera can take a jam now.
public enum TimecodeJamReadiness: String, Hashable, Sendable {
    case ready
    /// The body refuses timecode writes during a take.
    case recording
    /// Recording timecode is off: the body refuses the run mode and the origin.
    case timecodeOff
    /// No open link (not connected, reconnecting or lent to Live View), or no timecode control.
    case unavailable

    /// Why the camera is skipped; nil when ready.
    public var reason: String? {
        switch self {
        case .ready: nil
        case .recording: "Recording"
        case .timecodeOff: "Rec TC is off"
        case .unavailable: "Not connected"
        }
    }
}

/// One camera as the panel lists it.
public struct TimecodeJamCamera: Hashable, Sendable {
    public var slot: Int
    public var name: String
    public var readiness: TimecodeJamReadiness
    /// The nominal rate the count runs at (24, 25 or 30 for every rate of those families); nil
    /// while unknown.
    public var framesPerSecond: Int?

    public init(
        slot: Int, name: String, readiness: TimecodeJamReadiness, framesPerSecond: Int? = nil
    ) {
        self.slot = slot
        self.name = name
        self.readiness = readiness
        self.framesPerSecond = framesPerSecond
    }
}

/// What a camera reports after its write.
public struct TimecodeJamReadBack: Hashable, Sendable {
    /// The running count from the camera's picture header; nil when none arrived.
    public var running: CameraTimecode?
    /// Whether the camera's stored origin echoes the write; nil when it cannot say.
    public var stored: Bool?

    public init(running: CameraTimecode? = nil, stored: Bool? = nil) {
        self.running = running
        self.stored = stored
    }
}

/// A camera's refusal of a jam write, in the operator's words.
public struct TimecodeJamRefusal: Error, Hashable, Sendable {
    public var message: String

    public init(_ message: String) { self.message = message }

    /// The note for a write that failed without a camera's own reason.
    public static let generic = "The camera did not take the timecode."
}

/// How one camera's jam ended.
public enum TimecodeJamOutcome: Hashable, Sendable {
    case skipped(TimecodeJamReadiness)
    case refused(String)
    /// The running count read within tolerance; `offsetFrames` is how far ahead it read.
    case verified(CameraTimecode, offsetFrames: Int)
    /// The running count read outside tolerance.
    case mismatch(expected: CameraTimecode, observed: CameraTimecode)
    /// The stored origin echoes the write, but no running count arrived.
    case stored(CameraTimecode)
    /// The camera took the write; nothing read it back.
    case written(CameraTimecode)

    /// The camera took the jam: verified, stored or written.
    public var isJammed: Bool {
        switch self {
        case .verified, .stored, .written: true
        case .skipped, .refused, .mismatch: false
        }
    }

    public var offsetFrames: Int? {
        if case .verified(_, let offset) = self { return offset }
        return nil
    }

    /// The camera row's line after a jam.
    public var label: String {
        switch self {
        case .skipped(.recording): "Skipped: recording"
        case .skipped(.timecodeOff): "Skipped: Rec TC is off"
        case .skipped: "Skipped: not connected"
        case .refused(let message): message
        case .verified(_, let offset):
            switch offset {
            case 0: "Verified, on time"
            case 1: "Verified, +1 frame"
            case -1: "Verified, -1 frame"
            default: offset > 0 ? "Verified, +\(offset) frames" : "Verified, \(offset) frames"
            }
        case .mismatch(let expected, let observed):
            "Shows \(TimecodeJam.label(observed)), expected \(TimecodeJam.label(expected))"
        case .stored(let value): "Set to \(TimecodeJam.label(value)), running timecode not seen"
        case .written(let value): "Set to \(TimecodeJam.label(value)), not read back"
        }
    }
}

/// One finished jam.
public struct TimecodeJamReport: Hashable, Sendable {
    public var request: TimecodeJamRequest
    public var cameras: [TimecodeJamCamera]
    public var outcomes: [Int: TimecodeJamOutcome]

    public init(
        request: TimecodeJamRequest, cameras: [TimecodeJamCamera],
        outcomes: [Int: TimecodeJamOutcome]
    ) {
        self.request = request
        self.cameras = cameras
        self.outcomes = outcomes
    }

    /// The outcomes in camera order.
    public var ordered: [TimecodeJamOutcome] { cameras.compactMap { outcomes[$0.slot] } }

    public var summary: String { TimecodeJam.summary(ordered) }
}

/// One camera's side of a jam, supplied by its integration.
@MainActor
public protocol TimecodeJamTarget: AnyObject, Sendable {
    /// The camera's readiness now (it may read the camera).
    func prepare() async -> TimecodeJamCamera
    /// Writes the run mode, then the origin. Throws `TimecodeJamRefusal` with the camera's reason.
    func write(mode: TimecodeJamMode, origin: CameraTimecode) async throws
    /// The camera's running count and whether its stored origin echoes `origin`.
    func readBack(origin: CameraTimecode) async -> TimecodeJamReadBack
}
