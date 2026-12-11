import Foundation
import OpenCineCameraVocabulary
import Testing

@testable import OpenCineNikon

/// `Fixtures/nikon-exposure-program.tsv`: what the exposure program decides on a Nikon body. Kotlin
/// reads the same rows (`NikonExposureProgramVectorTest`).
@Suite struct NikonExposureProgramVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineNikonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/nikon-exposure-program.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    private static func value(_ text: String) -> String? { text == "-" ? nil : text }

    @Test func aUserBankRunsItsOwnProgram() {
        let rows = Self.rows.filter { $0.first == "effective" }
        #expect(rows.count >= 5)
        for row in rows {
            #expect(
                NikonExposureProgram.effective(
                    mode: Self.value(row[1]), userModeProgram: Self.value(row[2]))
                    == Self.value(row[3]), "\(row)")
        }
    }

    @Test func theVideoModeChipHidesInR3DNE() {
        let rows = Self.rows.filter { $0.first == "videoReadout" }
        #expect(rows.count >= 4)
        for row in rows {
            #expect(
                NikonExposureProgram.showsVideoReadout(codec: Self.value(row[1]) ?? "")
                    == (row[2] == "true"), "\(row)")
        }
    }

    @Test func r3dNEInAutoLeavesNoISOToSet() {
        let rows = Self.rows.filter { $0.first == "iso" }
        #expect(rows.count >= 5)
        for row in rows {
            #expect(
                NikonExposureProgram.isoUnavailability(
                    codec: Self.value(row[1]) ?? "", mode: Self.value(row[2]),
                    userModeProgram: Self.value(row[3]))
                    == Self.value(row[4]).flatMap(ControlUnavailability.init(rawValue:)), "\(row)")
        }
    }

    @Test func noBodyChangesItsProgramDuringATake() {
        let rows = Self.rows.filter { $0.first == "mode" }
        #expect(rows.count == 2)
        for row in rows {
            #expect(
                NikonExposureProgram.modeUnavailability(isRecording: row[1] == "true")
                    == Self.value(row[2]).flatMap(ControlUnavailability.init(rawValue:)), "\(row)")
        }
    }
}

/// #428: the video poll reads the program a U bank runs, so the ISO and Mode tiles follow it.
@Test func theVideoPollReadsTheUserBankProgram() {
    let order = PTPPropertyCode.liveMonitorPollOrder
    let mode = order.firstIndex(of: .exposureProgramMode)
    let bank = order.firstIndex(of: .userMode)
    #expect(mode != nil && bank != nil)
    #expect(PTPPropertyCode.recordingMonitorPollOrder.contains(.userMode) == false)
}
