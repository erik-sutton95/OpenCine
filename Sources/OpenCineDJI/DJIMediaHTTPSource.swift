import Foundation
import OpenCineCameraVocabulary
import OpenCineMedia

public enum DJIMediaHTTPError: Error { case badResponse, httpStatus(Int), timeout }
public struct DJIMediaHTTPResource: Sendable {
    public let storage: Int
    public let url: URL
}
public struct DJIMediaHTTPPayload: Sendable {
    public let data: Data
    public let status: Int
    public init(data: Data, status: Int) { self.data = data; self.status = status }
}

/// What the camera said when a connection asked it for one listed file.
public enum DJIMediaRouteAnswer: Equatable, Sendable {
    case served
    case refused(status: Int)
    /// Nothing answered at the address before the host's short deadline.
    case noAnswer
}

/// One source's raw storage routing. UI/library owners never decode handle bits or choose a
/// storage retry. Actual byte IO arrives through the platform's bounded native stream port.
@MainActor public final class DJIMediaHTTPSource {
    private var winners: [String: Int] = [:]
    private let route: @MainActor () -> MediaHTTP.Route
    private var kept: (route: MediaHTTP.Route, answer: DJIMediaRouteAnswer)?
    private var asking: (route: MediaHTTP.Route, task: Task<DJIMediaRouteAnswer?, Never>)?
    /// `route` is where this connection reaches the camera, read for every request: its own access
    /// point, or its address on the network a Wi-Fi or hotspot setup moved it onto.
    public init(route: @escaping @MainActor () -> MediaHTTP.Route = { .cameraSoftAP }) { self.route = route }
    /// The connection ended: storages and the file answer belong to it.
    public func reset() {
        winners.removeAll(); kept = nil
        asking?.task.cancel(); asking = nil
    }
    public func url(storage: Int, path: String) -> URL? {
        MediaHTTP.pathURL(storage: storage, path: path, route: route())
    }
    /// Whether the camera serves its files at this connection's address; nil until it was asked.
    /// Its own access point always does.
    public var answer: DJIMediaRouteAnswer? {
        let route = route()
        if route == .cameraSoftAP { return .served }
        return kept?.route == route ? kept?.answer : nil
    }
    /// Asks the camera for one of `files`, once per connection. `status` is the host's bounded
    /// request (a few seconds, headers only). A server refusal is final. Silence is asked once more after
    /// a second, because one lost answer on a busy network would hold every clip; then it is final. A missing file
    /// is asked for on the other storage, then the next one is. `listed` says the camera finished
    /// listing these files: only then does "missing everywhere" mean it does not serve them (a
    /// saved index can still name clips that are gone). Nil when the connection ended meanwhile.
    public func askWhetherServed(files: [MediaFile], listed: Bool, singleSDStorage: Bool,
        ifCurrent: @escaping @MainActor () -> Bool,
        status: @escaping @MainActor (DJIMediaHTTPResource) async throws -> Int) async -> DJIMediaRouteAnswer? {
        if let answer { return answer }
        let route = route()
        if let asking, asking.route == route { return await asking.task.value }
        guard !files.isEmpty else { return nil }
        let task = Task { @MainActor [weak self] () -> DJIMediaRouteAnswer? in
            guard let self else { return nil }
            var missing: Int?
            for file in files {
                for resource in self.resources(path: file.path,
                    firstStorage: self.resolvedStorage(for: file, singleSDStorage: singleSDStorage)) {
                    var code: Int?
                    do { code = try await status(resource) } catch { code = nil }
                    guard ifCurrent(), !Task.isCancelled else { return nil }
                    if code == nil {
                        try? await Task.sleep(for: .seconds(1))
                        guard ifCurrent(), !Task.isCancelled else { return nil }
                        do { code = try await status(resource) } catch { code = nil }
                        guard ifCurrent(), !Task.isCancelled else { return nil }
                    }
                    guard let code else { return self.keep(.noAnswer, for: route) }
                    // 416: the server refused only the range, not the file.
                    if (200...299).contains(code) || code == 416 {
                        self.winners[file.path] = resource.storage
                        return self.keep(.served, for: route)
                    }
                    guard code == 404 else { return self.keep(.refused(status: code), for: route) }
                    missing = code
                }
            }
            return listed ? self.keep(.refused(status: missing ?? 404), for: route) : .served
        }
        asking = (route, task)
        let answer = await task.value
        if asking?.task == task { asking = nil }
        return answer
    }
    private func keep(_ answer: DJIMediaRouteAnswer, for route: MediaHTTP.Route) -> DJIMediaRouteAnswer {
        kept = (route, answer)
        return answer
    }
    public func resolvedStorage(for file: MediaFile, singleSDStorage: Bool) -> Int {
        MediaHTTP.resolvedStorage(stamped: file.storage,
            handle: file.handle != 0 ? file.handle : file.cmdHandle,
            winner: winners[file.path], singleSdStorage: singleSDStorage)
    }
    public func rememberStorage(_ storage: Int, path: String) { winners[path] = storage }
    public func resources(path: String, firstStorage: Int) -> [DJIMediaHTTPResource] {
        [firstStorage, firstStorage == 0 ? 1 : 0].compactMap { storage in
            url(storage: storage, path: path).map { .init(storage: storage, url: $0) }
        }
    }
    public func transferPlan(file: MediaFile, path: String, singleSDStorage: Bool,
        read: @escaping @MainActor (DJIMediaHTTPResource, UInt64?, any MediaByteSink) async throws -> MediaTransferReceipt)
        -> MediaTransferPlan {
        let resources = resources(path: path, firstStorage: resolvedStorage(for: file, singleSDStorage: singleSDStorage))
        let expected = path == file.path && file.sizeBytes > 0 ? file.sizeBytes : nil
        return .init(expectedByteCount: expected, attempts: resources.map { resource in
            { sink in try await read(resource, expected, sink) }
        }, retry: { error in
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return false }
            if let failure = error as? MediaServiceError, failure == .retired { return false }
            if case DJIMediaHTTPError.httpStatus(let code) = error {
                return code == 404 || (400...499).contains(code) || MediaHTTP.isProxyPath(path)
            }
            return MediaHTTP.isProxyPath(path)
        }, accepted: { [weak self] index, _ in self?.winners[file.path] = resources[index].storage })
    }
    public func read(file: MediaFile, path: String, singleSDStorage: Bool,
        ifCurrent: @escaping @MainActor () -> Bool,
        get: @escaping @MainActor (DJIMediaHTTPResource) async throws -> DJIMediaHTTPPayload) async throws -> Data {
        var lastError: any Error = DJIMediaHTTPError.badResponse
        for resource in resources(path: path, firstStorage: resolvedStorage(for: file, singleSDStorage: singleSDStorage)) {
            try Task.checkCancellation()
            guard ifCurrent() else { throw MediaServiceError.retired }
            do {
                let response = try await get(resource)
                guard ifCurrent(), !Task.isCancelled else { throw MediaServiceError.retired }
                if (200...299).contains(response.status) {
                    winners[file.path] = resource.storage
                    return response.data
                }
                lastError = DJIMediaHTTPError.httpStatus(response.status)
            } catch {
                try Task.checkCancellation()
                guard ifCurrent() else { throw MediaServiceError.retired }
                lastError = error
            }
        }
        throw lastError
    }
}
