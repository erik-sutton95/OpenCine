#if canImport(Network) && canImport(VideoToolbox) && os(macOS)
import AVFoundation
import CoreVideo
import Foundation
import Network
import OpenCineStreaming
@testable import OpenCineStreamingApple
import Testing

/// The relay over a real loopback socket: a recorded publisher (`Fixtures/rtmp-receive/`) is
/// written to the listener, and the relay must say when the camera connected, when its first
/// picture decoded, and when it went away, with pictures and sound in between.
@Suite(.serialized) struct CameraStreamRelayTests {
    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var events: [CameraStreamRelay.Event] = []
        var pictures = 0
        var sound = 0
        let listening = DispatchSemaphore(value: 0)
        let firstPicture = DispatchSemaphore(value: 0)
        let lost = DispatchSemaphore(value: 0)

        func add(_ event: CameraStreamRelay.Event) {
            lock.withLock { events.append(event) }
            switch event {
            case .listening: listening.signal()
            case .firstPicture: firstPicture.signal()
            case .lost: lost.signal()
            default: break
            }
        }
    }

    /// Port 0 lets the system pick a free port, so a busy runner never hands the test a port
    /// that is already taken (#532). A failed listen reports the framework's reason.
    static func listeningPort(_ relay: CameraStreamRelay, _ box: Box) throws -> UInt16 {
        let ready = box.listening.wait(timeout: .now() + 5) == .success
        #expect(ready, "listener not ready: \(relay.listenFailure ?? "no failure reported")")
        let port = try #require(relay.listeningPort)
        #expect(port != 0)
        return port
    }

    /// SIMULATED: a reordered picture only becomes available when the decoder drains.
    private final class BufferedVideo: CameraVideoDecoding {
        let deliver: @Sendable (CVPixelBuffer) -> Void
        let picture: CVPixelBuffer
        init(picture: CVPixelBuffer, deliver: @escaping @Sendable (CVPixelBuffer) -> Void) {
            self.picture = picture
            self.deliver = deliver
        }
        func configure(codec: RTMPReceivedCodec, record: [UInt8]) -> RTMPVideoDecoder.Configuration? { nil }
        func decode(_ frame: RTMPReceivedVideoFrame) {}
        func flush() { deliver(picture) }
        func invalidate() {}
    }

    @Test func drainsTheLastPictureBeforeLossAndRejectsLatePicturesAfterRepublish() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer)
        let picture = try #require(buffer)
        let box = Box()
        var decoders: [BufferedVideo] = []
        let relay = CameraStreamRelay(port: 0, token: .random(), video: { _ in
            box.lock.withLock {
                #expect(box.events.last == .firstPicture)
                box.pictures += 1
            }
        }, audio: { _ in }, events: { box.add($0) }, makeVideo: { deliver in
            let decoder = BufferedVideo(picture: picture, deliver: deliver)
            decoders.append(decoder)
            return decoder
        })
        relay.handle(.session(.publish(type: "live")))
        let first = try #require(decoders.first)
        relay.handle(.session(.unpublished("deleteStream")))
        #expect(box.events == [.connected, .firstPicture, .lost])
        #expect(box.pictures == 1)
        relay.handle(.session(.publish(type: "live")))
        first.deliver(picture)
        #expect(box.pictures == 1)
        relay.handle(.publisherDisconnected(remote: "camera", reason: "closed"))
        #expect(box.events == [.connected, .firstPicture, .lost, .connected, .firstPicture, .lost])
        #expect(box.pictures == 2)
    }

    @Test func orderlyUnpublishAndLaterDisconnectReportOneLoss() {
        let box = Box()
        let relay = CameraStreamRelay(token: .random(), video: { _ in }, audio: { _ in }, events: { box.add($0) })
        relay.handle(.session(.publish(type: "live")))
        relay.handle(.session(.unpublished("FCUnpublish")))
        #expect(box.events == [.connected, .lost])
        relay.handle(.publisherDisconnected(remote: "camera", reason: "closed"))
        #expect(box.events == [.connected, .lost])
        relay.handle(.session(.publish(type: "live")))
        #expect(box.events == [.connected, .lost, .connected])
    }

    @Test func aPortAlreadyInUseReportsListenFailedWithItsReason() throws {
        let first = Box()
        let holder = CameraStreamRelay(
            port: 0, token: StreamReceiverToken.random(), video: { _ in }, audio: { _ in },
            events: { first.add($0) })
        holder.start()
        defer { holder.stop() }
        let port = try Self.listeningPort(holder, first)

        let failed = DispatchSemaphore(value: 0)
        let second = Box()
        let relay = CameraStreamRelay(
            port: port, token: StreamReceiverToken.random(), video: { _ in }, audio: { _ in },
            events: { event in
                second.add(event)
                if event == .listenFailed { failed.signal() }
            })
        relay.start()
        defer { relay.stop() }
        #expect(failed.wait(timeout: .now() + 5) == .success)
        #expect(second.lock.withLock { second.events } == [.listenFailed])
        #expect(relay.listeningPort == nil)
        #expect(relay.listenFailure?.contains("Address already in use") == true)
    }

    @Test(arguments: RTMPReceiveFixtures.names)
    func aPublisherConnectsShowsPicturesAndLeaves(name: String) throws {
        let box = Box()
        let relay = CameraStreamRelay(
            port: 0, token: StreamReceiverToken(value: RTMPReceiveFixtures.key),
            video: { _ in box.lock.withLock { box.pictures += 1 } },
            audio: { _ in box.lock.withLock { box.sound += 1 } },
            events: { box.add($0) })
        relay.start()
        defer { relay.stop() }
        let port = try Self.listeningPort(relay, box)

        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: DispatchQueue(label: "camera-stream-relay-test"))
        connection.send(content: Data(try RTMPReceiveFixtures.bytes(name)), completion: .idempotent)
        #expect(box.firstPicture.wait(timeout: .now() + 10) == .success)
        connection.cancel()
        #expect(box.lost.wait(timeout: .now() + 10) == .success)

        box.lock.lock()
        defer { box.lock.unlock() }
        #expect(box.events == [.listening, .connected, .firstPicture, .lost])
        #expect(box.pictures > 0)
        #expect(box.sound > 0)
    }

    @Test func aPublisherWithTheWrongKeyIsNeverConnected() throws {
        let box = Box()
        let relay = CameraStreamRelay(
            port: 0, token: StreamReceiverToken.random(), video: { _ in }, audio: { _ in },
            events: { box.add($0) })
        relay.start()
        defer { relay.stop() }
        let port = try Self.listeningPort(relay, box)
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let closed = DispatchSemaphore(value: 0)
        let queue = DispatchQueue(label: "camera-stream-relay-test")
        connection.start(queue: queue)
        connection.send(content: Data(try RTMPReceiveFixtures.bytes("h264-aac")), completion: .idempotent)
        // The relay drops the publisher: reading ends, and nothing but listening is ever reported.
        @Sendable func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { _, _, complete, error in
                if complete || error != nil { closed.signal() } else { read() }
            }
        }
        read()
        #expect(closed.wait(timeout: .now() + 10) == .success)
        connection.cancel()
        box.lock.lock()
        defer { box.lock.unlock() }
        #expect(box.events == [.listening])
        #expect(box.pictures == 0)
    }
}
#endif
