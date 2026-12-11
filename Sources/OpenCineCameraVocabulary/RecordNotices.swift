/// Why a camera will not start recording, in the words every app shows. A protocol decodes its
/// own reasons into these cases (Nikon: `NikonRecordProhibition`); the cases are listed most
/// actionable first, so the first of several is the one a notice names.
///
/// Kotlin twin: `RecordBlock` (camera-vocabulary). Both read `Fixtures/record-notices.tsv`.
public enum RecordBlock: String, CaseIterable, Sendable {
    case noCard
    case cardError
    case cardUnformatted
    case cardWriteProtected
    case cardFull
    /// The chosen codec needs a faster card or a different card format.
    case codecNeedsFasterCard
    case photoMode
    case liveViewZoomed
    /// The camera is not taking remote control of recording now.
    case remoteNotAllowed
    /// External-recorder sync waits with no card in the camera.
    case waitingForRecorder
    /// Log output over HDMI blocks card recording from a remote host.
    case logOutputOn
    /// 10-bit HDMI output at a heavy frame size blocks card recording.
    case hdmiOverload
    case sequenceError
    case lensError
    /// Clips or images from the last take are still being written.
    case stillWriting
    case alreadyRecording
    case cameraBusy
    case liveViewOff
    case notAllowedNow
    /// The camera refused and gave no reason.
    case refused

    /// The sentence after "Not recording: ".
    public var detail: String {
        switch self {
        case .noCard: "No card in the camera."
        case .cardError: "Card error. Check the card."
        case .cardUnformatted: "Format the card in the camera."
        case .cardWriteProtected: "The card is write-protected."
        case .cardFull: "The card is full."
        case .codecNeedsFasterCard: "This codec needs a CFexpress or exFAT card."
        case .photoMode: "Switch the camera to video."
        case .liveViewZoomed: "Exit zoom on the camera."
        case .remoteNotAllowed: "The camera does not allow remote recording now."
        case .waitingForRecorder: "Waiting for the external recorder, and no card."
        case .logOutputOn: "Turn off N-Log HDMI output on the camera."
        case .hdmiOverload: "10-bit HDMI output at this frame size blocks card recording."
        case .sequenceError: "The camera reported a sequence error."
        case .lensError: "Lens error. Check the lens."
        case .stillWriting: "Still writing to the card."
        case .alreadyRecording: "The camera is already recording."
        case .cameraBusy: "Camera busy. Try again in a moment."
        case .liveViewOff: "Live view is off."
        case .notAllowedNow: "Not allowed in the camera's current mode."
        case .refused: "The camera refused it."
        }
    }

    public static let noticePrefix = "Not recording: "

    /// The red notice for a start this reason blocked.
    public var notice: String { Self.noticePrefix + detail }

    /// False for a short-lived state (the last take still writing, a busy camera, a take already
    /// running): it dims the record control but is not announced when it appears.
    public var isAnnounced: Bool {
        switch self {
        case .stillWriting, .alreadyRecording, .cameraBusy: false
        default: true
        }
    }

    /// The reason a notice names among several: the most actionable one.
    public static func primary(_ blocks: some Collection<RecordBlock>) -> RecordBlock? {
        allCases.first(where: blocks.contains)
    }
}

/// Why a running take stopped without the operator asking. Kotlin twin: `RecordInterruption`.
public enum RecordInterruption: String, CaseIterable, Sendable {
    /// The card could not keep up with the recording's data rate.
    case cardTooSlow
    case cameraError

    public var detail: String {
        switch self {
        case .cardTooSlow: "The card is too slow."
        case .cameraError: "The camera reported an error."
        }
    }

    public static let noticePrefix = "Recording stopped: "

    /// The red notice for the interrupted take.
    public var notice: String { Self.noticePrefix + detail }
}

/// How loud a monitor notice is, so the operator can tell "ISO refused" from "not rolling"
/// without reading it. Derived from the shared sentences, so a notice built from them carries
/// its colour through any note channel. Kotlin twin: `NoticeSeverity`.
public enum NoticeSeverity: String, CaseIterable, Sendable {
    /// A confirmation or hint.
    case neutral
    /// A refused or unavailable setting (yellow).
    case warning
    /// A record start that failed or a take that stopped (red).
    case failure

    public init(notice: String) {
        if notice.hasPrefix(RecordBlock.noticePrefix)
            || notice.hasPrefix(RecordInterruption.noticePrefix)
        {
            self = .failure
        } else if Self.warningDetails.contains(where: { notice.hasSuffix(": " + $0) }) {
            self = .warning
        } else {
            self = .neutral
        }
    }

    private static let warningDetails: [String] =
        ControlRefusal.allCases.map(\.detail) + ControlUnavailability.allCases.map(\.detail)
}
