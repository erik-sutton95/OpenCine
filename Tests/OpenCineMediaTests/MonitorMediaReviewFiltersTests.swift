import Foundation
import OpenCineMedia
import Testing

/// #461: SHAPE and RATING filters, and one DATE choice per capture day.
@Suite struct MonitorMediaReviewFiltersTests {
    private let a = MediaAssetID("a")
    private let b = MediaAssetID("b")
    private let c = MediaAssetID("c")
    private let d = MediaAssetID("d")

    @Test func shapesReadTheUprightFrame() {
        #expect(MonitorMediaShape.classify(width: 6048, height: 4032) == .wide)
        #expect(MonitorMediaShape.classify(width: 6048, height: 4032, exifOrientation: 6) == .tall)
        #expect(MonitorMediaShape.classify(width: 2160, height: 3840) == .tall)
        #expect(MonitorMediaShape.classify(width: 4032, height: 4032) == .square)
        #expect(MonitorMediaShape.classify(width: 4040, height: 4000) == .square)
        #expect(MonitorMediaShape.classify(width: nil, height: 4000) == .unknown)
        #expect(MonitorMediaShape.classify(width: 0, height: 0) == .unknown)
    }

    @Test func captureDaysAreTheCameraDateWithAShortLabel() {
        #expect(MonitorMediaCaptureStamp.day("20261211T143210") == "20261211")
        #expect(MonitorMediaCaptureStamp.day("20261211") == "20261211")
        #expect(MonitorMediaCaptureStamp.day("20261311T143210") == nil)
        #expect(MonitorMediaCaptureStamp.day("2026121") == nil)
        #expect(MonitorMediaCaptureStamp.day("") == nil)
        #expect(MonitorMediaCaptureStamp.dayLabel("20261211", currentYear: 2026) == "11 DEC")
        #expect(MonitorMediaCaptureStamp.dayLabel("20250102", currentYear: 2026) == "2 JAN 2025")
        #expect(MonitorMediaRatingThreshold.label(3) == "3+")
    }

    @Test func shapeAndRatingChoicesAreOfferedOnlyWhenTheySplitTheListing() {
        let policy = FactsPolicy(rows: [
            .init(id: a, rating: 5, shape: "WIDE"),
            .init(id: b, rating: 3, shape: "TALL"),
            .init(id: c, rating: nil, shape: "WIDE"),
            .init(id: d, rating: 0, shape: "UNKNOWN"),
        ])
        let all = MonitorMediaProjection.project([a, b, c, d], request: .init(), policy: policy)
        #expect(all.offered.shapes == ["WIDE", "TALL", "UNKNOWN"])
        #expect(all.offered.ratings == [1, 2, 3, 4, 5])
        let wide = FactsPolicy(rows: [.init(id: a, rating: 2, shape: "WIDE"), .init(id: b, rating: 2, shape: "WIDE")])
        let same = MonitorMediaProjection.project([a, b], request: .init(), policy: wide)
        #expect(same.offered.shapes.isEmpty)
        #expect(same.offered.ratings.isEmpty)
    }

    @Test func shapeAndMinimumRatingFilterTheGrid() {
        let policy = FactsPolicy(rows: [
            .init(id: a, rating: 5, shape: "WIDE"),
            .init(id: b, rating: 3, shape: "TALL"),
            .init(id: c, rating: nil, shape: "WIDE"),
            .init(id: d, rating: 0, shape: "UNKNOWN"),
        ])
        func grid(_ request: MonitorMediaProjectionRequest) -> [MediaAssetID] {
            MonitorMediaProjection.project([a, b, c, d], request: request, policy: policy).gridIDs
        }
        #expect(grid(.init(shapes: ["WIDE"])) == [a, c])
        #expect(grid(.init(shapes: ["TALL", "UNKNOWN"])) == [b, d])
        #expect(grid(.init(minimumRating: 3)) == [a, b])
        #expect(grid(.init(minimumRating: 4)) == [a])
        #expect(grid(.init(shapes: ["WIDE"], minimumRating: 1)) == [a])
        // Choices come from the category, so a narrowed grid keeps offering the way back.
        #expect(
            MonitorMediaProjection.project([a, b, c, d], request: .init(minimumRating: 4), policy: policy)
                .offered.ratings == [1, 2, 3, 4, 5])
    }
}

private struct FactsPolicy: MonitorMediaProjectionPolicy {
    let rows: [MonitorMediaProjectionFacts]
    let groupStage = MonitorMediaProjectionGroupStage.beforeSort
    func prepareCategory(_ ids: [MediaAssetID], category: MonitorMediaProjectionCategory)
        -> MonitorMediaProjectionCategoryFacts
    { .init(rows: rows.filter { ids.contains($0.id) }) }
    func compare(_ lhs: MediaAssetID, _ rhs: MediaAssetID, sort: MonitorMediaProjectionSort)
        -> ComparisonResult
    { .orderedSame }
    func groups(_ ids: [MediaAssetID]) -> [MonitorMediaProjectionGroup] { [] }
}
