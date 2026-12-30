import Foundation
import OpenCineCameraVocabulary
import OpenCineDJI
import OpenCineMedia
import Testing

@MainActor @Suite struct DJIMediaHTTPSourceTests {
    private var file: MediaFile {
        var file = MediaFile(path: "DCIM/DJI_001/a.MP4", thumbPath: "a.scr")
        file.storage = 0; file.sizeBytes = 17
        return file
    }
    @Test func actualRoutingKeepsStorageAndURLIdentities() {
        let source = DJIMediaHTTPSource()
        #expect(source.resources(path: file.path, firstStorage: 0).map(\.storage) == [0, 1])
        #expect(source.resources(path: file.path, firstStorage: 1).map(\.storage) == [1, 0])
        #expect(source.resources(path: file.path, firstStorage: 0).map(\.url) == [
            MediaHTTP.pathURL(storage: 0, path: file.path)!, MediaHTTP.pathURL(storage: 1, path: file.path)!])
        source.rememberStorage(1, path: file.path)
        #expect(source.resolvedStorage(for: file, singleSDStorage: true) == 0)
    }
    @Test func proxyLengthNeverInheritsOriginalSize() {
        let source = DJIMediaHTTPSource()
        let read: @MainActor (DJIMediaHTTPResource, UInt64?, any MediaByteSink) async throws -> MediaTransferReceipt = { _, _, _ in .init(byteCount: 1) }
        let original = source.transferPlan(file: file, path: file.path, singleSDStorage: false, read: read)
        let proxy = source.transferPlan(file: file, path: "a.LRF", singleSDStorage: false, read: read)
        #expect(original.expectedByteCount == 17 && original.attempts.count == 2)
        #expect(proxy.expectedByteCount == nil && proxy.attempts.count == 2)
    }
    @Test func acceptedStorageWinnerAppliesOnlyToSuccessfulPlan() {
        let source = DJIMediaHTTPSource()
        let plan = source.transferPlan(file: file, path: file.path, singleSDStorage: false) { _, _, _ in .init(byteCount: 1) }
        #expect(source.resolvedStorage(for: file, singleSDStorage: false) == 0)
        plan.accepted?(1, .init(byteCount: 1))
        #expect(source.resolvedStorage(for: file, singleSDStorage: false) == 1)
        source.reset()
        #expect(source.resolvedStorage(for: file, singleSDStorage: false) == 0)
    }
    @Test func cancellationAndRetirementNeverRetry() {
        let source = DJIMediaHTTPSource()
        let original = source.transferPlan(file: file, path: file.path, singleSDStorage: false) { _, _, _ in .init(byteCount: 1) }
        let proxy = source.transferPlan(file: file, path: "a.LRF", singleSDStorage: false) { _, _, _ in .init(byteCount: 1) }
        #expect(original.retry(DJIMediaHTTPError.httpStatus(404)))
        #expect(original.retry(DJIMediaHTTPError.httpStatus(403)))
        #expect(!original.retry(DJIMediaHTTPError.httpStatus(500)))
        // Original Swift proxy transport/server fallback differs from Android and is retained.
        #expect(proxy.retry(DJIMediaHTTPError.httpStatus(500)))
        #expect(!proxy.retry(CancellationError()) && !proxy.retry(URLError(.cancelled)))
        #expect(!proxy.retry(MediaServiceError.retired))
    }
    @Test func readReentrySuppressesOutgoingSuccess() async {
        let source = DJIMediaHTTPSource()
        var current = true, requests = 0
        do {
            _ = try await source.read(file: file, path: file.path, singleSDStorage: false,
                ifCurrent: { current }) { _ in requests += 1; current = false; return .init(data: Data([9]), status: 200) }
            Issue.record("Retired source returned bytes")
        } catch { #expect(error as? MediaServiceError == .retired) }
        #expect(requests == 1 && source.resolvedStorage(for: file, singleSDStorage: false) == 0)
    }

    // MARK: Where this connection's camera serves its files

    @MainActor private final class Link { var route = MediaHTTP.Route.cameraSoftAP }
    private let station = MediaHTTP.Route(host: "192.0.2.50", addressing: .storageQuery)  // TEST-NET

    @Test func everyRequestGoesToTheConnectedCamerasAddress() {
        let link = Link()
        let source = DJIMediaHTTPSource(route: { link.route })
        #expect(source.resources(path: "a.scr", firstStorage: 0).map(\.url.host) == ["192.168.2.1", "192.168.2.1"])
        #expect(source.url(storage: 1, path: "a.scr")?.host == "192.168.2.1")
        link.route = station
        #expect(source.resources(path: "a.scr", firstStorage: 0).map(\.url.host) == ["192.0.2.50", "192.0.2.50"])
        #expect(source.url(storage: 1, path: "a.scr")?.absoluteString == "http://192.0.2.50/v2?storage=1&path=a.scr")
    }

    @Test func theCamerasOwnWiFiIsNeverAsked() async {
        let source = DJIMediaHTTPSource()
        var requests = 0
        let answer = await source.askWhetherServed(files: [file], listed: true, singleSDStorage: false,
            ifCurrent: { true }) { _ in requests += 1; return 503 }
        #expect(answer == .served && requests == 0 && source.answer == .served)
    }

    @Test func aStationThatServesAListedFileIsAskedOnce() async {
        let source = DJIMediaHTTPSource(route: { station })
        var asked: [Int] = []
        // The first storage does not hold the file; the other one does.
        for _ in 0..<2 {
            let answer = await source.askWhetherServed(files: [file], listed: true, singleSDStorage: false,
                ifCurrent: { true }) { resource in
                asked.append(resource.storage); return resource.storage == 1 ? 206 : 404
            }
            #expect(answer == .served)
        }
        #expect(asked == [0, 1], "One question per connection")
        #expect(source.resolvedStorage(for: file, singleSDStorage: false) == 1)
    }

    @Test func aRefusalOrSilenceHoldsFilesUntilTheNextConnection() async {
        let source = DJIMediaHTTPSource(route: { station })
        var asked = 0
        let refused = await source.askWhetherServed(files: [file, file], listed: true, singleSDStorage: false,
            ifCurrent: { true }) { _ in asked += 1; return 503 }
        #expect(refused == .refused(status: 503) && asked == 1)
        #expect(source.answer == .refused(status: 503))
        source.reset()
        #expect(source.answer == nil)
        let silent = await source.askWhetherServed(files: [file, file], listed: true, singleSDStorage: false,
            ifCurrent: { true }) { _ in asked += 1; throw URLError(.timedOut) }
        #expect(silent == .noAnswer && asked == 3, "Silence is asked twice, not once per storage and file")
    }

    @Test func oneLostAnswerDoesNotHoldTheFiles() async {
        let source = DJIMediaHTTPSource(route: { station })
        var asked = 0
        let answer = await source.askWhetherServed(files: [file], listed: true, singleSDStorage: false,
            ifCurrent: { true }) { _ in
                asked += 1
                if asked == 1 { throw URLError(.timedOut) }
                return 206
            }
        #expect(answer == .served && source.answer == .served && asked == 2)
    }

    @Test func missingEverywhereIsARefusalOnlyForAFinishedListing() async {
        let source = DJIMediaHTTPSource(route: { station })
        let stale = await source.askWhetherServed(files: [file], listed: false, singleSDStorage: false,
            ifCurrent: { true }) { _ in 404 }
        #expect(stale == .served && source.answer == nil, "A saved index can name a clip that is gone")
        let listed = await source.askWhetherServed(files: [file], listed: true, singleSDStorage: false,
            ifCurrent: { true }) { _ in 404 }
        #expect(listed == .refused(status: 404) && source.answer == .refused(status: 404))
    }

    @Test func anAnswerFromARetiredConnectionIsNotKept() async {
        let source = DJIMediaHTTPSource(route: { station })
        var current = true
        let answer = await source.askWhetherServed(files: [file], listed: true, singleSDStorage: false,
            ifCurrent: { current }) { _ in current = false; return 503 }
        #expect(answer == nil && source.answer == nil)
    }
}
