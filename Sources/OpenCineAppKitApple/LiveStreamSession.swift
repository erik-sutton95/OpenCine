#if canImport(VideoToolbox) && canImport(Network)
import AVFoundation
import Foundation
import MonitorPresentation
import OpenCineApple
import OpenCineCore
import OpenCineStreaming
import OpenCineStreamingApple

/// The complete decision captured by one confirmation, revalidated after every start wait.
struct StreamIntent: Equatable {
    let service: String
    let revision: UInt64
    let destination: StreamDestination
    let route: StreamConnectionRoute?
    let sourceID: String?
    let source: StreamSourceFormat?
    let choice: StreamQualityChoice
    let publishing: CameraStreamPublishing?
    let network: LiveStreamNetwork?
}

/// The task owns preparation until the run takes over. Only a background interruption keeps
/// the confirmed destination for restart. No other terminal state retains credentials.
@available(macOS 14.0, *)
@MainActor enum LiveStreamSession {
    case idle
    case authorizing(StreamIntent, Task<Void, Never>)
    case preparing(StreamIntent, Task<Void, Never>)
    case publishing(LiveStreamRun, LiveStreamStatusState)
    case stopping(LiveStreamPhase)
    case interrupted(StreamIntent)
    case ended(LiveStreamEnd)

    var phase: LiveStreamPhase {
        switch self {
        case .idle: .idle
        case .authorizing: .authorizing
        case .preparing: .preparing
        case .publishing(_, let status): status.phase
        case .stopping(let previous): previous
        case .interrupted: .ended(.background)
        case .ended(let reason): .ended(reason)
        }
    }

    var preparation: Task<Void, Never>? {
        switch self {
        case .authorizing(_, let task), .preparing(_, let task): task
        default: nil
        }
    }

    var run: LiveStreamRun? {
        guard case .publishing(let run, _) = self else { return nil }
        return run
    }

    var status: LiveStreamStatusState? {
        guard case .publishing(_, let status) = self else { return nil }
        return status
    }

    static func connecting(_ run: LiveStreamRun) -> Self {
        .publishing(run, LiveStreamStatusState(phase: .connecting, elapsedSeconds: 0,
            sentBitrateBps: 0, droppedGroups: 0, health: .offline))
    }
}

/// One input and at most one outgoing publisher. A camera may change receiving attempts
/// without changing this run or the destination. A monitor owns its tap and microphone together.
@available(macOS 14.0, *)
@MainActor final class LiveStreamRun {
    enum Input {
        case monitor(LiveStreamHost, (any LiveStreamAudioCapture)?)
        case camera(CameraRun)
    }

    /// The tap and microphone may outlive detachment. They hold only a weak reference to this
    /// particular output, so a delayed callback cannot retain a publisher or reach its successor.
    private final class Output: Sendable {
        let publisher: any LiveStreamPublishing
        let relay: StatusRelay

        init(_ publisher: any LiveStreamPublishing, relay: StatusRelay) {
            self.publisher = publisher
            self.relay = relay
        }
    }

    let intent: StreamIntent
    let format: StreamOutputFormat
    private let input: Input
    private var output: Output?

    init(intent: StreamIntent, format: StreamOutputFormat, input: Input) {
        self.intent = intent
        self.format = format
        self.input = input
    }

    var camera: CameraRun? {
        guard case .camera(let run) = input else { return nil }
        return run
    }

    var relay: StatusRelay? { output?.relay }

    func resumeCamera() {
        if let output { camera?.feed.publish(to: output.publisher) }
    }

    func start(_ publisher: any LiveStreamPublishing, relay: StatusRelay) {
        let output = Output(publisher, relay: relay)
        self.output = output
        switch input {
        case .monitor(let host, let audio):
            host.attachPicture(MonitorCleanPictureTap { [weak output] in
                output?.publisher.submitVideo($0.pixelBuffer)
            })
            guard self.output === output else { return }
            try? audio?.start { [weak output] in output?.publisher.submitAudio($0) }
            guard self.output === output else { return }
        case .camera:
            resumeCamera()
        }
        publisher.start()
    }

    /// The coordinator takes the run out of circulation before invoking any host callback.
    func close(stopPublisher: Bool) {
        output?.relay.cancel()
        let publisher = output?.publisher
        output = nil
        switch input {
        case .monitor(let host, let audio):
            host.attachPicture(nil)
            audio?.stop()
        case .camera(let camera):
            camera.cancel()
        }
        if stopPublisher { publisher?.stop() }
    }
}
#endif
