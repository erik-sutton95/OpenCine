import Foundation

/// The way a power zoom lens drives (`PowerZoomDrive` 0x9464 parameter 2, Nikon MTP spec).
public enum NikonPowerZoomDirection: UInt32, Sendable, CaseIterable {
    case wide = 1
    case tele = 2
}

/// Power zoom on a Nikon PZ lens: hold W or T to drive, release to stop.
///
/// The body answers OK whenever a PZ lens is mounted, whether or not the drive started, so OK is
/// not proof of motion: `FocalLength` (0x5008) is. A start while driving re-drives with the new
/// parameters (Nikon MTP spec).
public enum NikonPowerZoom {
    /// The camera menu's speed steps, slowest first. The drive parameter is the menu value plus 5
    /// (0 slowest, 10 fastest), so the app shows the numbers the operator sees in the body menu.
    public static let speeds: [Int] = Array(-5...5)
    /// The menu's centre, the body default.
    public static let defaultSpeed = 0
    /// `LensTypeML` is a UINT64 bitfield.
    public static let lensTypeByteCount = 8
    private static let powerZoomLensBit: UInt64 = 1 << 8

    /// Whether `LensTypeML` reports a power zoom lens.
    public static func isPowerZoomLens(lensTypeML: UInt64) -> Bool {
        lensTypeML & powerZoomLensBit != 0
    }

    /// The speed as the body menu shows it: `-5` ... `0` ... `+5`.
    public static func speedLabel(_ speed: Int) -> String {
        let clamped = clampedSpeed(speed)
        return clamped > 0 ? "+\(clamped)" : "\(clamped)"
    }

    /// A menu speed kept inside the body's range.
    public static func clampedSpeed(_ speed: Int) -> Int {
        min(max(speed, speeds[0]), speeds[speeds.count - 1])
    }

    /// `PowerZoomDrive` parameters. A stop sends the same direction and speed, which the body
    /// ignores when parameter 1 is 0, so every request carries a valid parameter set.
    public static func parameters(
        _ direction: NikonPowerZoomDirection?, speed: Int
    ) -> [UInt32] {
        let driveSpeed = UInt32(clampedSpeed(speed) - speeds[0])
        guard let direction else {
            return [0, NikonPowerZoomDirection.wide.rawValue, driveSpeed]
        }
        return [1, direction.rawValue, driveSpeed]
    }
}

/// The video menu's Hi-Res Zoom switch (`HiResZoom` 0x0001D033, UINT8). It only allows the crop:
/// no operation moves it on its own, and with a PZ lens the power zoom drives it.
public enum NikonHiResZoom {
    public static let offLabel = "Off"
    public static let onLabel = "On"
    /// Shown when the switch is tried during a take.
    public static let recordingReason = "Hi-Res Zoom can only be switched in standby."
    /// Shown when the body refuses the switch: the format does not allow the crop.
    public static let refusedReason =
        "The camera refused Hi-Res Zoom: the current video format or frame size does not allow it."

    /// The readback label.
    public static func label(raw: UInt8) -> String { raw == 0 ? offLabel : onLabel }

    /// Whether a readback label means Hi-Res Zoom is on.
    public static func isOn(_ label: String?) -> Bool { label == onLabel }

    /// The write for a label, nil for anything but Off or On.
    public static func write(label: String) -> PTPCameraPropertyWrite? {
        switch label {
        case offLabel: PTPCameraPropertyWrite(property: .hiResZoom, data: Data([0]))
        case onLabel: PTPCameraPropertyWrite(property: .hiResZoom, data: Data([1]))
        default: nil
        }
    }

    /// The label the toggle writes next.
    public static func toggled(_ label: String?) -> String { isOn(label) ? offLabel : onLabel }

    /// Why the switch is not offered now, nil when it is.
    public static func unavailableReason(isRecording: Bool) -> String? {
        isRecording ? recordingReason : nil
    }

    /// While Hi-Res Zoom is on, the ZR refuses AF-area and electronic VR writes (Nikon MTP spec).
    /// The explanation for such a refusal, nil when Hi-Res Zoom does not explain it.
    public static func lockedReason(for property: PTPPropertyCode, hiResZoom: String?) -> String? {
        guard isOn(hiResZoom) else { return nil }
        switch property {
        case .movieFocusMeteringMode:
            return "Hi-Res Zoom is on: the camera keeps the AF-area mode until it is off."
        case .electronicVR:
            return "Hi-Res Zoom is on: the camera keeps electronic VR until it is off."
        default:
            return nil
        }
    }
}
