import Foundation
import MonitorPresentation
import Testing

struct MonitorPhotoPageSwipeTests {
    @Test func aSidewaysSwipePagesAndAShortOrSteepOneDoesNot() {
        #expect(MonitorPhotoPageSwipe.classify(dx: -120, dy: 10) == .next)
        #expect(MonitorPhotoPageSwipe.classify(dx: 120, dy: -20) == .previous)
        #expect(MonitorPhotoPageSwipe.classify(dx: -40, dy: 0) == .none)
        #expect(MonitorPhotoPageSwipe.classify(dx: -100, dy: 80) == .none)
        #expect(MonitorPlaybackZoom(maximumScale: MonitorPlaybackZoom.stillMaxScale).maximumScale == 8)
    }

    @Test func theNeighbourStopsAtEitherEndAndABurstPagesAsItsGalleryItem() {
        let list = ["a", "b", "c"]
        #expect(MonitorPhotoPageSwipe.next.neighbour(in: list, of: ["a"]) == "b")
        #expect(MonitorPhotoPageSwipe.previous.neighbour(in: list, of: ["b"]) == "a")
        #expect(MonitorPhotoPageSwipe.next.neighbour(in: list, of: ["c"]) == nil)
        #expect(MonitorPhotoPageSwipe.previous.neighbour(in: list, of: ["a"]) == nil)
        #expect(MonitorPhotoPageSwipe.none.neighbour(in: list, of: ["a"]) == nil)
        // A burst frame the gallery lists only by its cover pages from the cover.
        #expect(MonitorPhotoPageSwipe.next.neighbour(in: list, of: ["b2", "b1", "b"]) == "c")
        #expect(MonitorPhotoPageSwipe.next.neighbour(in: list, of: ["z"]) == nil)
    }
}
