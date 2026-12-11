import Foundation

// App-timed interval sequences (#459). The body's own interval timer (open capture sort 1, see
// `NikonOpenCapture`) runs only its menu settings, since no MTP property sets the interval, shot
// count or start time, and it refuses Bulb and Time. So the app times its own sequence: release,
// hold Bulb or Time open for the chosen seconds, wait, repeat. Nikon MTP spec (ZR, Z9, Z8, Z6III,
// Zf). Kotlin twin: `NikonIntervalSequence` in `Android/nikon`; both read
// `Fixtures/nikon-interval-sequence.tsv`.

/// How each frame of a sequence is exposed.
public enum NikonIntervalShutter: String, CaseIterable, Sendable {
    /// The camera's shutter setting: a plain release.
    case camera
    /// ShutterSpeed Bulb, held open by the app for the open time.
    case bulb
    /// ShutterSpeed Time, opened and closed by the app like Bulb. [verify-on-HW]
    case time

    public var label: String {
        switch self {
        case .camera: "Camera"
        case .bulb: "Bulb"
        case .time: "Time"
        }
    }

    /// The `ShutterSpeed` (0xD100) label the body must show; nil for the camera's own setting.
    public var shutterLabel: String? {
        switch self {
        case .camera: nil
        case .bulb: "Bulb"
        case .time: "Time"
        }
    }

    /// Bulb and Time: the app holds the shutter open.
    public var isOpenExposure: Bool { self != .camera }
}

/// When a sequence ends by itself.
public enum NikonIntervalFinish: String, CaseIterable, Sendable {
    /// After the shot count.
    case shots
    /// Before a frame would start past the duration, counted from the first frame.
    case duration
    /// Only when stopped.
    case stopped

    public var label: String {
        switch self {
        case .shots: "Shots"
        case .duration: "Duration"
        case .stopped: "Until stopped"
        }
    }
}

/// What the gap measures.
public enum NikonIntervalSpacing: String, CaseIterable, Sendable {
    /// From the end of one exposure to the start of the next.
    case gap
    /// From the start of one exposure to the start of the next; a frame that runs over starts
    /// the next one at once.
    case interval

    public var label: String {
        switch self {
        case .gap: "Gap"
        case .interval: "Interval"
        }
    }
}

/// The operator's sequence choices. Every time is kept in tenths of a second inside its range.
public struct NikonIntervalSettings: Equatable, Sendable {
    /// The settings a stepper walks.
    public enum Field: String, CaseIterable, Sendable {
        case shots, open, duration, delay, gap
    }

    public static let shotRange = 1...1_000_000
    public static let openRange: ClosedRange<Double> = 0.1...86_400
    public static let durationRange: ClosedRange<Double> = 0.1...604_800
    public static let delayRange: ClosedRange<Double> = 0...86_400
    public static let gapRange: ClosedRange<Double> = 0...86_400
    /// Frames per second of the clip length readout.
    public static let clipFramesPerSecond = 30.0
    /// Releases in a row that may fail before the sequence ends.
    public static let maxFailedReleasesInARow = 3

    public static let shotOptions: [Double] = [
        1, 2, 3, 5, 10, 15, 20, 30, 50, 75, 100, 150, 200, 300, 500, 750, 1000, 1500, 2000, 3000,
        5000, 7500, 10_000, 20_000, 50_000, 100_000, 200_000, 500_000, 1_000_000,
    ]
    public static let waitOptions: [Double] = [
        0, 0.5, 1, 2, 3, 4, 5, 8, 10, 15, 20, 30, 45, 60, 90, 120, 180, 300, 600, 900, 1200, 1800,
        2700, 3600, 5400, 7200, 10_800, 14_400, 21_600, 28_800, 43_200, 86_400,
    ]
    public static let openOptions: [Double] = [
        0.1, 0.2, 0.5, 1, 2, 3, 4, 5, 8, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, 300, 420, 600,
        900, 1200, 1800, 2700, 3600, 5400, 7200, 10_800, 14_400, 21_600, 28_800, 43_200, 86_400,
    ]
    public static let durationOptions: [Double] = [
        1, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1200, 1800, 2700, 3600, 5400, 7200, 10_800,
        14_400, 21_600, 28_800, 43_200, 86_400, 172_800, 259_200, 345_600, 432_000, 518_400,
        604_800,
    ]

    public let shutter: NikonIntervalShutter
    /// Seconds Bulb or Time stays open.
    public let openSeconds: Double
    public let finish: NikonIntervalFinish
    public let shots: Int
    public let durationSeconds: Double
    /// Seconds between Start and the first frame.
    public let delaySeconds: Double
    /// Seconds between frames, measured as `spacing` says.
    public let gapSeconds: Double
    public let spacing: NikonIntervalSpacing

    public init(
        shutter: NikonIntervalShutter = .camera, openSeconds: Double = 180,
        finish: NikonIntervalFinish = .shots, shots: Int = 20, durationSeconds: Double = 3600,
        delaySeconds: Double = 0, gapSeconds: Double = 2, spacing: NikonIntervalSpacing = .gap
    ) {
        self.shutter = shutter
        self.openSeconds = Self.kept(openSeconds, in: Self.openRange)
        self.finish = finish
        self.shots = min(max(shots, Self.shotRange.lowerBound), Self.shotRange.upperBound)
        self.durationSeconds = Self.kept(durationSeconds, in: Self.durationRange)
        self.delaySeconds = Self.kept(delaySeconds, in: Self.delayRange)
        self.gapSeconds = Self.kept(gapSeconds, in: Self.gapRange)
        self.spacing = spacing
    }

    /// The defaults with the spec's `key=value` pairs laid over them; unknown keys and values
    /// are skipped. The same text `spec` writes, so a preset reads back what it saved.
    public init(spec: String) {
        var fields: [String: String] = [:]
        for pair in spec.split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            if parts.count == 2 { fields[parts[0]] = parts[1] }
        }
        let base = NikonIntervalSettings()
        func number(_ key: String, _ fallback: Double) -> Double {
            fields[key].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } ?? fallback
        }
        self.init(
            shutter: fields["shutter"].flatMap(NikonIntervalShutter.init) ?? base.shutter,
            openSeconds: number("open", base.openSeconds),
            finish: fields["finish"].flatMap(NikonIntervalFinish.init) ?? base.finish,
            shots: Int(number("shots", Double(base.shots)).rounded()),
            durationSeconds: number("duration", base.durationSeconds),
            delaySeconds: number("delay", base.delaySeconds),
            gapSeconds: number("gap", base.gapSeconds),
            spacing: fields["spacing"].flatMap(NikonIntervalSpacing.init) ?? base.spacing)
    }

    /// Every setting as `key=value` pairs, the preset storage form.
    public var spec: String {
        [
            "shutter=\(shutter.rawValue)", "open=\(Self.number(openSeconds))",
            "finish=\(finish.rawValue)", "shots=\(shots)",
            "duration=\(Self.number(durationSeconds))", "delay=\(Self.number(delaySeconds))",
            "gap=\(Self.number(gapSeconds))", "spacing=\(spacing.rawValue)",
        ].joined(separator: ",")
    }

    public func value(_ field: Field) -> Double {
        switch field {
        case .shots: Double(shots)
        case .open: openSeconds
        case .duration: durationSeconds
        case .delay: delaySeconds
        case .gap: gapSeconds
        }
    }

    /// These settings with one field set (kept in its range).
    public func setting(_ field: Field, to value: Double) -> Self {
        Self(
            shutter: shutter, openSeconds: field == .open ? value : openSeconds, finish: finish,
            shots: field == .shots ? Int(value.rounded()) : shots,
            durationSeconds: field == .duration ? value : durationSeconds,
            delaySeconds: field == .delay ? value : delaySeconds,
            gapSeconds: field == .gap ? value : gapSeconds, spacing: spacing)
    }

    /// These settings with the field's stepper moved `delta` places along its ladder.
    public func stepping(_ field: Field, by delta: Int) -> Self {
        setting(field, to: Self.step(value(field), in: Self.options(field), by: delta))
    }

    public func with(shutter: NikonIntervalShutter) -> Self {
        Self(
            shutter: shutter, openSeconds: openSeconds, finish: finish, shots: shots,
            durationSeconds: durationSeconds, delaySeconds: delaySeconds, gapSeconds: gapSeconds,
            spacing: spacing)
    }

    public func with(finish: NikonIntervalFinish) -> Self {
        Self(
            shutter: shutter, openSeconds: openSeconds, finish: finish, shots: shots,
            durationSeconds: durationSeconds, delaySeconds: delaySeconds, gapSeconds: gapSeconds,
            spacing: spacing)
    }

    public func with(spacing: NikonIntervalSpacing) -> Self {
        Self(
            shutter: shutter, openSeconds: openSeconds, finish: finish, shots: shots,
            durationSeconds: durationSeconds, delaySeconds: delaySeconds, gapSeconds: gapSeconds,
            spacing: spacing)
    }

    public static func options(_ field: Field) -> [Double] {
        switch field {
        case .shots: shotOptions
        case .open: openOptions
        case .duration: durationOptions
        case .delay, .gap: waitOptions
        }
    }

    /// One place up the ladder is the next option above `value`, one place down the next option
    /// below it, so a value between options (from a preset) steps to its neighbours. The ends
    /// hold.
    public static func step(_ value: Double, in options: [Double], by delta: Int) -> Double {
        var current = value
        for _ in 0..<abs(delta) {
            let next =
                delta > 0
                ? options.first { $0 > current + 1e-9 }
                : options.last { $0 < current - 1e-9 }
            guard let next else { break }
            current = next
        }
        return current
    }

    /// The field as the stepper shows it: "20" shots, "2 s", "3 min".
    public func label(_ field: Field) -> String {
        field == .shots ? "\(shots)" : NikonClockText.duration(value(field))
    }

    /// The seconds one frame keeps the shutter open: the open time for Bulb and Time, the
    /// camera's shutter speed otherwise (0 when unknown).
    public func exposureSeconds(cameraExposure: Double?) -> Double {
        shutter.isOpenExposure ? openSeconds : max(0, cameraExposure ?? 0)
    }

    /// Seconds from one frame's start to the next.
    private func period(exposure: Double) -> Double {
        switch spacing {
        case .gap: exposure + gapSeconds
        case .interval: max(gapSeconds, exposure)
        }
    }

    /// The frames the sequence will take; nil when it runs until stopped, or when nothing
    /// spaces the frames of a timed run.
    public func plannedFrames(cameraExposure: Double?) -> Int? {
        switch finish {
        case .shots: return shots
        case .stopped: return nil
        case .duration:
            let period = period(exposure: exposureSeconds(cameraExposure: cameraExposure))
            guard period > 0 else { return nil }
            return max(1, Int((durationSeconds / period).rounded(.up)))
        }
    }

    /// Seconds from Start to the end of the last frame.
    public func estimatedSeconds(cameraExposure: Double?) -> Double? {
        guard let frames = plannedFrames(cameraExposure: cameraExposure) else { return nil }
        let exposure = exposureSeconds(cameraExposure: cameraExposure)
        return delaySeconds + Double(frames - 1) * period(exposure: exposure) + exposure
    }

    /// Seconds of video the frames make at `clipFramesPerSecond`.
    public func clipSeconds(cameraExposure: Double?) -> Double? {
        plannedFrames(cameraExposure: cameraExposure).map { Double($0) / Self.clipFramesPerSecond }
    }

    /// The name a saved preset gets: "Bulb 3 min, 50 frames, 2 s gap".
    public var summary: String {
        var parts: [String] = []
        if shutter.isOpenExposure {
            parts.append("\(shutter.label) \(NikonClockText.duration(openSeconds))")
        }
        switch finish {
        case .shots: parts.append("\(shots) frame\(shots == 1 ? "" : "s")")
        case .duration: parts.append(NikonClockText.duration(durationSeconds))
        case .stopped: parts.append("until stopped")
        }
        parts.append(
            "\(NikonClockText.duration(gapSeconds)) \(spacing.label.lowercased())")
        if delaySeconds > 0 { parts.append("\(NikonClockText.duration(delaySeconds)) delay") }
        let text = parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Why Start is locked, or nil. Bulb and Time exist only in M, and Time only where the body
    /// lists it among its shutter speeds.
    public func blockedReason(isPhotography: Bool, exposureMode: String?, offersTime: Bool)
        -> String?
    {
        guard isPhotography else {
            return "Interval sequences take stills: switch the camera to photo mode."
        }
        guard shutter.isOpenExposure else { return nil }
        guard let exposureMode else { return "Waiting for the camera's exposure mode." }
        guard exposureMode == "M" else { return "Bulb and Time exposures need the camera in M." }
        if shutter == .time, !offersTime {
            return "This camera does not offer Time here: choose Bulb."
        }
        return nil
    }

    /// Seconds a `ShutterSpeed` label exposes: "1/250", "3/10", "30s". Nil for Bulb, Time,
    /// X-sync and anything else without a fixed time.
    public static func exposureSeconds(shutterLabel: String) -> Double? {
        if shutterLabel.hasSuffix("s"), let seconds = Double(shutterLabel.dropLast()),
            seconds.isFinite, seconds > 0
        {
            return seconds
        }
        let parts = shutterLabel.split(separator: "/")
        guard parts.count == 2, let numerator = Double(parts[0]),
            let denominator = Double(parts[1]), denominator > 0
        else { return nil }
        return numerator / denominator
    }

    private static func kept(_ value: Double, in range: ClosedRange<Double>) -> Double {
        let tenths = ((value.isFinite ? value : range.lowerBound) * 10).rounded() / 10
        return min(max(tenths, range.lowerBound), range.upperBound)
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}

/// Time as the sequence shows it.
public enum NikonClockText {
    /// "0.5 s", "38.1 s", "1 min 30 s", "1 h", "1 d 12 h": tenths under a minute, else whole
    /// seconds in the largest unit and the next one when it is not zero.
    public static func duration(_ seconds: Double) -> String {
        let tenths = (max(0, seconds) * 10).rounded() / 10
        if tenths < 60 {
            return tenths == tenths.rounded() ? "\(Int(tenths)) s" : "\(tenths) s"
        }
        let whole = Int(tenths.rounded())
        let units = [
            (whole / 86_400, "d"), (whole % 86_400 / 3600, "h"), (whole % 3600 / 60, "min"),
            (whole % 60, "s"),
        ]
        guard let first = units.firstIndex(where: { $0.0 > 0 }) else { return "0 s" }
        var parts = ["\(units[first].0) \(units[first].1)"]
        if first + 1 < units.count, units[first + 1].0 > 0 {
            parts.append("\(units[first + 1].0) \(units[first + 1].1)")
        }
        return parts.joined(separator: " ")
    }

    /// "0:05", "12:34", "1:02:05": a running clock.
    public static func clock(_ seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let rest = total % 60
        let padded = rest < 10 ? "0\(rest)" : "\(rest)"
        if hours == 0 { return "\(minutes):\(padded)" }
        return "\(hours):\(minutes < 10 ? "0" : "")\(minutes):\(padded)"
    }

    /// A countdown shows the next whole second up, so it reads 0:01 until the moment arrives.
    public static func countdown(_ seconds: Double) -> String {
        clock(Int(max(0, seconds).rounded(.up)))
    }

    /// Elapsed time shows the whole seconds passed.
    public static func elapsed(_ seconds: Double) -> String {
        clock(Int(max(0, seconds).rounded(.down)))
    }
}

/// How a sequence ended.
public struct NikonIntervalOutcome: Equatable, Sendable {
    public enum Reason: String, CaseIterable, Sendable {
        case completed, stopped, failed
    }

    public let reason: Reason
    public let frames: Int
    /// Releases the camera refused or failed along the way.
    public let failedReleases: Int

    public init(reason: Reason, frames: Int, failedReleases: Int) {
        self.reason = reason
        self.frames = frames
        self.failedReleases = failedReleases
    }

    public var message: String {
        let failed =
            failedReleases > 0
            ? ", \(failedReleases) release\(failedReleases == 1 ? "" : "s") failed" : ""
        switch reason {
        case .completed:
            return "Interval sequence done: \(Self.frames(frames))\(failed)."
        case .stopped:
            return frames == 0
                ? "Interval sequence stopped before the first frame."
                : "Interval sequence stopped after \(Self.frames(frames))\(failed)."
        case .failed:
            return "Interval sequence ended: \(failedReleases) releases in a row failed"
                + " (\(Self.frames(frames)) taken)."
        }
    }

    private static func frames(_ count: Int) -> String { "\(count) frame\(count == 1 ? "" : "s")" }
}

/// One app-timed sequence from Start to its end. The app owns the clock: it passes the time of
/// every event (seconds on any monotonic clock) and carries out the action each call returns.
public struct NikonIntervalRun: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Release frame `frame` (1-based). With `openSeconds`, hold the shutter open that long
        /// and then close it. Report `exposureEnded`.
        case expose(frame: Int, openSeconds: Double?)
        /// Wait until the clock reads `until`, then report `waitEnded`.
        case wait(until: Double)
        /// Close the open shutter now and report `exposureEnded`.
        case close
        /// Paused; `resume` continues.
        case paused
        /// The sequence is over.
        case finished(NikonIntervalOutcome)
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case delay(until: Double)
        case exposing(frame: Int, since: Double)
        case waiting(until: Double)
        case paused
        case finished(NikonIntervalOutcome)
    }

    public let settings: NikonIntervalSettings
    public private(set) var phase: Phase = .idle
    public private(set) var framesTaken = 0
    public private(set) var failedReleases = 0
    public private(set) var isPauseRequested = false
    public private(set) var isStopRequested = false
    private var failedInARow = 0
    private var lastStart = 0.0
    private var deadline: Double?
    private var pausedAt = 0.0

    public init(settings: NikonIntervalSettings) {
        self.settings = settings
    }

    public var isRunning: Bool {
        switch phase {
        case .idle, .finished: false
        default: true
        }
    }

    public var isPaused: Bool { phase == .paused }

    public var outcome: NikonIntervalOutcome? {
        if case .finished(let outcome) = phase { return outcome }
        return nil
    }

    /// "3/20" for a shot count, else the frames taken.
    public var progressLabel: String {
        settings.finish == .shots ? "\(framesTaken)/\(settings.shots)" : "\(framesTaken)"
    }

    /// Seconds until the next frame starts, while waiting for it.
    public func secondsUntilNextFrame(at now: Double) -> Double? {
        switch phase {
        case .delay(let until), .waiting(let until): max(0, until - now)
        default: nil
        }
    }

    /// The sequence section's status line.
    public func statusLabel(at now: Double) -> String {
        let of = settings.finish == .shots ? "/\(settings.shots)" : ""
        switch phase {
        case .idle:
            return "Ready"
        case .delay(let until):
            return "Starts in \(NikonClockText.countdown(until - now))"
        case .exposing(let frame, let since):
            guard settings.shutter.isOpenExposure else { return "Frame \(frame)\(of)" }
            let open = NikonClockText.clock(Int(settings.openSeconds.rounded()))
            return "Frame \(frame)\(of): open \(NikonClockText.elapsed(now - since)) of \(open)"
        case .waiting(let until):
            return "Next frame in \(NikonClockText.countdown(until - now))"
        case .paused:
            return framesTaken == 0
                ? "Paused before the first frame" : "Paused after frame \(framesTaken)\(of)"
        case .finished(let outcome):
            return outcome.message
        }
    }

    /// The monitor's sequence badge: the progress, the countdown, or both; nil when neither is
    /// shown or the sequence is not running. A pause always shows.
    public func overlayLabel(at now: Double, showCountdown: Bool, showProgress: Bool) -> String? {
        let timing: String?
        switch phase {
        case .idle, .finished: return nil
        case .delay(let until): timing = "Starts in \(NikonClockText.countdown(until - now))"
        case .waiting(let until): timing = "Next in \(NikonClockText.countdown(until - now))"
        case .exposing(_, let since):
            timing =
                settings.shutter.isOpenExposure
                ? "Open \(NikonClockText.elapsed(now - since))" : "Exposing"
        case .paused: timing = "Paused"
        }
        var parts: [String] = []
        if showProgress { parts.append(progressLabel) }
        if showCountdown || phase == .paused, let timing { parts.append(timing) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The first action; nil when this run already started.
    public mutating func start(at now: Double) -> Action? {
        guard phase == .idle else { return nil }
        if settings.delaySeconds > 0 {
            let until = now + settings.delaySeconds
            phase = .delay(until: until)
            return .wait(until: until)
        }
        return expose(at: now)
    }

    /// The wait the last `wait` asked for is over.
    public mutating func waitEnded(at now: Double) -> Action? {
        switch phase {
        case .delay, .waiting: return expose(at: now)
        default: return nil
        }
    }

    /// The frame in flight ended: `succeeded` false when the camera refused or failed it, which
    /// is retried at the next slot until `maxFailedReleasesInARow` fail in a row.
    public mutating func exposureEnded(succeeded: Bool, at now: Double) -> Action? {
        guard case .exposing = phase else { return nil }
        if succeeded {
            framesTaken += 1
            failedInARow = 0
        } else {
            failedReleases += 1
            failedInARow += 1
            if failedInARow >= NikonIntervalSettings.maxFailedReleasesInARow {
                return finish(.failed)
            }
        }
        if isStopRequested { return finish(.stopped) }
        if settings.finish == .shots, framesTaken >= settings.shots { return finish(.completed) }
        let next =
            settings.spacing == .gap
            ? now + settings.gapSeconds : max(lastStart + settings.gapSeconds, now)
        if let deadline, next >= deadline { return finish(.completed) }
        if isPauseRequested {
            isPauseRequested = false
            pausedAt = now
            phase = .paused
            return .paused
        }
        if next <= now { return expose(at: now) }
        phase = .waiting(until: next)
        return .wait(until: next)
    }

    /// Pauses now while waiting, or after the frame in flight.
    public mutating func pause(at now: Double) -> Action? {
        switch phase {
        case .delay, .waiting:
            pausedAt = now
            phase = .paused
            return .paused
        case .exposing:
            isPauseRequested = true
            return nil
        default:
            return nil
        }
    }

    /// Continues a paused sequence with a frame now. Paused time does not count toward a
    /// duration finish.
    public mutating func resume(at now: Double) -> Action? {
        guard phase == .paused else { return nil }
        if let deadline { self.deadline = deadline + (now - pausedAt) }
        return expose(at: now)
    }

    /// Ends the sequence: at once while waiting or paused, by closing an open exposure, or after
    /// a plain release in flight.
    public mutating func stop(at now: Double) -> Action? {
        switch phase {
        case .delay, .waiting, .paused:
            return finish(.stopped)
        case .exposing:
            guard !isStopRequested else { return nil }
            isStopRequested = true
            return settings.shutter.isOpenExposure ? .close : nil
        default:
            return nil
        }
    }

    private mutating func expose(at now: Double) -> Action {
        if deadline == nil, settings.finish == .duration {
            deadline = now + settings.durationSeconds
        }
        lastStart = now
        let frame = framesTaken + 1
        phase = .exposing(frame: frame, since: now)
        return .expose(
            frame: frame, openSeconds: settings.shutter.isOpenExposure ? settings.openSeconds : nil)
    }

    private mutating func finish(_ reason: NikonIntervalOutcome.Reason) -> Action {
        let outcome = NikonIntervalOutcome(
            reason: reason, frames: framesTaken, failedReleases: failedReleases)
        phase = .finished(outcome)
        isPauseRequested = false
        return .finished(outcome)
    }
}

/// A named set of sequence settings.
public struct NikonIntervalPreset: Equatable, Sendable {
    public static let maxNameLength = 40

    public let name: String
    public let settings: NikonIntervalSettings

    /// Nil when the name is empty once tabs, line breaks and outer spaces are gone.
    public init?(name: String, settings: NikonIntervalSettings) {
        let cleaned = name.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        self.name = String(cleaned.prefix(Self.maxNameLength))
        self.settings = settings
    }
}

/// Saved presets, stored by each app as one text value: a `name<TAB>spec` line per preset.
public enum NikonIntervalPresets {
    public static func encode(_ presets: [NikonIntervalPreset]) -> String {
        presets.map { "\($0.name)\t\($0.settings.spec)" }.joined(separator: "\n")
    }

    /// Lines that do not parse are skipped.
    public static func decode(_ text: String) -> [NikonIntervalPreset] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return NikonIntervalPreset(
                name: String(parts[0]), settings: NikonIntervalSettings(spec: String(parts[1])))
        }
    }

    /// The list with `preset` saved: it replaces one of the same name, else joins the end.
    public static func saving(_ preset: NikonIntervalPreset, in presets: [NikonIntervalPreset])
        -> [NikonIntervalPreset]
    {
        guard let index = presets.firstIndex(where: { $0.name == preset.name }) else {
            return presets + [preset]
        }
        var updated = presets
        updated[index] = preset
        return updated
    }

    public static func removing(named name: String, from presets: [NikonIntervalPreset])
        -> [NikonIntervalPreset]
    {
        presets.filter { $0.name != name }
    }
}
