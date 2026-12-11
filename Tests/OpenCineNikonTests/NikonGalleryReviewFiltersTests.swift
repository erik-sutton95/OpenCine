import Foundation
import OpenCineMedia
import Testing

@testable import OpenCineNikon

/// #461: the Nikon gallery offers one DATE choice per capture day and an upright SHAPE.
@Suite struct NikonGalleryReviewFiltersTests {
    private static func item(
        _ filename: String, captureDate: String, width: UInt32? = 6048, height: UInt32? = 4032,
        rating: Int? = nil, orientation: Int? = nil
    ) -> NikonGallerySourceItem {
        NikonGallerySourceItem(
            id: MediaAssetID("cam/11/\(filename)"), legacyID: filename, namespace: "cam",
            filename: filename, captureDate: captureDate, pixelWidth: width, pixelHeight: height,
            sourcePixelWidth: nil, storageID: 11, storageMembership: nil, handle: 1,
            favorite: false, rating: rating, localEligible: nil, exifOrientation: orientation)
    }

    @Test func eachCaptureDayIsADateChoiceNewestFirst() {
        let items = [
            Self.item("DSC_0001.JPG", captureDate: "20261209T090000"),
            Self.item("DSC_0002.JPG", captureDate: "20261211T143206"),
            Self.item("DSC_0003.JPG", captureDate: "20261211T150000"),
            Self.item("DSC_0004.JPG", captureDate: ""),
        ]
        let policy = NikonAppleGalleryProjectionPolicy(items: items, now: Date(), calendar: .current)
        let all = MonitorMediaProjection.project(
            items.map(\.id), request: .init(sort: .oldest), policy: policy)
        #expect(all.offered.dateWindows == ["20261211", "20261209"])
        let day = MonitorMediaProjection.project(
            items.map(\.id), request: .init(sort: .oldest, dateWindow: "20261211"), policy: policy)
        #expect(day.gridIDs == [items[1].id, items[2].id])
    }

    @Test func aSingleDayCardOffersNoDateChoice() {
        let items = [
            Self.item("DSC_0001.JPG", captureDate: "20261211T090000"),
            Self.item("DSC_0002.JPG", captureDate: "20261211T143206"),
        ]
        let policy = NikonAppleGalleryProjectionPolicy(items: items, now: Date(), calendar: .current)
        let all = MonitorMediaProjection.project(items.map(\.id), request: .init(), policy: policy)
        #expect(all.offered.dateWindows.isEmpty)
    }

    @Test func shapeReadsTheLearnedOrientationAndRatingKeepsRatedShots() {
        let items = [
            Self.item("DSC_0001.JPG", captureDate: "20261211T090000", rating: 4),
            Self.item("DSC_0002.JPG", captureDate: "20261211T090001", orientation: 8),
            Self.item("DSC_0003.JPG", captureDate: "20261211T090002", width: nil, height: nil),
        ]
        let policy = NikonAppleGalleryProjectionPolicy(items: items, now: Date(), calendar: .current)
        let all = MonitorMediaProjection.project(
            items.map(\.id), request: .init(sort: .oldest), policy: policy)
        #expect(all.offered.shapes == ["WIDE", "TALL", "UNKNOWN"])
        #expect(all.offered.ratings == [1, 2, 3, 4])
        let tall = MonitorMediaProjection.project(
            items.map(\.id), request: .init(sort: .oldest, shapes: ["TALL"]), policy: policy)
        #expect(tall.gridIDs == [items[1].id])
        let rated = MonitorMediaProjection.project(
            items.map(\.id), request: .init(sort: .oldest, minimumRating: 3), policy: policy)
        #expect(rated.gridIDs == [items[0].id])
    }
}
