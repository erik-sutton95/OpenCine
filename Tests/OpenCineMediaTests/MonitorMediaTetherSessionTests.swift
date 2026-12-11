import Foundation
import OpenCineMedia
import Testing

@Suite struct MonitorMediaTetherSessionTests {
    private let utc = TimeZone(identifier: "UTC")!
    private let a = MediaAssetID("a")
    private let b = MediaAssetID("b")
    private let c = MediaAssetID("c")
    private let d = MediaAssetID("d")

    @Test func captureStampsReadTheCameraClockAndRejectAnythingElse() {
        #expect(MonitorMediaCaptureStamp.normalized("20261211T143205") == "20261211T143205")
        #expect(MonitorMediaCaptureStamp.normalized("20261211T143205.3") == "20261211T143205")
        #expect(MonitorMediaCaptureStamp.normalized("20261211T143205+0100") == "20261211T143205")
        #expect(MonitorMediaCaptureStamp.normalized("") == nil)
        #expect(MonitorMediaCaptureStamp.normalized("2026-12-11 14:32") == nil)
        #expect(MonitorMediaCaptureStamp.normalized("20261211") == nil)
    }

    @Test func theSessionStartsAFewSecondsBeforeItsClockReadingAndIsNamedByDateAndTime() {
        // 2026-12-11 14:32:10 UTC.
        let started = Date(timeIntervalSince1970: 1_796_999_530)
        let session = MonitorMediaTetherSession(started: started, timeZone: utc)
        #expect(session.capturedSince == "20261211T143205")
        #expect(session.name == "11 DEC 14:32")
        #expect(session.scopeChoices.map(\.id) == ["session", "all"])
        #expect(session.scopeChoices.map(\.label) == ["SESSION 11 DEC 14:32", "ALL MEDIA"])
    }

    @Test func theSessionScopeKeepsOnlyCapturesOnOrAfterTheSessionStart() {
        let policy = StampPolicy(rows: [
            .init(id: a, captureStamp: "20261211T120000"),
            .init(id: b, captureStamp: "20261211T143205"),
            .init(id: c, captureStamp: "20261211T150000"),
            .init(id: d),
        ])
        let all = MonitorMediaProjection.project([a, b, c, d], request: .init(), policy: policy)
        #expect(all.gridIDs == [a, b, c, d])
        let session = MonitorMediaProjection.project(
            [a, b, c, d], request: .init(capturedSince: "20261211T143205"), policy: policy)
        // A capture with no readable date cannot be shown to belong to the session.
        #expect(session.gridIDs == [b, c])
    }

    @Test func followLatestOpensTheNewestArrivalAndNeverTheCardItAlreadyListed() {
        var follow = MonitorMediaFollowLatest()
        let policy = StampPolicy(rows: [
            .init(id: a, captureStamp: "20261211T120000"),
            .init(id: b, captureStamp: "20261211T120100"),
            .init(id: c, captureStamp: "20261211T120200"),
        ])
        let first = MonitorMediaProjection.project([a], request: .init(), policy: policy)
        // Off: listings are still learned, so turning it on later never reopens old captures.
        #expect(follow.observe(listing: [.init(id: a, captureStamp: "20261211T120000")], in: first) == nil)
        follow.isOn = true
        let second = MonitorMediaProjection.project([a, b, c], request: .init(), policy: policy)
        let target = follow.observe(
            listing: [
                .init(id: a, captureStamp: "20261211T120000"),
                .init(id: b, captureStamp: "20261211T120100"),
                .init(id: c, captureStamp: "20261211T120200"),
            ], in: second)
        #expect(target == c)
        // The same listing again holds no arrival.
        #expect(
            follow.observe(
                listing: [
                    .init(id: a, captureStamp: "20261211T120000"),
                    .init(id: b, captureStamp: "20261211T120100"),
                    .init(id: c, captureStamp: "20261211T120200"),
                ], in: second) == nil)
    }

    @Test func followLatestSkipsArrivalsTheFiltersHideAndOpensABurstThroughItsCover() {
        var follow = MonitorMediaFollowLatest(isOn: true)
        let empty = MonitorMediaProjection.project([], request: .init(), policy: StampPolicy(rows: []))
        #expect(follow.observe(listing: [], in: empty) == nil)
        // c is the newest arrival but the request filters it out; b is a burst frame shown
        // through its cover a.
        let policy = StampPolicy(
            rows: [
                .init(id: a, format: "JPEG", captureStamp: "20261211T120000"),
                .init(id: b, format: "JPEG", captureStamp: "20261211T120001"),
                .init(id: c, format: "MOV", captureStamp: "20261211T120200"),
            ], groups: [.init(representative: a, members: [a, b])])
        let result = MonitorMediaProjection.project(
            [a, b, c], request: .init(formats: ["JPEG"]), policy: policy)
        #expect(result.gridIDs == [a])
        let target = follow.observe(
            listing: [
                .init(id: a, captureStamp: "20261211T120000"),
                .init(id: b, captureStamp: "20261211T120001"),
                .init(id: c, captureStamp: "20261211T120200"),
            ], in: result)
        #expect(target == a)
    }
}

private struct StampPolicy: MonitorMediaProjectionPolicy {
    let rows: [MonitorMediaProjectionFacts]
    var groupList: [MonitorMediaProjectionGroup] = []
    let groupStage = MonitorMediaProjectionGroupStage.beforeSort
    init(rows: [MonitorMediaProjectionFacts], groups: [MonitorMediaProjectionGroup] = []) {
        self.rows = rows
        groupList = groups
    }
    func prepareCategory(_ ids: [MediaAssetID], category: MonitorMediaProjectionCategory)
        -> MonitorMediaProjectionCategoryFacts
    {
        .init(rows: rows.filter { ids.contains($0.id) })
    }
    func compare(_ lhs: MediaAssetID, _ rhs: MediaAssetID, sort: MonitorMediaProjectionSort)
        -> ComparisonResult
    { .orderedSame }
    func groups(_ ids: [MediaAssetID]) -> [MonitorMediaProjectionGroup] { groupList }
}
