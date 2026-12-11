import Foundation
import Testing

@testable import OpenCineNikon

/// The body's own open capture runs (focus shift #458, interval timer #459): the status dataset,
/// the completion event and what each answer tells the operator. Checked against
/// `Fixtures/nikon-open-capture.tsv`, which the Kotlin twin reads too.
@Suite struct NikonOpenCaptureTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineNikonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/nikon-open-capture.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    static func rows(_ kind: String) -> [[String]] { rows.filter { $0[0] == kind } }

    static func sort(_ name: String) -> NikonOpenCaptureSort {
        name == "focusShift" ? .focusShift : .intervalTimer
    }

    static func bytes(_ hex: String) -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    @Test func theCatalogNamesTheOpenCaptureCodes() {
        #expect(NikonOpenCaptureSort.intervalTimer.rawValue == 1)
        #expect(NikonOpenCaptureSort.focusShift.rawValue == 2)
        #expect(PTPPropertyCode.specialShootingMode.rawValue == 0x0001_D002)
        #expect(NikonOpenCaptureCompletion.eventCode == 0xC10F)
        #expect(PTPOperationCode.initiateOpenCaptureV.rawValue == 0x9445)
        #expect(PTPOperationCode.terminateOpenCaptureV.rawValue == 0x9446)
        #expect(PTPOperationCode.getOpenCaptureInfo.rawValue == 0x9447)
    }

    @Test func theStatusDatasetDecodesAsTheFixtureSays() {
        let rows = Self.rows("info")
        #expect(rows.count >= 4)
        for row in rows {
            let info = NikonOpenCaptureInfo(data: Self.bytes(row[1]))
            if row[2] == "-" {
                #expect(info == nil, "\(row)")
                continue
            }
            let expected: NikonSpecialShootingMode =
                switch row[2] {
                case "stopped": .off
                case "intervalTimer": .intervalTimer
                case "focusShift": .focusShift
                default: .other(UInt8(Self.bytes(row[1])[2]))
                }
            #expect(info?.condition == expected, "\(row)")
            #expect(info?.shots == UInt32(row[3]), "\(row)")
            #expect(info?.seconds == UInt32(row[4]), "\(row)")
        }
    }

    @Test func startedRunsReadAsTheFixtureSays() {
        let rows = Self.rows("started")
        #expect(rows.count >= 2)
        for row in rows {
            let start = NikonOpenCaptureStart(
                sort: Self.sort(row[1]), responseParameters: [UInt32(row[2])!, UInt32(row[3])!])
            #expect(start.shots == UInt32(row[2]))
            #expect(start.message == row[4], "\(row)")
        }
        #expect(NikonOpenCaptureStart(sort: .focusShift, responseParameters: []).shots == 0)
    }

    @Test func completionEventsReadAsTheFixtureSays() throws {
        let rows = Self.rows("complete")
        #expect(rows.count >= 4)
        for row in rows {
            let event = PTPEvent(
                eventCode: 0xC10F,
                parameters: [UInt32(row[2])!, UInt32(row[3], radix: 16)!])
            let completion = try #require(event.openCaptureCompletion, "\(row)")
            #expect(completion.startedOnCamera == (row[4] == "1"), "\(row)")
            #expect(completion.message(for: Self.sort(row[1])) == row[5], "\(row)")
        }
        #expect(PTPEvent(eventCode: 0x4002, parameters: [1]).openCaptureCompletion == nil)
        #expect(PTPEvent(eventCode: 0xC10F, parameters: []).openCaptureCompletion != nil)
    }

    @Test func captureSkipEventsReadAsTheFixtureSays() throws {
        let rows = Self.rows("skip")
        #expect(rows.count >= 2)
        for row in rows {
            let event = PTPEvent(eventCode: 0xC103, parameters: [UInt32(row[1])!])
            let skip = try #require(event.captureSkip, "\(row)")
            #expect(skip.message == row[2], "\(row)")
        }
        #expect(PTPEvent(eventCode: 0xC10F, parameters: [1]).captureSkip == nil)
    }

    @Test func refusalsReadAsTheFixtureSays() {
        let rows = Self.rows("refusal")
        #expect(rows.count >= 8)
        for row in rows {
            let message = Self.sort(row[1]).refusalMessage(
                rawResponseCode: UInt16(row[2], radix: 16)!)
            #expect(message == row[3], "\(row)")
        }
    }

    @Test func specialShootingModeDecodesTheUInt8() {
        #expect(NikonSpecialShootingMode(data: Data([0])) == .off)
        #expect(NikonSpecialShootingMode(data: Data([1])) == .intervalTimer)
        #expect(NikonSpecialShootingMode(data: Data([2])) == .focusShift)
        #expect(NikonSpecialShootingMode(data: Data([9])) == .other(9))
        #expect(NikonSpecialShootingMode(data: Data()) == nil)
    }
}
