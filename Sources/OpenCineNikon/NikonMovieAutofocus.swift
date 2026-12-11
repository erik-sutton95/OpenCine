import Foundation

/// The body's movie AF speed, when that speed applies, and its AF tracking sensitivity: the
/// custom settings menu's "Video AF speed" and "Video AF tracking sensitivity".
///
/// Nikon MTP spec (ZR, Z9, Z8, Z6III, Zf, Z5II, Z50II and the older Z bodies): the same codes,
/// data types and ranges on every Z body, so the ladders are fixed rather than read from a
/// descriptor. None of the three can be written during video recording (the body answers
/// Access_Denied), so their pickers lock during a take. Labels are the values the shells show and
/// the values `PTPCameraPropertyWrite.request(control:label:)` encodes. Unknown is `nil`.
public struct NikonMovieAutofocus: Equatable, Sendable {
    /// AF speed, `-5` (slow) to `+5` (fast), `0` normal.
    public var speed: String?
    /// When the AF speed applies: `Always` or `REC only`.
    public var applyWhen: String?
    /// AF tracking sensitivity, `1` (high) to `7` (low).
    public var trackingSensitivity: String?

    public init(speed: String? = nil, applyWhen: String? = nil, trackingSensitivity: String? = nil)
    {
        self.speed = speed
        self.applyWhen = applyWhen
        self.trackingSensitivity = trackingSensitivity
    }

    /// The three properties, in poll order.
    public static let properties: [PTPPropertyCode] = [
        .movieAFSpeed, .movieAFSpeedWhenToApply, .movieAFTrackingSensitivity,
    ]

    /// AF speed ladder, slow to fast.
    public static let speedOptions: [String] = (-5...5).map(speedLabel)
    /// The body's default AF speed.
    public static let speedBase = "0"
    /// When-to-apply choices in the body's value order (0 always, 1 only while recording).
    public static let applyOptions: [String] = ["Always", "REC only"]
    /// The body's default when-to-apply choice.
    public static let applyBase = "Always"
    /// Tracking sensitivity ladder, high (1) to low (7).
    public static let trackingSensitivityOptions: [String] = (1...7).map(String.init)
    /// The body's default tracking sensitivity.
    public static let trackingSensitivityBase = "4"

    /// Whether the operator may change these settings now. The body refuses all three during a
    /// take, so the pickers lock instead of offering a write that fails.
    public static func isWritable(isRecording: Bool) -> Bool { !isRecording }

    /// Why the pickers are locked, for the shells to show; nil while they are writable.
    public static func lockedReason(isRecording: Bool) -> String? {
        isWritable(isRecording: isRecording)
            ? nil : "The camera sets AF speed and tracking only between takes."
    }

    /// What the shells show when the body refuses one of the three: never a control lock.
    public static let refusedMessage =
        "The camera refused the AF setting. It refuses AF speed and tracking during a take and in product review mode."

    /// `-5`, `0`, `+5`: signed, so the ladder reads slow to fast.
    public static func speedLabel(_ value: Int) -> String {
        value > 0 ? "+\(value)" : String(value)
    }

    /// The INT8 speed for a ladder label, nil outside -5...+5.
    public static func speedValue(label: String) -> Int8? {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.hasPrefix("+") ? String(trimmed.dropFirst()) : trimmed
        guard let value = Int8(digits), (-5...5).contains(value), speedLabel(Int(value)) == trimmed
        else { return nil }
        return value
    }

    /// The UINT8 when-to-apply code for a label.
    public static func applyCode(label: String) -> UInt8? {
        applyOptions.firstIndex(of: label).map(UInt8.init)
    }

    /// The UINT8 sensitivity for a label, nil outside 1...7.
    public static func trackingSensitivityCode(label: String) -> UInt8? {
        guard let value = UInt8(label), (1...7).contains(value) else { return nil }
        return value
    }

    /// The write a picker label encodes, nil when the label is not on that setting's ladder.
    static func write(_ property: PTPPropertyCode, label: String) -> PTPCameraPropertyWrite? {
        let byte: UInt8?
        switch property {
        case .movieAFSpeed: byte = speedValue(label: label).map { UInt8(bitPattern: $0) }
        case .movieAFSpeedWhenToApply: byte = applyCode(label: label)
        case .movieAFTrackingSensitivity: byte = trackingSensitivityCode(label: label)
        default: byte = nil
        }
        return byte.map { PTPCameraPropertyWrite(property: property, data: Data([$0])) }
    }

    /// This value with one property's readback applied, or nil when `property` is not one of the
    /// three. A value outside the spec range reads as unknown.
    func applying(_ property: PTPPropertyCode, bytes: [UInt8]) -> NikonMovieAutofocus? {
        var next = self
        let byte = bytes.count == 1 ? bytes[0] : nil
        switch property {
        case .movieAFSpeed:
            next.speed = byte.map { Int(Int8(bitPattern: $0)) }
                .flatMap { (-5...5).contains($0) ? Self.speedLabel($0) : nil }
        case .movieAFSpeedWhenToApply:
            next.applyWhen = byte.flatMap {
                Int($0) < Self.applyOptions.count ? Self.applyOptions[Int($0)] : nil
            }
        case .movieAFTrackingSensitivity:
            next.trackingSensitivity = byte.flatMap { (1...7).contains($0) ? String($0) : nil }
        default:
            return nil
        }
        return next
    }
}

/// What a tap on the picture does besides moving the AF point: an app setting the operator picks.
public enum NikonTouchFocusStyle: String, CaseIterable, Sendable {
    /// Follows the focus mode: a one-shot drive where nothing else would focus (photo, AF-S), the
    /// point alone where the body's continuous AF chases it.
    case auto
    /// Drives autofocus at once, like a half-press, in every AF mode.
    case instant
    /// Moves only the point where the body runs continuous AF, so it racks at the body's AF speed.
    /// A single-servo mode still drives once: it has no loop to chase the point.
    case cinematic

    /// The label the setting shows and stores.
    public var label: String {
        switch self {
        case .auto: "Auto"
        case .instant: "Instant"
        case .cinematic: "Cinematic"
        }
    }

    public init?(label: String) {
        guard let style = Self.allCases.first(where: { $0.label == label }) else { return nil }
        self = style
    }
}
