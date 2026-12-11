import Foundation
import Testing

@testable import OpenCineNikon

/// Timecode settings (#453): the bytes each choice puts on the wire, what a readback shows, and
/// when the body refuses a change. Choices and rules are also checked against
/// `Fixtures/nikon-timecode.tsv`, which the Kotlin twin reads.
@Suite struct NikonTimecodeTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineNikonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/nikon-timecode.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    static let settings: [String: PTPPropertyCode] = [
        "recording": .recordTimeCodes, "countUp": .countUpMethod, "dropFrame": .dropFrame,
        "origin": .timeCodeOrigin,
    ]

    @Test func choicesAndDefaultsMatchTheSharedFixture() {
        let options: [String: [String]] = [
            "recording": NikonTimecodeSettings.recordingOptions,
            "countUp": NikonTimecodeSettings.countUpOptions,
            "dropFrame": NikonTimecodeSettings.dropFrameOptions,
            "origin": NikonTimecodeSettings.originPresets,
        ]
        let bases: [String: String] = [
            "recording": NikonTimecodeSettings.recordingBase,
            "countUp": NikonTimecodeSettings.countUpBase,
            "dropFrame": NikonTimecodeSettings.dropFrameBase,
            "origin": NikonTimecodeSettings.originBase,
        ]
        let optionRows = Self.rows.filter { $0[0] == "options" }
        let baseRows = Self.rows.filter { $0[0] == "base" }
        #expect(optionRows.count == options.count, "fixture missing")
        for row in optionRows { #expect(options[row[1]] == Array(row.dropFirst(2)), "\(row[1])") }
        #expect(baseRows.count == bases.count)
        for row in baseRows { #expect(bases[row[1]] == row[2], "\(row[1])") }
    }

    @Test func locksFollowTheFixture() throws {
        let rows = Self.rows.filter { $0[0] == "lock" }
        #expect(!rows.isEmpty)
        for row in rows {
            let settings = NikonTimecodeSettings(recording: row[2] == "-" ? nil : row[2])
            let property = try #require(Self.settings[row[3]])
            let locked = !settings.isWritable(property, isRecording: row[1] == "1")
            #expect(locked == (row[4] == "1"), "\(row)")
            #expect((settings.lockedReason(property, isRecording: row[1] == "1") != nil) == locked)
        }
    }

    @Test func manualFrameRangeFollowsTheFixture() {
        let rows = Self.rows.filter { $0[0] == "maxFrame" }
        #expect(!rows.isEmpty)
        for row in rows {
            let expected = row[2] == "-" ? nil : Int(row[2])
            #expect(NikonTimecodeOrigin.maxFrame(frameRate: Double(row[1])) == expected, "\(row)")
        }
        #expect(NikonTimecodeOrigin.maxFrame(frameRate: nil) == nil)
    }

    @Test func originLabelsFollowTheFixture() {
        let rows = Self.rows.filter { $0[0] == "origin" }
        #expect(!rows.isEmpty)
        for row in rows {
            let expected = row[2] == "-" ? nil : row[2]
            #expect(NikonTimecodeOrigin(label: row[1])?.label == expected, "\(row)")
        }
    }

    @Test func eachChoiceWritesTheSpecBytes() {
        func write(_ control: PTPCameraControl, _ label: String) -> [UInt32: [UInt8]]? {
            PTPCameraPropertyWrite.request(control: control, label: label).map {
                [$0.property.rawValue: Array($0.data)]
            }
        }
        #expect(write(.recordTimecode, "Off") == [0xD1FB: [0]])
        #expect(write(.recordTimecode, "On") == [0xD1FB: [1]])
        #expect(write(.recordTimecode, "On + HDMI") == [0xD1FB: [2]])
        #expect(write(.timecodeCountUp, "Rec Run") == [0xD1FC: [0]])
        #expect(write(.timecodeCountUp, "Free Run") == [0xD1FC: [1]])
        #expect(write(.timecodeDropFrame, "Off") == [0xD1FE: [0]])
        #expect(write(.timecodeDropFrame, "On") == [0xD1FE: [1]])
        // AUINT8: a UINT32 element count of five, then mode, hour, minute, second, frame. The
        // reset is the origin write with mode 0, the time fields zero.
        #expect(write(.timecodeOrigin, "00:00:00:00") == [0xD1FD: [5, 0, 0, 0, 0, 0, 0, 0, 0]])
        #expect(write(.timecodeOrigin, "Reset") == [0xD1FD: [5, 0, 0, 0, 0, 0, 0, 0, 0]])
        #expect(write(.timecodeOrigin, "Current time") == [0xD1FD: [5, 0, 0, 0, 2, 0, 0, 0, 0]])
        #expect(write(.timecodeOrigin, "10:20:30:12") == [0xD1FD: [5, 0, 0, 0, 1, 10, 20, 30, 12]])
        #expect(write(.recordTimecode, "HDMI") == nil)
        #expect(write(.timecodeCountUp, "Free") == nil)
        #expect(write(.timecodeOrigin, "24:00:00:00") == nil)
    }

    @Test func readbackShowsTheBodysSettingsAndUnknownStaysNil() {
        var snapshot = PTPCameraPropertySnapshot()
        #expect(snapshot.timecode == NikonTimecodeSettings())
        snapshot = snapshot.applying(property: .recordTimeCodes, data: Data([2]))
        snapshot = snapshot.applying(property: .countUpMethod, data: Data([1]))
        snapshot = snapshot.applying(property: .dropFrame, data: Data([0]))
        snapshot = snapshot.applying(
            property: .timeCodeOrigin, data: Data([5, 0, 0, 0, 1, 1, 2, 3, 4]))
        #expect(snapshot.timecode.recording == "On + HDMI")
        #expect(snapshot.timecode.countUp == "Free Run")
        #expect(snapshot.timecode.dropFrame == "Off")
        #expect(snapshot.timecode.origin?.label == "01:02:03:04")

        // The time fields are undefined unless the mode is manual.
        snapshot = snapshot.applying(
            property: .timeCodeOrigin, data: Data([5, 0, 0, 0, 2, 0xFF, 0xFF, 0xFF, 0xFF]))
        #expect(snapshot.timecode.origin == .currentTime)
        snapshot = snapshot.applying(
            property: .timeCodeOrigin, data: Data([5, 0, 0, 0, 0, 7, 7, 7, 7]))
        #expect(snapshot.timecode.origin?.label == "00:00:00:00")

        // Out-of-spec values read as unknown rather than as a wrong setting.
        snapshot = snapshot.applying(property: .recordTimeCodes, data: Data([3]))
        snapshot = snapshot.applying(property: .timeCodeOrigin, data: Data([5, 0, 0, 0, 1, 24]))
        #expect(snapshot.timecode.recording == nil)
        #expect(snapshot.timecode.origin == nil)
        #expect(snapshot.timecode.countUp == "Free Run", "other settings are kept")
    }

    @Test func originPickerKeepsTheBodysManualValueBesideThePresets() {
        let presets = NikonTimecodeSettings.originPresets
        #expect(NikonTimecodeSettings.originOptions(current: nil) == presets)
        #expect(
            NikonTimecodeSettings.originOptions(current: .manual(hour: 1))
                == NikonTimecodeSettings.originPresets)
        #expect(
            NikonTimecodeSettings.originOptions(
                current: .manual(hour: 2, minute: 30, second: 0, frame: 5))
                == ["00:00:00:00", "01:00:00:00", "10:00:00:00", "02:30:00:05", "Current time"])
    }

    @Test func manualFrameClampsToTheFrameRate() {
        let origin = NikonTimecodeOrigin.manual(hour: 1, minute: 0, second: 0, frame: 29)
        #expect(origin.clamped(maxFrame: 23).label == "01:00:00:23")
        #expect(origin.clamped(maxFrame: 29) == origin)
        #expect(origin.clamped(maxFrame: nil) == origin)
        #expect(NikonTimecodeOrigin.currentTime.clamped(maxFrame: 23) == .currentTime)
    }

    @Test func theMonitorReadsTheSettingsAndActsOnTheirChangeEvents() {
        for property in NikonTimecodeSettings.properties {
            #expect(PTPPropertyCode.liveMonitorPollOrder.contains(property))
            #expect(PTPPropertyCode.isMonitoredChange(property))
        }
        // A take polls only the compact health set; the body refuses timecode changes then.
        #expect(
            Set(PTPPropertyCode.recordingMonitorPollOrder)
                .isDisjoint(with: NikonTimecodeSettings.properties))
    }
}
