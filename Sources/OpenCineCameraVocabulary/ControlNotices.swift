import Foundation

/// Why the camera refused a control change, or did not keep it, in the words the operator reads.
/// One set of notices for every app and platform: Kotlin `ControlRefusal` reads the same rows of
/// `Fixtures/control-notices.tsv`. An integration maps its protocol answers onto these cases, so
/// "the camera was busy" never reads as "the setting is locked".
public enum ControlRefusal: String, CaseIterable, Hashable, Sendable {
    /// The camera was busy (autofocus, a capture or a card write). Trying again can work.
    case cameraBusy
    /// The camera's current mode or state does not allow the change.
    case notAllowedNow
    /// The body's own control lock holds this setting, as its readback says.
    case controlLocked
    /// The camera does not accept the requested value.
    case valueNotAccepted
    /// The camera does not support this setting.
    case notSupported
    /// The camera answered, but its readback kept the old value.
    case notApplied
    /// A dial on the body owns this value until the camera hands control to the app.
    case setOnCameraDial
    /// A refusal the camera gave no reason for.
    case refused

    /// The sentence after the setting name, also the message of a platform error.
    public var detail: String {
        switch self {
        case .cameraBusy: "Camera busy. Try again in a moment."
        case .notAllowedNow: "Not allowed in the camera's current mode."
        case .controlLocked: "Locked on the camera (Control lock)."
        case .valueNotAccepted: "The camera does not accept that value."
        case .notSupported: "Not supported by this camera."
        case .notApplied: "The camera did not apply the change."
        case .setOnCameraDial: "Set on the camera dial."
        case .refused: "The camera refused the change."
        }
    }

    /// The one-line notice for a change to `setting`, for example "ISO: Camera busy. Try again
    /// in a moment."
    public func notice(setting: String) -> String { "\(setting): \(detail)" }

    /// True when the same request can succeed unchanged once the camera is free; every other
    /// refusal needs the operator or the camera to change something first.
    public var isTransient: Bool { self == .cameraBusy }
}

/// Why a control tile is greyed. The tile shows it as a visible one-line notice when tapped,
/// not only as spoken accessibility text (Kotlin `ControlUnavailability`, same fixture rows).
public enum ControlUnavailability: String, CaseIterable, Hashable, Sendable {
    /// The camera has not reported this setting.
    case notReported
    /// The camera sets this value itself in its current mode (an automatic program or Auto ISO).
    case cameraControlled
    /// The setting can be read but not changed in the camera's current mode.
    case readOnlyInMode
    /// A dial on the body owns this value.
    case setOnCameraDial
    /// The camera does not allow this change while it records.
    case lockedWhileRecording
    /// The camera takes the change but it does nothing in the current mode (exposure
    /// compensation in M with manual ISO).
    case noEffectInMode

    public var detail: String {
        switch self {
        case .notReported: "Not reported by the camera."
        case .cameraControlled: "Controlled by the camera in this mode."
        case .readOnlyInMode: "Read-only in the camera's current mode."
        case .setOnCameraDial: "Set on the camera dial."
        case .lockedWhileRecording: "Locked while recording."
        case .noEffectInMode: "No effect in the camera's current mode."
        }
    }

    /// The one-line notice for `setting`, for example "Mode: Set on the camera dial."
    public func notice(setting: String) -> String { "\(setting): \(detail)" }
}
