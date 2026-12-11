import Foundation
import Testing

@testable import OpenCineCameraVocabulary

/// The Swift half of `Fixtures/control-notices.tsv`. Kotlin reads the same rows
/// (`ControlNoticesVectorTest`), so a refused change reads the same on both platforms.
@Suite struct ControlNoticesVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineCameraVocabularyTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/control-notices.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    @Test func everyRefusalReadsTheSharedNotice() throws {
        let rows = Self.rows.filter { $0.first == "refusal" }
        #expect(Set(rows.map { $0[1] }) == Set(ControlRefusal.allCases.map(\.rawValue)))
        for row in rows {
            let refusal = try #require(ControlRefusal(rawValue: row[1]))
            #expect(refusal.notice(setting: row[2]) == row[3], "\(row)")
            #expect(refusal.isTransient == (row[4] == "true"), "\(row)")
        }
    }

    @Test func everyGreyTileReasonReadsTheSharedNotice() throws {
        let rows = Self.rows.filter { $0.first == "unavailable" }
        #expect(Set(rows.map { $0[1] }) == Set(ControlUnavailability.allCases.map(\.rawValue)))
        for row in rows {
            let reason = try #require(ControlUnavailability(rawValue: row[1]))
            #expect(reason.notice(setting: row[2]) == row[3], "\(row)")
        }
    }
}
