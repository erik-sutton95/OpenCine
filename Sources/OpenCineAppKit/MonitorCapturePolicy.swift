import Foundation

/// The common capture control's press, hold, look and spoken state, as values. `MonitorCaptureButton`
/// (SwiftUI) and its Compose twin draw it; keeping it portable lets every host test it.
///
/// `enabled` is the surface admission (unlocked, uncovered, not read-only). `busy` is the source
/// settling another command and `pending` a record request in flight: both make the control inert
/// for that window without the locked look.
public struct MonitorCapturePolicy: Equatable, Sendable {
    public enum Action: Equatable, Sendable { case press, openMode }

    public let enabled: Bool
    public let busy: Bool
    public let pending: Bool
    public let photo: Bool
    /// A record editor exists: the recording state is known and this monitor may write it.
    public let canRecord: Bool
    public let recording: Bool?
    /// The source offers a shooting-mode sheet on a hold.
    public let offersMode: Bool
    /// The camera's last reported reason a start would fail (a `RecordBlock` notice), or nil. It
    /// dims a start and is spoken, but never blocks the press: the reading can be stale.
    public let blockedReason: String?

    public init(
        enabled: Bool, busy: Bool = false, pending: Bool, photo: Bool, canRecord: Bool,
        recording: Bool?, offersMode: Bool, blockedReason: String? = nil
    ) {
        self.enabled = enabled
        self.busy = busy
        self.pending = pending
        self.photo = photo
        self.canRecord = canRecord
        self.recording = recording
        self.offersMode = offersMode
        self.blockedReason = blockedReason
    }

    private var lit: Bool { enabled && !busy }
    /// A start the camera says it would refuse now.
    private var blocked: Bool { !photo && recording == false && blockedReason != nil }

    /// A tap records, stops or releases the still.
    public var pressAdmitted: Bool { lit && !pending && (photo || canRecord) }
    /// A hold opens the shooting-mode sheet, also before the camera reports whether it records.
    public var modeAdmitted: Bool { offersMode && lit && !pending }
    /// Either gesture can act, so the control takes touches.
    public var interactive: Bool { pressAdmitted || modeAdmitted }

    public var tapAction: Action? { pressAdmitted ? .press : nil }
    /// A source without a mode sheet records on a hold too: a press of any length is a press.
    public var holdAction: Action? {
        offersMode ? (modeAdmitted ? .openMode : nil) : tapAction
    }

    /// Only the locked (unadmitted) control dims to 40 %; a blocked start shows 50 % and a busy
    /// stop the softer 72 %.
    public var opacity: Double {
        guard enabled else { return 0.4 }
        if blocked { return 0.5 }
        return recording == true && (busy || pending) ? 0.72 : 1
    }

    public var accessibilityLabel: String {
        if photo { return localized("Take photo") }
        if recording == true { return pending ? localized("Stopping recording") : localized("Stop recording") }
        return recording == nil ? localized("Recording state unknown") : localized("Start recording")
    }

    /// What a hold does, for the screen reader; nil where a hold is a press.
    public var holdAccessibilityLabel: String? { offersMode ? localized("Shooting mode") : nil }

    /// Spoken beside the action, like the pre-shared Android record disc.
    public var stateDescription: String? {
        guard !photo, let recording else { return nil }
        if recording { return localized("Recording") }
        return blockedReason.map { localized("Standby. \($0)") } ?? localized("Standby")
    }
}
