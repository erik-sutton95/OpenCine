import Foundation
import Observation
import OpenCineCore
import OpenCineMulticam

/// The Multiview timecode jam panel (#454): the run mode, the start, the cameras and the last jam.
///
/// The app builds one over its integration's targets (`TimecodeJamTarget`, one per camera it can
/// jam) and returns it as `MultiviewHost.timecodeJam`; the stage then offers the TC tool, which
/// opens the panel. The jam itself is `TimecodeJam.run`, the same for every app.
@available(macOS 14, *)
@MainActor @Observable
public final class MultiviewTimecodeJam {
    /// Rec Run or Free Run; Free Run by default (the count runs between takes).
    public private(set) var mode: TimecodeJamMode = .freeRun
    /// The start the next jam writes; the phone's time of day by default.
    public private(set) var start: TimecodeJamStart = .currentTime
    /// The manual `HH:MM:SS:FF` entry as typed.
    public var manualEntry = ""
    /// The cameras as the last refresh or jam read them.
    public private(set) var cameras: [TimecodeJamCamera] = []
    /// The last jam, cleared when the mode or start changes.
    public private(set) var report: TimecodeJamReport?
    public private(set) var jamming = false

    @ObservationIgnored private let targets: @MainActor () -> [any TimecodeJamTarget]
    @ObservationIgnored private let clock: HostClock
    @ObservationIgnored private let phoneSecondsOfDay: @MainActor @Sendable () -> Double

    /// - `targets`: the cameras to jam now, in slot order (read on every refresh and jam).
    /// - `phoneSecondsOfDay`: the phone's local time of day (Current Time).
    public init(
        clock: HostClock = .live,
        phoneSecondsOfDay: @escaping @MainActor @Sendable () -> Double = {
            MultiviewTimecodeJam.secondsOfDay(Date())
        },
        targets: @escaping @MainActor () -> [any TimecodeJamTarget]
    ) {
        self.clock = clock
        self.phoneSecondsOfDay = phoneSecondsOfDay
        self.targets = targets
    }

    /// The start presets: 00:00:00:00, 01:00:00:00, 10:00:00:00 and Current Time.
    public static let presets = TimecodeJamStart.presets

    public func select(mode: TimecodeJamMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        report = nil
    }

    /// Picks a start; a manual one also fills the entry.
    public func select(start: TimecodeJamStart) {
        if case .manual = start { manualEntry = start.label }
        guard start != self.start else { return }
        self.start = start
        report = nil
    }

    /// Whether the entry is a manual `HH:MM:SS:FF`.
    public var manualEntryValid: Bool {
        if case .manual = TimecodeJamStart(label: manualEntry) { return true }
        return false
    }

    /// Makes the entry the start; false (the start unchanged) when it is not a valid value.
    @discardableResult
    public func applyManualEntry() -> Bool {
        guard case .manual = TimecodeJamStart(label: manualEntry),
            let start = TimecodeJamStart(label: manualEntry)
        else { return false }
        select(start: start)
        return true
    }

    /// Reads every camera's readiness again (the panel opens with it).
    public func refresh() async {
        guard !jamming else { return }
        var next: [TimecodeJamCamera] = []
        for target in targets() { next.append(await target.prepare()) }
        guard !jamming else { return }
        cameras = next
    }

    public var readyCount: Int { cameras.filter { $0.readiness == .ready }.count }

    public var canJam: Bool { !jamming && readyCount > 0 }

    /// The jam button's title.
    public var jamTitle: String {
        if jamming { return localized("Jamming…") }
        switch readyCount {
        case 0: return localized("No camera ready")
        case 1: return localized("Jam 1 camera")
        default: return localized("Jam \(String(readyCount)) cameras")
        }
    }

    /// A camera row's line: its last jam's outcome, else why it is skipped, else Ready.
    public func status(_ camera: TimecodeJamCamera) -> String {
        if let outcome = report?.outcomes[camera.slot] { return outcome.label }
        return camera.readiness.reason ?? localized("Ready")
    }

    /// Writes the start to every ready camera and verifies each (`TimecodeJam.run`).
    public func jam() async {
        guard !jamming else { return }
        jamming = true
        defer { jamming = false }
        let report = await TimecodeJam.run(
            TimecodeJamRequest(mode: mode, start: start), targets: targets(), clock: clock,
            phoneSecondsOfDay: phoneSecondsOfDay)
        cameras = report.cameras
        self.report = report
    }

    /// Seconds since local midnight at `date`, with the fraction.
    public nonisolated static func secondsOfDay(_ date: Date, calendar: Calendar = .current)
        -> Double
    {
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let whole = (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
        return Double(whole) + Double(parts.nanosecond ?? 0) / 1e9
    }
}
