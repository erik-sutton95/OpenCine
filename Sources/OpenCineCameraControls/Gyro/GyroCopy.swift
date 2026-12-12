import Foundation
import OpenCineGyro

/// Every user-facing string of the shared gyro screens. The Android twin (`GyroCopy.kt` in
/// `camera-controls`) carries the same literal text and its parity test reads this table.
/// No angle, sample rate or millisecond figure on a primary screen; the sample rate appears only
/// in the take page's Details section.
public enum GyroCopy {
    // MARK: Pill

    public static let pillArmed = localized("GYRO ARMED")
    public static let pillRecording = localized("GYRO REC")
    public static let pillSaving = localized("GYRO SAVING")
    public static let pillGaps = localized("GYRO GAPS")
    public static let pillError = localized("GYRO ERROR")
    public static let pillOffline = localized("GYRO OFFLINE")
    public static let pillMountMoved = localized("MOUNT MOVED")

    /// The pill's visible label; empty for `.hidden`, which renders nothing.
    public static func pill(_ kind: GyroPillKind) -> String {
        switch kind {
        case .hidden: return ""
        case .offline: return pillOffline
        case .armed: return pillArmed
        case .recording: return pillRecording
        case .saving: return pillSaving
        case .gaps: return pillGaps
        case .mountMoved: return pillMountMoved
        case .error: return pillError
        }
    }

    /// The pill's VoiceOver label; the warning mark appends ". IBIS is still on".
    public static func pillA11y(_ kind: GyroPillKind, warning: Bool) -> String {
        let base: String
        switch kind {
        case .hidden: return ""
        case .armed: base = "Gyro armed"
        case .recording: base = "Gyro recording"
        case .saving: base = "Gyro saving the take"
        case .gaps: base = "Gyro recording with small gaps"
        case .error: base = "Gyro error. Opens gyro logs."
        case .offline: base = "Gyro waiting for the camera"
        case .mountMoved: base = "Phone mount moved"
        }
        return warning ? base + ". IBIS is still on" : base
    }

    // MARK: Arming sheet

    public static let ibisTitle = localized("Turn off IBIS for Gyroflow")
    public static let ibisReason = localized("Gyroflow can't correct footage the camera already stabilized.")
    public static let ibisLens = localized("Also switch off VR on the lens.")
    public static let ibisTurnOff = localized("Turn off IBIS")
    public static let ibisKeep = localized("Keep it on")

    // MARK: Calibration

    /// The overline above the intro and complete screens.
    public static let phoneMount = localized("Phone mount")
    public static let calibrateTitle = localized("Calibrate your phone mount")
    public static let calibrateBody = localized("About 20 seconds. Keep the phone clamped to the camera.")
    public static let getStarted = localized("Get started")
    public static let useLastCalibration = localized("Use last calibration")
    public static let cancel = localized("Cancel")

    public static func step(_ step: GyroRingStep) -> String {
        switch step {
        case .level: return localized("Hold the camera level")
        case .tiltUp: return localized("Slowly tilt the lens up")
        case .tiltAndLean: return localized("Tilt up and lean to one side")
        }
    }

    public static func stepCounter(_ n: Int) -> String { localized("Step \(String(n)) of 3") }

    public static let holdHint = localized("Hold still while the ring fills")

    public static func block(_ reason: GyroCalibrationBlock) -> String {
        switch reason {
        case .cameraDisconnected: return localized("Connect your camera to calibrate")
        case .recording: return localized("Stop recording to calibrate")
        case .moving: return localized("Hold steadier")
        case .waitingForCamera: return localized("Waiting for the camera")
        }
    }

    public static let retry = localized("That didn't line up. Let's try once more.")

    public static func invalidation(_ reason: GyroCalibrationInvalidation) -> String {
        switch reason {
        case .cameraChanged: return localized("The camera changed. Let's start over.")
        case .recordingStarted: return localized("Recording started. Calibrate again after you stop.")
        case .connectionEnded: return localized("The camera disconnected. Calibrate again when it's back.")
        }
    }

    public static let completeTitle = localized("Calibration complete")
    public static let completeBody = localized("Your gyro data now lines up with this camera.")
    public static let done = localized("Done")

    public static func holdProgressA11y(_ percent: Int) -> String { "Holding, \(percent) percent" }
    public static func stepDoneA11y(_ n: Int) -> String { localized("Step \(String(n)) done") }

    // MARK: Drift

    public static let driftTitle = localized("Your phone mount moved during that take.")
    public static let driftQuestion = localized("Recalibrate now?")
    public static let recalibrate = localized("Recalibrate")
    public static let notNow = localized("Not now")

    // MARK: Logs

    public static let logsTitle = localized("Gyro logs")
    public static let tip =
        "Share a log to your computer, open it in Gyroflow with the clip, then pick your lens."
    /// The VoiceOver label of the tip's close button.
    public static let dismissTip = localized("Dismiss tip")
    public static let today = localized("Today")
    public static let yesterday = localized("Yesterday")
    public static let select = localized("Select")
    public static func shareCount(_ n: Int) -> String { localized("Share (\(String(n)))") }
    public static let shareLog = localized("Share log")

    /// The separator between the parts of a row or take subtitle (U+00B7 with spaces).
    public static let separator = " \u{00B7} "

    /// The one status badge of a take row.
    public static func status(_ s: GyroTakeStatus) -> String {
        switch s {
        case .recording: return localized("REC")
        case .mountMoved(let offset): return localized("Mount moved at \(length(offset))")
        case .cutShort: return localized("Cut short")
        case .smallGaps: return localized("Small gaps")
        case .notCalibrated: return localized("Not calibrated")
        case .ready: return localized("Ready")
        }
    }

    /// The take page's verdict line.
    public static func verdict(_ s: GyroTakeStatus) -> String {
        switch s {
        case .recording: return localized("Still recording")
        case .ready: return localized("Ready for Gyroflow")
        default: return status(s)
        }
    }

    public static let deleteTitle = localized("Delete this log?")
    public static let delete = localized("Delete")

    public static let emptyTitle = localized("No logs yet")
    public static let emptyBody =
        "Turn on Gyro, then hit record. Each take saves a log you can open in Gyroflow."
    public static let turnOnGyro = localized("Turn on Gyro")

    public static let calibratedMount = localized("calibrated mount")
    public static let notCalibrated = localized("not calibrated")

    // MARK: Take details

    public static let details = localized("Details")
    public static let startsLabel = localized("Starts")
    public static let smoothnessLabel = localized("Smoothness")
    public static let sampleRateLabel = localized("Sample rate")

    /// How far the log starts before (positive) or after (negative) REC, to two decimals.
    public static func startOffset(_ seconds: Double) -> String {
        let value = String(format: "%.2f", abs(seconds))
        return seconds >= 0 ? localized("\(value) s before REC") : localized("\(value) s after REC")
    }

    /// The Details smoothness row. A recording take has no verdict yet.
    public static func smoothness(_ s: GyroTakeStatus) -> String {
        switch s {
        case .ready, .notCalibrated, .mountMoved: return localized("No gaps")
        case .smallGaps: return localized("Small gaps")
        case .cutShort: return localized("Cut short")
        case .recording: return localized("Still recording")
        }
    }

    /// Whole hertz; ties round toward positive infinity, non-finite reads 0 and huge values
    /// clamp to the 32-bit range, as Kotlin's `roundToInt` does.
    public static func sampleRate(_ hz: Double) -> String {
        guard hz.isFinite else { return localized("0 Hz") }
        let lower = hz.rounded(.down)
        let rounded = hz - lower < 0.5 ? lower : lower + 1
        let value = min(max(rounded, Double(Int32.min)), Double(Int32.max))
        return localized("\(String(Int(value))) Hz")
    }

    /// `m:ss`: whole seconds (truncated), minutes unbounded, seconds zero-padded; negative and
    /// non-finite values read as zero and huge values clamp to the 32-bit range, as Kotlin's
    /// `toInt` does.
    public static func length(_ seconds: Double) -> String {
        let total = seconds.isFinite ? Int(min(max(seconds, 0), Double(Int32.max))) : 0
        let secs = total % 60
        return "\(total / 60):\(secs < 10 ? "0" : "")\(secs)"
    }

    // MARK: Notices

    public static func notice(_ n: GyroNotice) -> String {
        switch n {
        case .turnOffFailed: return localized("The camera didn't accept the change. IBIS is still on.")
        case .restoreFailed: return localized("Couldn't turn IBIS back on. Check it on the camera.")
        case .sensorUnavailable: return localized("This phone's gyroscope is unavailable.")
        case .sensorStalled: return localized("Gyro stopped because the sensor stopped reporting.")
        case .samplesLost: return localized("Gyro stopped because samples were lost.")
        case .recordingEventsLost:
            return localized("Gyro stopped because recording events could not be saved in time.")
        case .saveFailed: return localized("The gyro log could not be saved.")
        case .openFailed: return localized("Gyro logs could not be opened.")
        case .shareFailed: return localized("This log can't be shared yet.")
        case .deleteFailed: return localized("The gyro log could not be deleted.")
        case .recoveryIncomplete:
            return localized("Some interrupted logs could not be recovered. Saved logs are still here.")
        }
    }

    // MARK: Settings

    public static let settingsCalibrate = localized("Calibrate phone mount")
}
