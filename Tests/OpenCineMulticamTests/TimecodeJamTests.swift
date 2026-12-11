import Foundation
import OpenCineCore
import OpenCineCoreTestSupport
import Testing

@testable import OpenCineMulticam

/// Timecode jam (#454): the starts and their presets, the value each camera is written, the
/// verification of its read-back, the labels and a whole jam over scripted cameras. Every rule
/// is checked against `Fixtures/multicam-timecode-jam.tsv`, which the Kotlin twin reads too.
@Suite struct TimecodeJamTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineMulticamTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/multicam-timecode-jam.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    static func rows(_ kind: String) -> [[String]] { rows.filter { $0[0] == kind } }

    /// `key=value,key=value`; a value may hold colons but no commas.
    static func fields(_ text: String) -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: text.split(separator: ",").map { pair in
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                return (parts[0], parts.count > 1 ? parts[1] : "")
            })
    }

    static func timecode(_ label: String) -> CameraTimecode? {
        guard case .manual(let value) = TimecodeJamStart(label: label) else { return nil }
        return value
    }

    static func fps(_ text: String?) -> Int? { text.flatMap(Int.init) }

    static func outcome(_ text: String) -> TimecodeJamOutcome {
        let parts = text.split(separator: ":").map(String.init)
        let zero = CameraTimecode(hours: 0, minutes: 0, seconds: 0, frames: 0)
        switch parts[0] {
        case "verified": return .verified(zero, offsetFrames: Int(parts[1])!)
        case "skipped": return .skipped(TimecodeJamReadiness(rawValue: parts[1])!)
        case "stored": return .stored(zero)
        case "written": return .written(zero)
        case "mismatch": return .mismatch(expected: zero, observed: zero)
        default: return .refused(TimecodeJamRefusal.generic)
        }
    }

    /// The fixture's short form of an outcome: `verified <offset>`, `mismatch <expected>`,
    /// `stored`, `written`, `refused` or `skipped <readiness>`.
    static func short(_ outcome: TimecodeJamOutcome) -> String {
        switch outcome {
        case .verified(_, let offset): "verified \(offset)"
        case .mismatch(let expected, _): "mismatch \(TimecodeJam.label(expected))"
        case .stored: "stored"
        case .written: "written"
        case .refused: "refused"
        case .skipped(let readiness): "skipped \(readiness.rawValue)"
        }
    }

    @Test func startsParseAndLabelAsTheFixtureSays() throws {
        let rows = Self.rows("start")
        #expect(rows.count >= 10)
        for row in rows {
            let parsed = TimecodeJamStart(label: row[1])
            #expect((parsed?.label ?? "invalid") == row[2], "\(row)")
        }
        let presets = try #require(Self.rows("presets").first)
        #expect(TimecodeJamStart.presets.map(\.label).joined(separator: "|") == presets[2])
        let modes = try #require(Self.rows("mode").first)
        #expect(TimecodeJamMode.allCases.map(\.label).joined(separator: "|") == modes[2])
        #expect(TimecodeJamRequest() == TimecodeJamRequest(mode: .freeRun, start: .currentTime))
    }

    @Test func eachCameraIsWrittenItsRatesValue() throws {
        let rows = Self.rows("value")
        #expect(rows.count >= 8)
        for row in rows {
            let start = try #require(TimecodeJamStart(label: row[1]), "\(row)")
            let input = Self.fields(row[2])
            let value = TimecodeJam.value(
                start, framesPerSecond: Self.fps(input["fps"]),
                phoneSecondsOfDay: Double(input["phone"]!)!)
            #expect(TimecodeJam.label(value) == row[3], "\(row)")
        }
    }

    @Test func readBacksVerifyAsTheFixtureSays() throws {
        let rows = Self.rows("verify")
        #expect(rows.count >= 12)
        for row in rows {
            let input = Self.fields(row[1])
            let written = try #require(Self.timecode(input["written"]!))
            let mode = try #require(TimecodeJamMode(rawValue: input["mode"]!))
            let stored: Bool? =
                switch input["stored"] {
                case "yes": true
                case "no": false
                default: nil
                }
            let outcome = TimecodeJam.verify(
                written: written, mode: mode, framesPerSecond: Self.fps(input["fps"]),
                elapsed: .milliseconds(Int(Double(input["elapsed"]!)! * 1000)),
                observed: Self.timecode(input["observed"]!), stored: stored)
            #expect(Self.short(outcome) == row[2], "\(row)")
        }
    }

    @Test func readinessAndOutcomesReadAsTheFixtureSays() throws {
        for row in Self.rows("readiness") {
            let readiness = try #require(TimecodeJamReadiness(rawValue: row[1]))
            #expect((readiness.reason ?? "") == (row.count > 2 ? row[2] : ""), "\(row)")
        }
        let rows = Self.rows("outcome")
        #expect(rows.count >= 10)
        for row in rows {
            let parts = row[1].split(separator: ",", maxSplits: 1).map(String.init)
            let input = parts.count > 1 ? Self.fields(parts[1]) : [:]
            let zero = CameraTimecode(hours: 0, minutes: 0, seconds: 0, frames: 0)
            let outcome: TimecodeJamOutcome =
                switch parts[0] {
                case "verified": .verified(zero, offsetFrames: Int(input["offset"]!)!)
                case "mismatch":
                    .mismatch(
                        expected: Self.timecode(input["expected"]!)!,
                        observed: Self.timecode(input["observed"]!)!)
                case "stored": .stored(Self.timecode(input["written"]!)!)
                case "written": .written(Self.timecode(input["written"]!)!)
                case "refused": .refused(input["message"]!)
                default: .skipped(TimecodeJamReadiness(rawValue: input["readiness"]!)!)
                }
            #expect(outcome.label == row[2], "\(row)")
        }
    }

    @Test func summariesReadAsTheFixtureSays() {
        let rows = Self.rows("summary")
        #expect(rows.count >= 7)
        for row in rows {
            let outcomes = row[1].isEmpty ? [] : row[1].split(separator: "|").map {
                Self.outcome(String($0))
            }
            #expect(TimecodeJam.summary(outcomes) == row[2], "\(row)")
        }
    }

    @MainActor @Test func jamsRunOverScriptedCamerasAsTheFixtureSays() async throws {
        let rows = Self.rows("run")
        #expect(rows.count >= 4)
        for row in rows {
            let input = Self.fields(row[1])
            let request = TimecodeJamRequest(
                mode: try #require(TimecodeJamMode(rawValue: input["mode"]!)),
                start: try #require(TimecodeJamStart(label: input["start"]!)))
            let phone = Double(input["phone"]!)!
            let targets = row[2].split(separator: "|").enumerated().map { slot, text in
                ScriptedJamTarget(slot: slot, script: String(text))
            }
            let manual = ManualHostClock()
            let run = Task { @MainActor in
                await TimecodeJam.run(
                    request, targets: targets, clock: manual.clock, phoneSecondsOfDay: { phone })
            }
            if targets.contains(where: { $0.readiness == .ready && !$0.refuses }) {
                try await manual.waitForSleeps(1)
                manual.advance(by: TimecodeJam.settle)
            }
            let report = await run.value
            let got = targets.map { target in
                "\(target.name)=" + Self.short(report.outcomes[target.slot]!)
            }
            #expect(got.joined(separator: "|") == row[3], "\(row)")
            #expect(report.summary == row[4], "\(row)")
            for target in targets where target.readiness != .ready {
                #expect(target.writes.isEmpty, "a skipped camera is never written: \(row)")
            }
            for target in targets where target.readiness == .ready {
                #expect(target.writes.map(\.mode) == [request.mode], "\(row)")
            }
        }
    }

    @MainActor @Test func aJamWritesEveryReadyCameraBeforeItWaitsAndReadsBack() async throws {
        let a = ScriptedJamTarget(slot: 0, script: "A:ready:24:ok:01:00:01:12:none")
        let b = ScriptedJamTarget(slot: 1, script: "B:ready:25:ok:01:00:01:12:none")
        let manual = ManualHostClock()
        let run = Task { @MainActor in
            await TimecodeJam.run(
                TimecodeJamRequest(mode: .freeRun, start: TimecodeJamStart(label: "01:00:00:00")!),
                targets: [a, b], clock: manual.clock, phoneSecondsOfDay: { 0 })
        }
        try await manual.waitForSleeps(1)
        // Both writes went out before the settle; neither camera was read yet.
        #expect(a.writes.count == 1 && b.writes.count == 1)
        #expect(a.readBacks == 0 && b.readBacks == 0)
        manual.advance(by: TimecodeJam.settle)
        let report = await run.value
        #expect(a.readBacks == 1 && b.readBacks == 1)
        #expect(report.cameras.map(\.name) == ["A", "B"])
        #expect(report.ordered.allSatisfy { $0.isJammed })
    }
}

/// One scripted camera:
/// `<name>:<readiness>[:<fps>:<ok or refuse>[:<running tc or none>:<stored>]]`.
@MainActor
final class ScriptedJamTarget: TimecodeJamTarget {
    let slot: Int
    let name: String
    let readiness: TimecodeJamReadiness
    let framesPerSecond: Int?
    let refuses: Bool
    let running: CameraTimecode?
    let stored: Bool?
    private(set) var writes: [(mode: TimecodeJamMode, origin: CameraTimecode)] = []
    private(set) var readBacks = 0

    init(slot: Int, script: String) {
        let parts = script.split(separator: ":").map(String.init)
        self.slot = slot
        name = parts[0]
        readiness = TimecodeJamReadiness(rawValue: parts[1])!
        framesPerSecond = parts.count > 2 ? Int(parts[2]) : nil
        refuses = parts.count > 3 && parts[3] == "refuse"
        if parts.count > 4, parts[4] != "none" {
            running = TimecodeJamTests.timecode(parts[4...7].joined(separator: ":"))
            stored = Self.flag(parts.count > 8 ? parts[8] : "none")
        } else {
            running = nil
            stored = Self.flag(parts.count > 5 ? parts[5] : "none")
        }
    }

    private static func flag(_ text: String) -> Bool? {
        switch text {
        case "yes": true
        case "no": false
        default: nil
        }
    }

    func prepare() async -> TimecodeJamCamera {
        TimecodeJamCamera(
            slot: slot, name: name, readiness: readiness, framesPerSecond: framesPerSecond)
    }

    func write(mode: TimecodeJamMode, origin: CameraTimecode) async throws {
        writes.append((mode, origin))
        if refuses { throw TimecodeJamRefusal("The camera refused the timecode.") }
    }

    func readBack(origin: CameraTimecode) async -> TimecodeJamReadBack {
        readBacks += 1
        return TimecodeJamReadBack(running: running, stored: stored)
    }
}
