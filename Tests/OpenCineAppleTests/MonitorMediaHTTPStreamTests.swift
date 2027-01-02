#if os(macOS) || os(iOS)
import Foundation
import OpenCineApple
import OpenCineMedia
import Testing

// SIMULATED HTTP server: each request owns an explicit fixture keyed by its unique URL. Tests
// drive response/data/EOF callbacks without sockets, clocks or process-wide product state.
private final class HTTPEvent: @unchecked Sendable {
    private let lock = NSLock()
    private var signalled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func signal() {
        lock.lock(); signalled = true; let pending = waiters; waiters.removeAll(); lock.unlock()
        for waiter in pending { waiter.resume() }
    }
    func wait() async {
        await withCheckedContinuation { waiter in
            lock.lock()
            if signalled { lock.unlock(); waiter.resume() }
            else { waiters.append(waiter); lock.unlock() }
        }
    }
}
private final class HTTPFixtures: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL: HTTPFixture] = [:]
    func insert(_ fixture: HTTPFixture) { lock.lock(); values[fixture.url] = fixture; lock.unlock() }
    func remove(_ url: URL) { lock.lock(); values[url] = nil; lock.unlock() }
    func value(_ url: URL) -> HTTPFixture? { lock.lock(); defer { lock.unlock() }; return values[url] }
}
private final class HTTPFixture: Sendable {
    let url = URL(string: "https://opencine-http.invalid/" + UUID().uuidString)!
    let status: Int, length: Int?, range: String?, bytes: Data, eof: Bool, cancelled: Bool
    let started = HTTPEvent(), stopped = HTTPEvent()
    init(status: Int = 200, length: Int? = nil, range: String? = nil,
        bytes: Data = Data(), eof: Bool = false, cancelled: Bool = false) {
        self.range = range; self.cancelled = cancelled
        self.status = status; self.length = length; self.bytes = bytes; self.eof = eof
        SimulatedHTTPProtocol.fixtures.insert(self)
    }
    func dispose() { SimulatedHTTPProtocol.fixtures.remove(url) }
    func stream(limit: Int = 4 * 1024 * 1024) -> MonitorMediaHTTPStream {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SimulatedHTTPProtocol.self]
        return MonitorMediaHTTPStream(configuration: configuration, queuedByteLimit: limit)
    }
}
private final class SimulatedHTTPProtocol: URLProtocol, @unchecked Sendable {
    static let fixtures = HTTPFixtures()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "opencine-http.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let fixture = Self.fixtures.value(url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable)); return
        }
        fixture.started.signal()
        var headers = ["Content-Type": "application/octet-stream"]
        if let length = fixture.length { headers["Content-Length"] = String(length) }
        headers["Content-Range"] = fixture.range
        let response = HTTPURLResponse(url: url, statusCode: fixture.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !fixture.bytes.isEmpty { client?.urlProtocol(self, didLoad: fixture.bytes) }
        if fixture.cancelled { client?.urlProtocol(self, didFailWithError: URLError(.cancelled)) }
        if fixture.eof { client?.urlProtocolDidFinishLoading(self) }
    }
    override func stopLoading() {
        if let url = request.url { Self.fixtures.value(url)?.stopped.signal() }
    }
}
private actor HTTPSink: MediaByteSink {
    var bytes = Data()
    func write(_ chunk: Data) { bytes.append(chunk) }
}

@Suite(.timeLimit(.minutes(1))) struct MonitorMediaHTTPStreamTests {
    @Test func matchingLengthClosesWithoutEOF() async throws {
        let fixture = HTTPFixture(length: 2, bytes: Data([1, 2])); defer { fixture.dispose() }
        let sink = HTTPSink()
        let receipt = try await fixture.stream().transfer(from: fixture.url, expectedByteCount: 2, into: sink)
        #expect(receipt == .init(byteCount: 2, expectedByteCount: 2))
        #expect(await sink.bytes == Data([1, 2]))
        await fixture.stopped.wait()
    }
    @Test func sourceSizeIsCheckedWhenHeaderUnknown() async throws {
        let fixture = HTTPFixture(bytes: Data([3, 4]), eof: true); defer { fixture.dispose() }
        let sink = HTTPSink()
        #expect(try await fixture.stream().transfer(from: fixture.url, expectedByteCount: 2, into: sink)
            == .init(byteCount: 2, expectedByteCount: 2))
    }
    @Test func unknownSizeRequiresCleanEOF() async throws {
        let fixture = HTTPFixture(bytes: Data([5, 6]), eof: true); defer { fixture.dispose() }
        #expect(try await fixture.stream().transfer(from: fixture.url, into: HTTPSink())
            == .init(byteCount: 2, expectedByteCount: nil))
        let cancelled = HTTPFixture(bytes: Data([5, 6]), cancelled: true); defer { cancelled.dispose() }
        await #expect(throws: (any Error).self) {
            try await cancelled.stream().transfer(from: cancelled.url, into: HTTPSink())
        }
    }
    @Test func aWholeFileCannotBeAssembledFromAnUnprovenRange() async throws {
        for range: String? in [nil, "bytes 100-999/1000", "bytes 0-899/1000", "bytes 0-899/*",
            "bytes 0-899/899", "bytes 0-999/1000", "bytes 0-18446744073709551615/0",
            "items 0-899/900", "bytes 0-899/900, 0-899/900"] {
            let fixture = HTTPFixture(status: 206, length: 900, range: range,
                bytes: Data(repeating: 1, count: 900), eof: true)
            defer { fixture.dispose() }
            let sink = HTTPSink()
            await #expect(throws: (any Error).self) {
                try await fixture.stream().transfer(from: fixture.url, into: sink)
            }
            #expect(await sink.bytes.isEmpty)
        }
        let full = HTTPFixture(status: 206, length: 2, range: "bytes 0-1/2", bytes: Data([1, 2]), eof: true)
        defer { full.dispose() }
        #expect(try await full.stream().transfer(from: full.url, into: HTTPSink())
            == .init(byteCount: 2, expectedByteCount: 2))
    }
    @Test func bodyHeadersAndCatalogMustAgree() async {
        for fixture in [
            HTTPFixture(length: 2, bytes: Data([1, 2]), eof: true),
            HTTPFixture(length: 3, bytes: Data([1, 2]), eof: true),
            HTTPFixture(bytes: Data([1, 2]), eof: true),
            HTTPFixture(length: 3, bytes: Data([1, 2, 3, 4]), eof: true),
            HTTPFixture(range: "bytes 1-3/4", bytes: Data([1, 2, 3]), eof: true),
            HTTPFixture(status: 206, range: "bytes 0-1/2", bytes: Data([1, 2]), eof: true),
            HTTPFixture(status: 206, range: "bytes 0-2/3", bytes: Data([1, 2]), eof: true),
            HTTPFixture(status: 202, length: 3, bytes: Data([1, 2, 3]), eof: true),
        ] {
            defer { fixture.dispose() }
            await #expect(throws: (any Error).self) {
                try await fixture.stream().transfer(from: fixture.url, expectedByteCount: 3, into: HTTPSink())
            }
        }
    }
    @Test func emptyEOFIsRefused() async {
        let fixture = HTTPFixture(eof: true); defer { fixture.dispose() }
        await #expect(throws: MonitorMediaHTTPError.empty) {
            try await fixture.stream().transfer(from: fixture.url, into: HTTPSink())
        }
    }
    @Test func cancellationRetiresPendingReadAndItsNativeRequest() async {
        let fixture = HTTPFixture(); defer { fixture.dispose() }
        let sink = HTTPSink(), stream = fixture.stream()
        let task = Task { try await stream.transfer(from: fixture.url, into: sink) }
        await fixture.started.wait(); task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        await fixture.stopped.wait()
        #expect(await sink.bytes.isEmpty)
    }
    @Test func refusedStatusAndOversizedChunkCannotPublishBytes() async {
        let refused = HTTPFixture(status: 403); defer { refused.dispose() }
        let sink = HTTPSink()
        await #expect(throws: MonitorMediaHTTPError.status(403)) {
            try await refused.stream().transfer(from: refused.url, into: sink)
        }
        let oversized = HTTPFixture(bytes: Data([1, 2, 3])); defer { oversized.dispose() }
        await #expect(throws: MonitorMediaHTTPError.backpressureLimit) {
            try await oversized.stream(limit: 2).transfer(from: oversized.url, into: sink)
        }
        #expect(await sink.bytes.isEmpty)
    }
}
#endif
