import Foundation
import OpenCineCore
import OpenCineCoreTestSupport
import OpenCineMulticam
import Testing

@testable import OpenCineAppKit

/// The Multiview TC tool and its Timecode Jam panel (#454).
@MainActor @Suite struct MultiviewTimecodeJamTests {
    @Test func theTCToolIsOfferedOnlyWhereTheHostJamsAnOccupiedSlot() {
        #expect(MultiviewTool.screen.last == .timecode)
        #expect(MultiviewTool.timecode.rawValue == "TC")
        // Layout, fit and guides need no camera service.
        let always: [MultiviewTool] = [.layout, .fit, .guides]
        let none = MultiviewToolAvailability()
        #expect(none.offeredTools(from: MultiviewTool.screen, occupiedSlots: [0]) == always)
        let jams = MultiviewToolAvailability(timecodeSlots: [0, 1])
        #expect(
            jams.offeredTools(from: MultiviewTool.screen, occupiedSlots: [1])
                == always + [.timecode])
        #expect(jams.offeredTools(from: MultiviewTool.screen, occupiedSlots: [2]) == always)
    }

    @available(macOS 14, *)
    @Test func thePanelListsEachCameraWithItsReadinessAndCountsTheReadyOnes() async {
        let targets = [
            PanelJamTarget(slot: 0, name: "A", readiness: .ready),
            PanelJamTarget(slot: 1, name: "B", readiness: .recording),
            PanelJamTarget(slot: 2, name: "C", readiness: .timecodeOff),
        ]
        let jam = MultiviewTimecodeJam(phoneSecondsOfDay: { 0 }, targets: { targets })
        #expect(jam.cameras.isEmpty)
        #expect(jam.jamTitle == "No camera ready")
        #expect(!jam.canJam)
        await jam.refresh()
        #expect(jam.cameras.map(\.name) == ["A", "B", "C"])
        #expect(jam.cameras.map(jam.status) == ["Ready", "Recording", "Rec TC is off"])
        #expect(jam.readyCount == 1)
        #expect(jam.jamTitle == "Jam 1 camera")
        #expect(jam.canJam)
        targets[1].readiness = .ready
        await jam.refresh()
        #expect(jam.jamTitle == "Jam 2 cameras")
    }

    @available(macOS 14, *)
    @Test func theStartIsAPresetOrAValidManualEntry() {
        let jam = MultiviewTimecodeJam(targets: { [] })
        #expect(jam.mode == .freeRun)
        #expect(jam.start == .currentTime)
        #expect(MultiviewTimecodeJam.presets.map(\.label) == [
            "00:00:00:00", "01:00:00:00", "10:00:00:00", "Current Time",
        ])
        jam.select(start: MultiviewTimecodeJam.presets[1])
        #expect(jam.start.label == "01:00:00:00")
        #expect(jam.manualEntry == "01:00:00:00")
        jam.manualEntry = "25:00:00:00"
        #expect(!jam.manualEntryValid)
        #expect(!jam.applyManualEntry())
        #expect(jam.start.label == "01:00:00:00")
        jam.manualEntry = "Current Time"
        #expect(!jam.manualEntryValid, "the entry is for a manual value only")
        jam.manualEntry = "02:30:15:12"
        #expect(jam.manualEntryValid)
        #expect(jam.applyManualEntry())
        #expect(jam.start.label == "02:30:15:12")
        jam.select(start: .currentTime)
        #expect(jam.start == .currentTime)
        #expect(jam.manualEntry == "02:30:15:12", "the typed value stays for the next manual jam")
    }

    @available(macOS 14, *)
    @Test func aJamWritesTheReadyCamerasReportsEachAndClearsOnAChange() async throws {
        let a = PanelJamTarget(slot: 0, name: "A", readiness: .ready, fps: 25)
        let b = PanelJamTarget(slot: 1, name: "B", readiness: .recording)
        a.running = CameraTimecode(hours: 1, minutes: 0, seconds: 0, frames: 0)
        let manual = ManualHostClock()
        let jam = MultiviewTimecodeJam(
            clock: manual.clock, phoneSecondsOfDay: { 0 }, targets: { [a, b] })
        jam.select(mode: .recRun)
        jam.select(start: MultiviewTimecodeJam.presets[1])
        let run = Task { await jam.jam() }
        try await manual.waitForSleeps(1)
        #expect(jam.jamming)
        #expect(jam.jamTitle == "Jamming…")
        #expect(!jam.canJam)
        manual.advance(by: TimecodeJam.settle)
        await run.value
        #expect(!jam.jamming)
        #expect(a.writes.map(\.mode) == [.recRun])
        #expect(a.writes.map { TimecodeJam.label($0.origin) } == ["01:00:00:00"])
        #expect(b.writes.isEmpty)
        #expect(jam.cameras.map(jam.status) == ["Verified, on time", "Skipped: recording"])
        #expect(jam.report?.summary == "Jammed 1 of 2 cameras")
        jam.select(mode: .freeRun)
        #expect(jam.report == nil)
        #expect(jam.cameras.map(jam.status) == ["Ready", "Recording"])
    }

    @available(macOS 14, *)
    @Test func currentTimeIsThePhonesLocalTimeOfDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let date = try #require(
            calendar.date(
                from: DateComponents(
                    year: 2026, month: 12, day: 11, hour: 10, minute: 20, second: 30,
                    nanosecond: 500_000_000)))
        #expect(MultiviewTimecodeJam.secondsOfDay(date, calendar: calendar) == 37_230.5)
    }
}

@MainActor
final class PanelJamTarget: TimecodeJamTarget {
    let slot: Int
    let name: String
    var readiness: TimecodeJamReadiness
    let fps: Int?
    var running: CameraTimecode?
    private(set) var writes: [(mode: TimecodeJamMode, origin: CameraTimecode)] = []

    init(slot: Int, name: String, readiness: TimecodeJamReadiness, fps: Int? = nil) {
        self.slot = slot
        self.name = name
        self.readiness = readiness
        self.fps = fps
    }

    func prepare() async -> TimecodeJamCamera {
        TimecodeJamCamera(slot: slot, name: name, readiness: readiness, framesPerSecond: fps)
    }

    func write(mode: TimecodeJamMode, origin: CameraTimecode) async throws {
        writes.append((mode, origin))
    }

    func readBack(origin: CameraTimecode) async -> TimecodeJamReadBack {
        TimecodeJamReadBack(running: running, stored: nil)
    }
}
