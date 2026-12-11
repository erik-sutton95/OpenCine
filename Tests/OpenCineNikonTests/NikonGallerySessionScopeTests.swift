import Foundation
import OpenCineMedia
import Testing

@testable import OpenCineNikon

/// #439: the tethered review session scope reads each listed object's card capture date.
@Suite struct NikonGallerySessionScopeTests {
    private static func item(_ filename: String, captureDate: String) -> NikonGallerySourceItem {
        NikonGallerySourceItem(
            id: MediaAssetID("cam/11/\(filename)"), legacyID: filename, namespace: "cam",
            filename: filename, captureDate: captureDate, pixelWidth: 6048, pixelHeight: 4000,
            sourcePixelWidth: nil, storageID: 11, storageMembership: nil, handle: 1,
            favorite: false, rating: nil, localEligible: nil)
    }

    @Test func theSessionScopeKeepsCapturesFromTheSessionStartOnward() {
        let items = [
            Self.item("DSC_0001.JPG", captureDate: "20261211T090000"),
            Self.item("DSC_0002.JPG", captureDate: "20261211T143206"),
            Self.item("DSC_0003.MOV", captureDate: "20261211T150000.5"),
            Self.item("DSC_0004.JPG", captureDate: ""),
        ]
        let policy = NikonAppleGalleryProjectionPolicy(items: items, now: Date(), calendar: .current)
        let session = MonitorMediaProjection.project(
            items.map(\.id), request: .init(sort: .oldest, capturedSince: "20261211T143205"),
            policy: policy)
        #expect(session.gridIDs == [items[1].id, items[2].id])
        let all = MonitorMediaProjection.project(
            items.map(\.id), request: .init(sort: .oldest), policy: policy)
        #expect(all.gridIDs.count == 4)
    }
}
