#if canImport(Network) && canImport(VideoToolbox)
import AVFoundation
import CoreVideo
import Foundation
import OpenCineStreaming

/// One camera's own publish into this device: the local RTMP listener, the video decoder and the
/// AAC decoder, reduced to what the live stream needs. Pictures and sound arrive on the
/// receiver's queue or VideoToolbox's thread; events arrive on the receiver's queue.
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
    // Each publication owns fresh decoders. Only the receiver queue admits decoded pictures.
    private var video: RTMPVideoDecoder?
    private var audio: RTMPAudioDecoder?
    private var generation: UUID?
    private var pictureSeen = false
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
    public init(
        port: UInt16 = 1935, token: StreamReceiverToken, video: @escaping @Sendable (CVPixelBuffer) -> Void,
        audio: @escaping @Sendable (AVAudioPCMBuffer) -> Void, events: @escaping @Sendable (Event) -> Void
    ) {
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
        let active = lock.withLock { generation != nil }
        guard active else { return }
        if notify {
            video?.flush()
        }
        lock.withLock {
            generation = nil
            pictureSeen = false
        }
        video?.invalidate()
        video = nil
        audio = nil
        if notify { events(.lost) }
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
            case .publish:
                retire(notify: true)
                let id = UUID()
                lock.withLock {
                    generation = id
                    pictureSeen = false
                }
                video = RTMPVideoDecoder(onPicture: { [weak self] picture in
                    guard let self else { return }
                    let admitted: (ok: Bool, first: Bool) = lock.withLock {
                        guard generation == id else { return (false, false) }
                        let first = !pictureSeen
                        pictureSeen = true
                        return (true, first)
                    }
                    guard admitted.ok else { return }
                    if admitted.first { events(.firstPicture) }
                    onVideo(picture.pixelBuffer)
                }, onError: { _ in })
                audio = RTMPAudioDecoder(onBuffer: onAudio)
                events(.connected)
            case .videoConfig(let codec, let record, _): video?.configure(codec: codec, record: record)
            case .videoFrame(let frame): video?.decode(frame)
            case .audioConfig(let config): audio?.configure(audioSpecificConfig: config)
            case .audioFrame(_, let bytes): audio?.decode(bytes)
            default: break
            }
        }
    }
}
#endif
