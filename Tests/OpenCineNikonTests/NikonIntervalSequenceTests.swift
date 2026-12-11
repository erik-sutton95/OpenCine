import Foundation
import Testing

@testable import OpenCineNikon

/// App-timed interval sequences (#459): the settings and their ladders, the estimates, the
/// labels, the locks, presets and the run from Start to its end. Every rule is checked against
/// `Fixtures/nikon-interval-sequence.tsv`, which the Kotlin twin reads too.
@Suite struct NikonIntervalSequenceTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineNikonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/nikon-interval-sequence.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    static func rows(_ kind: String) -> [[String]] { rows.filter { $0[0] == kind } }

    static func field(_ name: String) -> NikonIntervalSettings.Field {
        NikonIntervalSettings.Field(rawValue: name)!
    }

    static func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func defaultsMatchTheSharedFixture() throws {
        let row = try #require(Self.rows("default").first, "fixture missing")
        #expect(NikonIntervalSettings().spec == row[1])
        #expect(NikonIntervalSettings(spec: row[1]) == NikonIntervalSettings())
        #expect(NikonIntervalShutter.allCases.map(\.label) == ["Camera", "Bulb", "Time"])
        #expect(
            NikonIntervalFinish.allCases.map(\.label) == ["Shots", "Duration", "Until stopped"])
        #expect(NikonIntervalSpacing.allCases.map(\.label) == ["Gap", "Interval"])
    }

    @Test func settingsStayInsideTheirRanges() {
        let rows = Self.rows("clamp")
        #expect(rows.count >= 10)
        for row in rows {
            let settings = NikonIntervalSettings().setting(Self.field(row[1]), to: Double(row[2])!)
            #expect(Self.close(settings.value(Self.field(row[1])), Double(row[3])!), "\(row)")
        }
    }

    @Test func steppersWalkTheirLadders() {
        let rows = Self.rows("stepBy")
        #expect(rows.count >= 10)
        for row in rows {
            let field = Self.field(row[1])
            let next = NikonIntervalSettings().setting(field, to: Double(row[2])!)
                .stepping(field, by: Int(row[3])!)
            #expect(Self.close(next.value(field), Double(row[4])!), "\(row)")
        }
    }

    @Test func timesReadAsTheFixtureSays() {
        let durations = Self.rows("duration")
        let clocks = Self.rows("clock")
        #expect(durations.count >= 10 && clocks.count >= 5)
        for row in durations {
            #expect(NikonClockText.duration(Double(row[1])!) == row[2], "\(row)")
        }
        for row in clocks {
            #expect(NikonClockText.clock(Int(row[1])!) == row[2], "\(row)")
        }
        #expect(NikonIntervalSettings(gapSeconds: 2).label(.gap) == "2 s")
        #expect(NikonIntervalSettings(shots: 50).label(.shots) == "50")
    }

    @Test func shutterLabelsGiveTheirExposure() {
        let rows = Self.rows("exposure")
        #expect(rows.count >= 6)
        for row in rows {
            let seconds = NikonIntervalSettings.exposureSeconds(shutterLabel: row[1])
            if row[2] == "-" {
                #expect(seconds == nil, "\(row)")
            } else {
                #expect(seconds.map { Self.close($0, Double(row[2])!) } == true, "\(row)")
            }
        }
    }

    @Test func bulbAndTimeAreWritableShutterSpeeds() {
        for (label, raw) in [("Bulb", UInt32(0xFFFF_FFFF)), ("Time", 0xFFFF_FFFD)] {
            #expect(PTPCameraPropertyDecoders.stillShutterRaw(for: label) == raw)
            #expect(PTPCameraPropertyDecoders.stillShutterLabel(raw) == label)
        }
        #expect(PTPCameraPropertyDecoders.stillShutterRaw(for: "X-sync") == nil)
    }

    @Test func estimatesFollowTheSettings() {
        let rows = Self.rows("estimate")
        #expect(rows.count >= 6)
        for row in rows {
            let settings = NikonIntervalSettings(spec: row[1])
            let exposure = row[2] == "-" ? nil : Double(row[2])
            let frames = settings.plannedFrames(cameraExposure: exposure)
            #expect(frames.map(String.init) ?? "-" == row[3], "\(row)")
            let seconds = settings.estimatedSeconds(cameraExposure: exposure)
            #expect(seconds.map(NikonClockText.duration) ?? "-" == row[4], "\(row)")
            let clip = settings.clipSeconds(cameraExposure: exposure)
            #expect(clip.map(NikonClockText.duration) ?? "-" == row[5], "\(row)")
        }
    }

    @Test func presetsAreNamedAfterTheirSettingsAndReadBack() throws {
        let rows = Self.rows("summary")
        #expect(rows.count >= 3)
        for row in rows {
            let settings = NikonIntervalSettings(spec: row[1])
            #expect(settings.summary == row[2], "\(row)")
            #expect(NikonIntervalSettings(spec: settings.spec) == settings, "\(row)")
        }
        let bulb = NikonIntervalSettings(spec: "shutter=bulb,open=30,gap=0.5")
        let first = try #require(NikonIntervalPreset(name: " Stars\tnorth ", settings: bulb))
        #expect(first.name == "Stars north")
        #expect(NikonIntervalPreset(name: " \n ", settings: bulb) == nil)
        let second = try #require(NikonIntervalPreset(name: "Clouds", settings: .init()))
        var saved = NikonIntervalPresets.saving(first, in: [])
        saved = NikonIntervalPresets.saving(second, in: saved)
        let text = NikonIntervalPresets.encode(saved)
        #expect(NikonIntervalPresets.decode(text) == saved)
        #expect(NikonIntervalPresets.decode(text + "\nbroken line") == saved)
        let replaced = try #require(
            NikonIntervalPreset(name: "Stars north", settings: .init(shots: 5)))
        let updated = NikonIntervalPresets.saving(replaced, in: saved)
        #expect(updated.map(\.name) == ["Stars north", "Clouds"])
        #expect(updated[0].settings.shots == 5)
        #expect(NikonIntervalPresets.removing(named: "Clouds", from: updated).count == 1)
    }

    @Test func aSequenceStartsOnlyWhereItsShutterWorks() {
        let rows = Self.rows("block")
        #expect(rows.count >= 6)
        for row in rows {
            let settings = NikonIntervalSettings(shutter: NikonIntervalShutter(rawValue: row[4])!)
            let reason = settings.blockedReason(
                isPhotography: row[1] == "1", exposureMode: row[2] == "-" ? nil : row[2],
                offersTime: row[3] == "1")
            #expect(reason == (row[5] == "-" ? nil : row[5]), "\(row)")
        }
    }

    @Test func outcomesReadAsTheFixtureSays() {
        let rows = Self.rows("message")
        #expect(rows.count >= 5)
        for row in rows {
            let outcome = NikonIntervalOutcome(
                reason: .init(rawValue: row[1])!, frames: Int(row[2])!,
                failedReleases: Int(row[3])!)
            #expect(outcome.message == row[4], "\(row)")
        }
    }

    @Test func runsFollowTheFixtureScripts() {
        let runs = Self.rows("run")
        #expect(runs.count >= 12)
        for row in runs {
            var run = NikonIntervalRun(settings: NikonIntervalSettings(spec: row[2]))
            let events = row[3].split(separator: " ").map(String.init)
            let expected = row[4].split(separator: " ").map(String.init)
            #expect(events.count == expected.count, "\(row[1])")
            for (event, want) in zip(events, expected) {
                let got = Self.feed(event, to: &run)
                #expect(Self.describe(got) == want, "\(row[1]): \(event)")
            }
        }
    }

    @Test func statusAndOverlayLabelsFollowTheRun() {
        let statuses = Self.rows("status")
        let overlays = Self.rows("overlay")
        #expect(statuses.count >= 6 && overlays.count >= 6)
        for row in statuses {
            let run = Self.replay(spec: row[1], events: row[2])
            #expect(run.statusLabel(at: Double(row[3])!) == row[4], "\(row)")
        }
        for row in overlays {
            let run = Self.replay(spec: row[1], events: row[2])
            let label = run.overlayLabel(
                at: Double(row[3])!, showCountdown: row[4] == "1", showProgress: row[5] == "1")
            #expect(label ?? "-" == row[6], "\(row)")
        }
    }

    static func replay(spec: String, events: String) -> NikonIntervalRun {
        var run = NikonIntervalRun(settings: NikonIntervalSettings(spec: spec))
        for event in events.split(separator: " ") { _ = feed(String(event), to: &run) }
        return run
    }

    static func feed(_ event: String, to run: inout NikonIntervalRun) -> NikonIntervalRun.Action? {
        let parts = event.split(separator: "@")
        let at = Double(parts[1])!
        switch parts[0] {
        case "start": return run.start(at: at)
        case "done": return run.exposureEnded(succeeded: true, at: at)
        case "fail": return run.exposureEnded(succeeded: false, at: at)
        case "waited": return run.waitEnded(at: at)
        case "pause": return run.pause(at: at)
        case "resume": return run.resume(at: at)
        case "stop": return run.stop(at: at)
        default:
            Issue.record("unknown event \(event)")
            return nil
        }
    }

    static func describe(_ action: NikonIntervalRun.Action?) -> String {
        guard let action else { return "-" }
        switch action {
        case .expose(let frame, let open):
            return open.map { "expose:\(frame):\(number($0))" } ?? "expose:\(frame)"
        case .wait(let until): return "wait:\(number(until))"
        case .close: return "close"
        case .paused: return "paused"
        case .finished(let outcome):
            return "done:\(outcome.reason.rawValue):\(outcome.frames):\(outcome.failedReleases)"
        }
    }

    static func number(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        return tenths == tenths.rounded() ? String(Int(tenths)) : String(tenths)
    }
}
