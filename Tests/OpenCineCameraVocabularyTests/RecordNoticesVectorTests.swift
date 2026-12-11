import Foundation
import Testing

@testable import OpenCineCameraVocabulary

/// The Swift half of `Fixtures/record-notices.tsv`. Kotlin reads the same rows
/// (`RecordNoticesVectorTest`), so a blocked or stopped take reads the same on both platforms.
@Suite struct RecordNoticesVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineCameraVocabularyTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/record-notices.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    @Test func everyBlockReadsTheSharedNotice() throws {
        let rows = Self.rows.filter { $0.first == "block" }
        #expect(rows.map { $0[1] } == RecordBlock.allCases.map(\.rawValue), "priority order")
        for row in rows {
            let block = try #require(RecordBlock(rawValue: row[1]))
            #expect(block.notice == row[2], "\(row)")
            #expect(block.isAnnounced == (row[3] == "true"), "\(row)")
        }
    }

    @Test func everyInterruptionReadsTheSharedNotice() throws {
        let rows = Self.rows.filter { $0.first == "interruption" }
        #expect(Set(rows.map { $0[1] }) == Set(RecordInterruption.allCases.map(\.rawValue)))
        for row in rows {
            let interruption = try #require(RecordInterruption(rawValue: row[1]))
            #expect(interruption.notice == row[2], "\(row)")
        }
    }

    @Test func aNoticeCarriesItsSeverity() throws {
        let rows = Self.rows.filter { $0.first == "severity" }
        #expect(!rows.isEmpty)
        for row in rows {
            #expect(NoticeSeverity(notice: row[1]).rawValue == row[2], "\(row)")
        }
    }

    @Test func theMostActionableReasonLeads() {
        #expect(RecordBlock.primary([.stillWriting, .cardFull, .lensError]) == .cardFull)
        #expect(RecordBlock.primary([]) == nil)
    }
}
