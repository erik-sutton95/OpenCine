#if canImport(Network) && canImport(VideoToolbox)
import AVFoundation
import CoreVideo
import Foundation
import OpenCineStreaming

protocol CameraVideoDecoding: AnyObject {
    @discardableResult func configure(codec: RTMPReceivedCodec, record: [UInt8]) -> RTMPVideoDecoder.Configuration?
    func decode(_ frame: RTMPReceivedVideoFrame)
    func flush()
    func invalidate()
}

extension RTMPVideoDecoder: CameraVideoDecoding {}

/// One camera's own publish into this device: the local RTMP listener, the video decoder and the
/// AAC decoder, reduced to what the live stream needs. Pictures and sound arrive on the
/// receiver's queue or VideoToolbox's thread. The first-picture event accompanies its picture.
public final class CameraStreamRelay: @unchecked Sendable {
    public enum Event: Sendable, Equatable {
        case listening
        /// The port could not be opened (another app holds it, or the network refused).
        case listenFailed
        /// The camera began publishing under the expected key.
        case connected
        /// The first decoded picture of this publish.
        case firstPicture
        /// The camera's publish ended or its connection dropped.
        case lost
    }

    private let receiver: RTMPLocalReceiver
    private let onVideo: @Sendable (CVPixelBuffer) -> Void
    private let onAudio: @Sendable (AVAudioPCMBuffer) -> Void
    private let events: @Sendable (Event) -> Void
    typealias MakeVideo = (@escaping @Sendable (CVPixelBuffer) -> Void) -> any CameraVideoDecoding
    private let makeVideo: MakeVideo

    // Only the receiver queue owns the publication. Its decoder callbacks can outlive it.
    private struct Publication {
        let pictures: PictureAdmission
        let video: any CameraVideoDecoding
        let audio: RTMPAudioDecoder
    }
    private var publication: Publication?

    private final class PictureAdmission: @unchecked Sendable {
        private enum State { case awaitingPicture, streaming, retired }
        private let lock = NSLock()
        private var state = State.awaitingPicture

        enum Decision { case first, next, drop }

        func admit() -> Decision {
            lock.withLock {
                switch state {
                case .awaitingPicture:
                    state = .streaming
                    return .first
                case .streaming: return .next
                case .retired: return .drop
                }
            }
        }

        func retire() { lock.withLock { state = .retired } }
    }

    private let lock = NSLock()
    private var boundPort: UInt16?
    private var failure: String?

    /// The port the listener is bound to once `.listening` is reported, otherwise nil. With
    /// `port: 0` the system picks a free port, and this is how a caller learns which.
    public var listeningPort: UInt16? { lock.withLock { boundPort } }
    /// The Network framework's reason for the last `.listenFailed` (for example "Address already
    /// in use"), for diagnostics. Nil once the listener is ready.
    public var listenFailure: String? { lock.withLock { failure } }

    /// `port` 0 asks the system for any free port; read it from `listeningPort` once listening.
    public convenience init(
        port: UInt16 = 1935, token: StreamReceiverToken, video: @escaping @Sendable (CVPixelBuffer) -> Void,
        audio: @escaping @Sendable (AVAudioPCMBuffer) -> Void, events: @escaping @Sendable (Event) -> Void
    ) {
        self.init(port: port, token: token, video: video, audio: audio, events: events) { deliver in
            RTMPVideoDecoder(onPicture: { deliver($0.pixelBuffer) }, onError: { _ in })
        }
    }

    init(port: UInt16, token: StreamReceiverToken, video: @escaping @Sendable (CVPixelBuffer) -> Void,
        audio: @escaping @Sendable (AVAudioPCMBuffer) -> Void, events: @escaping @Sendable (Event) -> Void,
        makeVideo: @escaping MakeVideo
    ) {
        self.makeVideo = makeVideo
        final class Owner: @unchecked Sendable { weak var relay: CameraStreamRelay? }
        let owner = Owner()
        self.onVideo = video
        self.onAudio = audio
        self.events = events
        self.receiver = RTMPLocalReceiver(port: port, token: token) { event in
            owner.relay?.handle(event)
        }
        owner.relay = self
    }

    public func start() { receiver.start() }

    public func stop() {
        receiver.stop()
        receiver.queue.async { [self] in retire(notify: false) }
    }

    private func retire(notify: Bool) {
        guard let current = publication else { return }
        publication = nil
        // A remote end drains the reorder buffer while this publication still admits pictures.
        // Operator stop discards the tail. Neither path admits callbacks after invalidation.
        if notify { current.video.flush() }
        current.pictures.retire()
        current.video.invalidate()
        if notify { events(.lost) }
    }

    private func beginPublication() {
        retire(notify: true)
        let pictures = PictureAdmission()
        let video = makeVideo { [weak self] buffer in
            guard let self else { return }
            switch pictures.admit() {
            case .first: events(.firstPicture)
            case .next: break
            case .drop: return
            }
            onVideo(buffer)
        }
        publication = Publication(pictures: pictures, video: video, audio: RTMPAudioDecoder(onBuffer: onAudio))
        events(.connected)
    }

    func handle(_ event: RTMPLocalReceiver.Event) {
        switch event {
        case .listening(let port):
            lock.withLock {
                boundPort = port
                failure = nil
            }
            events(.listening)
        case .listenFailed(let reason):
            lock.withLock {
                boundPort = nil
                failure = reason
            }
            events(.listenFailed)
        case .publisherConnected: break
        case .publisherDisconnected, .session(.unpublished):
            retire(notify: true)
        case .session(let session):
            switch session {
            case .publish: beginPublication()
            case .videoConfig(let codec, let record, _): publication?.video.configure(codec: codec, record: record)
            case .videoFrame(let frame): publication?.video.decode(frame)
            case .audioConfig(let config): publication?.audio.configure(audioSpecificConfig: config)
            case .audioFrame(_, let bytes): publication?.audio.decode(bytes)
            default: break
            }
        }
    }
}
#endif
