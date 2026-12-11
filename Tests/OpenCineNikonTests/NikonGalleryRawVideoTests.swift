import Foundation
import OpenCineMedia
import Testing

@testable import OpenCineNikon

/// #440: a card shot in N-RAW without proxies is not empty. Unpaired RAW video masters (R3D and
/// N-RAW) list in All and Videos as cards that cannot play. A master whose proxy stands in for it
/// stays hidden unless Show RAW video is on.
@Suite struct NikonGalleryRawVideoTests {
    private static func item(_ filename: String) -> NikonGallerySourceItem {
        NikonGallerySourceItem(
            id: MediaAssetID("cam/1/\(filename)"), legacyID: filename, namespace: "cam",
            filename: filename, captureDate: "20261201T100000", pixelWidth: 6048,
            pixelHeight: 3402, sourcePixelWidth: nil, storageID: 1, storageMembership: nil,
            handle: 1, favorite: false, rating: nil, localEligible: nil)
    }

    private static let items = [
        item("A001.MOV"), item("A002.NEV"), item("A003.R3D"), item("A004.NEV"), item("A004.MP4"),
    ]

    private static func shown(_ category: MonitorMediaProjectionCategory, showsRawVideo: Bool)
        -> [String]
    {
        let policy = NikonAppleGalleryProjectionPolicy(
            items: items, now: Date(), calendar: .current, showsRawVideo: showsRawVideo)
        return policy.prepareCategory(items.map(\.id), category: category).rows
            .map { $0.id.rawValue.replacingOccurrences(of: "cam/1/", with: "") }.sorted()
    }

    @Test func nRawIsAMasterThatPairsWithItsProxy() {
        #expect(MediaClipFilename.mediaClassification(for: "A002.NEV").kind == .r3dMaster)
        #expect(MediaClipFilename.isRawVideoMaster("a002.nev"))
        #expect(MediaClipFilename.formatChip(for: "A002.NEV") == nil)
        #expect(!MediaClipFilename.isPhoto("A002.NEV"))
        #expect(
            !MediaClipFilename.shouldShowInMediaBrowser(
                filename: "A004.NEV", playableProxyStems: ["A004"]))
        #expect(
            MediaClipFilename.shouldShowInMediaBrowser(
                filename: "A002.NEV", playableProxyStems: ["A004"]))
    }

    @Test func unpairedMastersListInAllAndVideosWhilePairedOnesStayBehindTheirProxy() {
        for category in [MonitorMediaProjectionCategory.all, .videos] {
            #expect(
                Self.shown(category, showsRawVideo: false)
                    == ["A001.MOV", "A002.NEV", "A003.R3D", "A004.MP4"])
        }
    }

    @Test func showRawVideoAlsoListsMastersBehindAProxy() {
        for category in [MonitorMediaProjectionCategory.all, .videos] {
            #expect(
                Self.shown(category, showsRawVideo: true)
                    == ["A001.MOV", "A002.NEV", "A003.R3D", "A004.MP4", "A004.NEV"])
        }
        #expect(Self.shown(.photos, showsRawVideo: true).isEmpty)
    }
}
