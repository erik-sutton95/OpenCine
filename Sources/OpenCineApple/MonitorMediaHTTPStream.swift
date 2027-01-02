#if os(macOS) || os(iOS)
import Foundation
import OpenCineMedia

public enum MonitorMediaHTTPError: Error, Equatable, Sendable {
    case status(Int), empty, backpressureLimit
}

/// Bounded native movie copying. The source supplies URL and optional known size; staging and
/// commit belong to the caller's owned sink. Each request owns its delegate/session and retires
/// them on completion/cancellation. A whole-file response must agree with the catalog.
/// Only an explicit HTTP body length can end the read before EOF.
public final class MonitorMediaHTTPStream: @unchecked Sendable {
    // Immutable private configuration copy; individual request delegates own all mutable state.
    private let configuration: URLSessionConfiguration
    private let queuedByteLimit: Int
    public init(configuration: URLSessionConfiguration, queuedByteLimit: Int = 4 * 1024 * 1024) {
        precondition(queuedByteLimit > 0)
        self.configuration = configuration.copy() as! URLSessionConfiguration
        self.queuedByteLimit = queuedByteLimit
    }
    public func transfer(from url: URL, expectedByteCount: UInt64? = nil,
        into sink: any MediaByteSink) async throws -> MediaTransferReceipt {
        let request = MediaHTTPRead(configuration: configuration, queuedByteLimit: queuedByteLimit,
            catalogSize: expectedByteCount)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            request.start(url: url)
            defer { request.cancel() }
            var written: UInt64 = 0
            var lengthObserved = false
            for try await chunk in request.stream {
                try Task.checkCancellation()
                if !lengthObserved, let progress = sink as? any MediaTransferProgressSink {
                    try await progress.expectedByteCount(request.expected)
                    lengthObserved = true
                }
                let count = UInt64(chunk.count)
                if let expected = request.expected, written > expected || count > expected - written {
                    throw URLError(.badServerResponse)
                }
                try await sink.write(chunk)
                written += count
                if written == request.bodyLength { break }
                request.consumed(chunk.count)
            }
            try Task.checkCancellation()
            guard written > 0 else { throw MonitorMediaHTTPError.empty }
            let receipt = MediaTransferReceipt(byteCount: written, expectedByteCount: request.expected)
            guard receipt.confirms(written, catalogSize: expectedByteCount) else {
                throw URLError(.badServerResponse)
            }
            return receipt
        } onCancel: { request.cancel() }
    }
}

/// URLSession delegate callbacks and cancellation may arrive on different queues. The lock owns
/// their byte accounting and session lifetime; only the async consumer calls its external sink.
private final class MediaHTTPRead: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let stream: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let configuration: URLSessionConfiguration
    private let queuedByteLimit: Int
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var closed = false
    private var networkFinished = false
    private var suspended = false
    private var queuedBytes = 0
    private let catalogSize: UInt64?
    private var responseLength: UInt64?
    private var completeSize: UInt64?

    init(configuration: URLSessionConfiguration, queuedByteLimit: Int, catalogSize: UInt64?) {
        self.catalogSize = catalogSize.flatMap { $0 > 0 ? $0 : nil }
        let pair = AsyncThrowingStream<Data, Error>.makeStream()
        stream = pair.stream; continuation = pair.continuation
        self.configuration = configuration.copy() as! URLSessionConfiguration
        self.queuedByteLimit = queuedByteLimit
        super.init()
    }
    var expected: UInt64? { lock.lock(); defer { lock.unlock() }; return completeSize }
    var bodyLength: UInt64? { lock.lock(); defer { lock.unlock() }; return responseLength }
    func start(url: URL) {
        var request = URLRequest(url: url)
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.timeoutInterval = 30
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        let task = session.dataTask(with: request)
        lock.lock()
        let cancelled = closed
        if !cancelled {
            self.session = session; self.task = task
        }
        lock.unlock()
        if cancelled { session.invalidateAndCancel() } else { task.resume() }
    }
    func cancel() { finish(throwing: CancellationError()) }
    private func finish(throwing error: (any Error)?) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        let session = session; self.session = nil; task = nil
        lock.unlock()
        continuation.finish(throwing: error)
        session?.invalidateAndCancel()
    }
    func consumed(_ count: Int) {
        lock.lock()
        queuedBytes = max(0, queuedBytes - count)
        let resume = !closed && !networkFinished && suspended && queuedBytes == 0
        if resume { suspended = false }
        let task = resume ? task : nil
        lock.unlock()
        task?.resume()
    }
    /// A few cameras return 206 even for a GET without Range. Only one contiguous
    /// range covering byte zero through the known last byte represents the file.
    private static func fullRangeSize(_ value: String) throws -> UInt64 {
        let parts = value.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].lowercased() == "bytes" else { throw URLError(.badServerResponse) }
        let range = parts[1].split(separator: "/", omittingEmptySubsequences: false)
        guard range.count == 2 else { throw URLError(.badServerResponse) }
        let bounds = range[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2,
            decimal(bounds[0]) == 0, let end = decimal(bounds[1]),
            let total = decimal(range[1]), total > 0, end == total - 1
        else { throw URLError(.badServerResponse) }
        return total
    }

    private static func decimal(_ value: Substring) -> UInt64? {
        guard value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return UInt64(value)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let range = http.value(forHTTPHeaderField: "Content-Range")
            let total: UInt64?
            switch http.statusCode {
            case 200 where range == nil: total = nil
            case 206:
                guard let range else { throw URLError(.badServerResponse) }
                total = try Self.fullRangeSize(range)
            default: throw MonitorMediaHTTPError.status(http.statusCode)
            }
            let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
            guard encoding == nil || encoding == "identity",
                http.mimeType?.lowercased() != "multipart/byteranges" else { throw URLError(.badServerResponse) }
            var body: UInt64?
            if let header = http.value(forHTTPHeaderField: "Content-Length") {
                guard let length = Self.decimal(header[...]) else { throw URLError(.badServerResponse) }
                guard length > 0 else { throw MonitorMediaHTTPError.empty }
                body = length
            }
            let size = catalogSize ?? total ?? body
            guard (total == nil || total == size), (body == nil || body == size) else {
                throw URLError(.badServerResponse)
            }
            lock.lock()
            let active = !closed
            completeSize = size
            responseLength = body
            lock.unlock()
            completionHandler(active ? .allow : .cancel)
        } catch {
            finish(throwing: error)
            completionHandler(.cancel)
        }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        let exceeded = data.count > queuedByteLimit - queuedBytes
        if !exceeded { queuedBytes += data.count }
        let pause = !suspended
        suspended = true
        lock.unlock()
        if exceeded { finish(throwing: MonitorMediaHTTPError.backpressureLimit); return }
        if pause { dataTask.suspend() }
        continuation.yield(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.lock()
        let active = !closed; networkFinished = true
        lock.unlock()
        guard active else { return }
        continuation.finish(throwing: error)
    }
}
#endif
