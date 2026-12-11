import Foundation

/// What the live Reference tool says to the operator and to assistive technologies: its tray
/// chip, its inspector, the replacement confirmation, the failure notice and the split divider.
///
/// SwiftUI reads it here; Compose keeps the twin `MonitorReferenceCopy` in `Android/monitor-ui`.
/// `Fixtures/reference-copy.tsv` lists every string and both platforms' tests read it
/// (`MonitorReferenceCopyVectorTests`, `MonitorReferenceCopyVectorTest`). The paused-clip action
/// in Playback speaks through `MonitorPlaybackCopy`.
public enum MonitorReferenceCopy {
    // Tray chip and inspector.
    public static let title = "Reference"
    public static let chipLabel = "REF"
    public static let savedReference = "Saved reference"
    public static let noReference = "No reference saved"
    public static let noReferenceHint = "Save a live frame or use a paused clip frame from Playback."
    public static let saveLiveFrame = "Save live frame"
    public static let replaceReference = "Replace reference"
    public static let showReference = "Show reference"
    public static let mode = "Mode"
    public static let blend = "Blend"
    public static let split = "Split"
    /// The A/B mode: the reference and the live picture take turns (issue #466).
    public static let blink = "Blink"
    public static let blinkInterval = "Blink interval"
    public static let side = "Reference side"
    public static let left = "Left"
    public static let right = "Right"
    public static let opacity = "Opacity"
    public static let framingDiffers =
        "Reference framing differs. Match the source aspect and desqueeze, or replace the reference."
    public static let waitingForPicture = "Waiting for live picture"

    // Replacement confirmation and the failure notice, shared with the Playback action.
    public static let replaceTitle = "Replace reference?"
    public static let replaceConfirm = "Replace"
    public static let cancel = "Cancel"
    public static let unavailableTitle = "Reference unavailable"
    public static let unavailableLive = "Wait for a fresh live picture and try again."
    public static let unavailablePlayback = "Wait for the paused frame and try again."
    public static let ok = "OK"

    // The capture action's state, read after its label.
    public static let saving = "Saving reference"
    public static let saved = "Reference saved"
    public static let empty = "No saved reference"

    // Split divider.
    public static let divider = "Reference divider"

    /// The divider's value: the reference side's share of the picture, in whole percent.
    public static func dividerValue(_ fraction: Double) -> String {
        let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0.5
        return "\(Int((clamped * 100).rounded())) percent"
    }

    /// The blink interval's value, in seconds to a tenth ("1.0 s").
    public static func intervalValue(_ seconds: Double) -> String {
        String(format: "%.1f s", MonitorReferenceBlink.clamped(seconds))
    }

    /// The capture action's state value.
    public static func state(saving: Bool, hasReference: Bool) -> String {
        saving ? Self.saving : hasReference ? saved : empty
    }
}
