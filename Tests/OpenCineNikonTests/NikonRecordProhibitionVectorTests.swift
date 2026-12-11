import Foundation
import OpenCineCameraVocabulary
import Testing

@testable import OpenCineNikon

/// `Fixtures/nikon-record-prohibition.tsv`: why a body will not record, per bit layout. The
/// interruption rows are shared with Kotlin (`NikonRecordInterruptionVectorTest`), which receives
/// the event code raw.
@Suite struct NikonRecordProhibitionVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineNikonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/nikon-record-prohibition.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    private static func hex(_ text: String) -> UInt32? {
        text == "-" ? nil : UInt32(text.dropFirst(2), radix: 16)
    }

    private static func blocks(_ text: String?) -> [RecordBlock] {
        (text ?? "").split(separator: ",").compactMap { RecordBlock(rawValue: String($0)) }
    }

    @Test func eachBodyDecodesItsOwnBitsAndIgnoresReservedOnes() throws {
        let rows = Self.rows.filter { $0.first == "prohibition" }
        #expect(rows.count >= 10)
        for row in rows {
            let raw = try #require(Self.hex(row[2]))
            let expected = Self.blocks(row.count > 3 ? row[3] : nil)
            #expect(NikonRecordProhibition.blocks(raw, cameraName: row[1]) == expected, "\(row)")
        }
    }

    @Test func aRefusedStartNamesTheProhibitionOrTheResponse() throws {
        let rows = Self.rows.filter { $0.first == "start" }
        #expect(!rows.isEmpty)
        for row in rows {
            let response = try #require(Self.hex(row[2]).flatMap { PTPResponseCode(rawValue: UInt16($0)) })
            let blocks = NikonRecordProhibition.startRefusal(
                response: response, prohibition: Self.hex(row[3]), cameraName: row[1])
            #expect(blocks == Self.blocks(row[4]), "\(row)")
        }
    }

    @Test func anInterruptedTakeNamesASlowCard() {
        for row in Self.rows.filter({ $0.first == "interruption" }) {
            let code = row[1] == "-" ? nil : UInt32(row[1])
            #expect(RecordInterruption(nikonErrorCode: code).rawValue == row[2], "\(row)")
        }
    }
}
