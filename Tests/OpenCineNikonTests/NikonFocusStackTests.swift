import Foundation
import Testing

@testable import OpenCineNikon

/// App-driven focus stacking (#458): the settings, when a stack may start, and the run from the
/// first frame to the end. Every rule is checked against `Fixtures/nikon-focus-stack.tsv`, which
/// the Kotlin twin reads too.
@Suite struct NikonFocusStackTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineNikonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/nikon-focus-stack.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    static func rows(_ kind: String) -> [[String]] { rows.filter { $0[0] == kind } }

    @Test func defaultsMatchTheSharedFixture() throws {
        let row = try #require(Self.rows("default").first, "fixture missing")
        let settings = NikonFocusStackSettings()
        #expect(settings.frames == Int(row[1]))
        #expect(settings.step == Int(row[2]))
        #expect(settings.direction.label == row[3])
        #expect(NikonFocusStackSettings.stepOptions == [1, 2, 4, 8, 16, 32])
        #expect(NikonFocusStackSettings.frameRange == 2...100)
        #expect(NikonFocusStackDirection.allCases.map(\.label) == ["Near", "Infinity"])
    }

    @Test func framesAndStepStayOnTheirLadders() {
        let frames = Self.rows("frames")
        let steps = Self.rows("step")
        let walks = Self.rows("stepBy")
        #expect(!frames.isEmpty && !steps.isEmpty && !walks.isEmpty)
        for row in frames {
            #expect(NikonFocusStackSettings(frames: Int(row[1])!).frames == Int(row[2]), "\(row)")
        }
        for row in steps {
            let settings = NikonFocusStackSettings(step: Int(row[1])!)
            #expect(settings.step == Int(row[2]), "\(row)")
            #expect(settings.pulses == UInt32(row[3]), "\(row)")
        }
        for row in walks {
            let next = NikonFocusStackSettings.step(after: Int(row[1])!, by: Int(row[2])!)
            #expect(next == Int(row[3]), "\(row)")
        }
    }

    @Test func aStackStartsOnlyInPhotoModeWithADrivableFocusMode() {
        let rows = Self.rows("block")
        #expect(rows.count >= 5)
        for row in rows {
            let reason = NikonFocusStackSettings.blockedReason(
                isPhotography: row[1] == "1", focusMode: row[2] == "-" ? nil : row[2])
            #expect(reason == (row[3] == "-" ? nil : row[3]), "\(row)")
        }
    }

    @Test func outcomesReadAsTheFixtureSays() throws {
        let rows = Self.rows("message")
        #expect(rows.count >= 6)
        for row in rows {
            let outcome = try #require(Self.outcome(row[1], frames: Int(row[2])!), "\(row)")
            #expect(outcome.message == row[3], "\(row)")
        }
    }

    @Test func runsFollowTheFixtureScripts() throws {
        let runs = Self.rows("run")
        #expect(runs.count >= 10)
        for row in runs {
            let direction = try #require(
                NikonFocusStackDirection.allCases.first { $0.label == row[4] })
            var run = NikonFocusStackRun(
                settings: NikonFocusStackSettings(
                    frames: Int(row[2])!, step: Int(row[3])!, direction: direction))
            let events = row[5].split(separator: " ").map(String.init)
            let expected = row[6].split(separator: " ").map(String.init)
            #expect(events.count == expected.count, "\(row[1])")
            var actual: [String] = []
            for event in events {
                actual.append(Self.describe(try Self.feed(event, to: &run)))
            }
            #expect(actual == expected, "\(row[1])")
        }
    }

    @Test func progressCountsTakenFramesAndEndsWithTheOutcome() {
        var run = NikonFocusStackRun(settings: NikonFocusStackSettings(frames: 2))
        #expect(run.progressLabel == "0/2")
        #expect(run.isRunning == false)
        _ = run.start()
        #expect(run.isRunning)
        _ = run.shotEnded(succeeded: true)
        #expect(run.framesTaken == 1)
        #expect(run.progressLabel == "1/2")
        _ = run.driveEnded(.moved)
        _ = run.shotEnded(succeeded: true)
        #expect(run.isRunning == false)
        #expect(run.outcome == .completed(frames: 2))
        #expect(run.progressLabel == "2/2")
    }

    @Test func aStartedRunIgnoresASecondStart() {
        var run = NikonFocusStackRun(settings: NikonFocusStackSettings())
        #expect(run.start() == .shoot(frame: 1))
        #expect(run.start() == nil)
    }

    @Test func driveOutcomesMapFromTheSessionsMFDriveOutcome() {
        typealias Outcome = NativeCameraSession.MFDriveOutcome
        #expect(NikonFocusStackDrive(Outcome.complete) == .moved)
        #expect(NikonFocusStackDrive(Outcome.endOfTravel) == .reachedLimit)
        #expect(NikonFocusStackDrive(Outcome.stepTooSmall) == .stepTooSmall)
        #expect(NikonFocusStackDrive(Outcome.refused(.deviceBusy)) == .refused)
    }

    static func feed(_ event: String, to run: inout NikonFocusStackRun) throws
        -> NikonFocusStackRun.Action?
    {
        switch event {
        case "start": return run.start()
        case "shot": return run.shotEnded(succeeded: true)
        case "shotFailed": return run.shotEnded(succeeded: false)
        case "moved": return run.driveEnded(.moved)
        case "limit": return run.driveEnded(.reachedLimit)
        case "tooSmall": return run.driveEnded(.stepTooSmall)
        case "refused": return run.driveEnded(.refused)
        case "paused": return run.pauseEnded()
        case "cancel":
            run.cancel()
            return nil
        default:
            Issue.record("unknown event \(event)")
            return nil
        }
    }

    static func describe(_ action: NikonFocusStackRun.Action?) -> String {
        switch action {
        case nil: "-"
        case .shoot(let frame): "shoot:\(frame)"
        case .drive(let towardNear, let pulses):
            "drive:\(towardNear ? "near" : "infinity"):\(pulses)"
        case .pause: "pause"
        case .finished(let outcome): "done:\(name(outcome)):\(outcome.frames)"
        }
    }

    static func name(_ outcome: NikonFocusStackOutcome) -> String {
        switch outcome {
        case .completed: "completed"
        case .reachedFocusLimit: "limit"
        case .cancelled: "cancelled"
        case .failed(_, .releaseFailed): "release"
        case .failed(_, .lensDidNotMove): "lens"
        case .failed(_, .stepTooSmall): "step"
        }
    }

    static func outcome(_ name: String, frames: Int) -> NikonFocusStackOutcome? {
        switch name {
        case "completed": .completed(frames: frames)
        case "limit": .reachedFocusLimit(frames: frames)
        case "cancelled": .cancelled(frames: frames)
        case "release": .failed(frames: frames, reason: .releaseFailed)
        case "lens": .failed(frames: frames, reason: .lensDidNotMove)
        case "step": .failed(frames: frames, reason: .stepTooSmall)
        default: nil
        }
    }
}
