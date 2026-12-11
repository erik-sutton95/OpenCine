import Foundation
import OpenCineCore
import Testing

@testable import OpenCineMedia

/// The Swift half of `Fixtures/recording-time.tsv`; Kotlin reads the same rows.
@Suite struct RecordingTimeLabelVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineMediaTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/recording-time.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    @Test func labelsReadTheSharedText() {
        #expect(Self.rows.count > 8)
        for row in Self.rows {
            let origin: ObservationOrigin = row[1] == "estimated" ? .estimated : .cameraReported
            let label = RecordingTimeLabel.label(Int64(row[0]), origin: origin)
            #expect((label ?? "-") == row[2], "\(row)")
        }
    }
}
