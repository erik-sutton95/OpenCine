import Foundation

/// The body's timecode settings: the video recording menu's "Time codes" (recording timecode,
/// count-up method, drop frame and the timecode origin).
///
/// Nikon MTP spec (ZR, Z9, Z8, Z6III, Zf, Z5II, Z50II and the older Z bodies except the Z50): the
/// same codes and encodings on every body that has them. None of the four can be set during video
/// recording, and the run mode, drop frame and origin are refused while recording timecode is off
/// (Access_Denied), so the shells lock those pickers instead of offering a write that fails.
/// A body without the properties never reports them, and every value stays `nil` (unknown).
/// Labels are the values the shells show and the values
/// `PTPCameraPropertyWrite.request(control:label:)` encodes.
public struct NikonTimecodeSettings: Equatable, Sendable {
    /// Recording timecode: `Off`, `On` or `On + HDMI` (also sent with the HDMI output).
    public var recording: String?
    /// Count-up method: `Rec Run` (counts only while recording) or `Free Run`.
    public var countUp: String?
    /// Drop frame: `On` or `Off`.
    public var dropFrame: String?
    /// Where the count starts: reset, a manual value or the camera clock.
    public var origin: NikonTimecodeOrigin?

    public init(
        recording: String? = nil, countUp: String? = nil, dropFrame: String? = nil,
        origin: NikonTimecodeOrigin? = nil
    ) {
        self.recording = recording
        self.countUp = countUp
        self.dropFrame = dropFrame
        self.origin = origin
    }

    /// The four properties, in poll order.
    public static let properties: [PTPPropertyCode] = [
        .recordTimeCodes, .countUpMethod, .dropFrame, .timeCodeOrigin,
    ]

    /// Recording timecode choices in the body's value order (0 off, 1 on, 2 on with HDMI output).
    public static let recordingOptions: [String] = ["Off", "On", "On + HDMI"]
    /// The body's default recording timecode.
    public static let recordingBase = "Off"
    /// Count-up choices in the body's value order (0 Rec Run, 1 Free Run).
    public static let countUpOptions: [String] = ["Rec Run", "Free Run"]
    /// The body's default count-up method.
    public static let countUpBase = "Rec Run"
    /// Drop frame choices in the body's value order (0 off, 1 on).
    public static let dropFrameOptions: [String] = ["Off", "On"]
    /// The body's default drop frame setting.
    public static let dropFrameBase = "On"
    /// The origin picker's choices: reset, two common manual starts and the camera clock. A manual
    /// origin the body reports that is not listed joins the list (`originOptions(current:)`).
    public static let originPresets: [String] = [
        NikonTimecodeOrigin.reset.label, NikonTimecodeOrigin.manual(hour: 1).label,
        NikonTimecodeOrigin.manual(hour: 10).label, NikonTimecodeOrigin.currentTime.label,
    ]
    /// The body's default origin (the camera clock).
    public static let originBase = NikonTimecodeOrigin.currentTime.label

    /// The origin picker's choices with the body's own origin included when it is a manual value
    /// that is not a preset, so the drum can centre on it.
    public static func originOptions(current: NikonTimecodeOrigin?) -> [String] {
        guard let label = current?.label, !originPresets.contains(label) else {
            return originPresets
        }
        return Array(originPresets.dropLast()) + [label, originPresets[originPresets.count - 1]]
    }

    /// Whether recording timecode is known to be off. Unknown is not off: the body stays the
    /// authority and refuses a write it cannot take.
    public var isRecordingTimecodeOff: Bool { recording == "Off" }

    /// Whether the operator may change `property` now: nothing during a take, and only recording
    /// timecode itself while it is off.
    public func isWritable(_ property: PTPPropertyCode, isRecording: Bool) -> Bool {
        lockedReason(property, isRecording: isRecording) == nil
    }

    /// Why `property`'s picker is locked, for the shells to show; nil while it is writable.
    public func lockedReason(_ property: PTPPropertyCode, isRecording: Bool) -> String? {
        if isRecording { return "The camera sets timecode only between takes." }
        if property != .recordTimeCodes, isRecordingTimecodeOff {
            return "Turn on Rec TC to set the run mode, drop frame and origin."
        }
        return nil
    }

    /// What the shells show when the body refuses a timecode write: never a control lock.
    public static let refusedMessage =
        "The camera refused the timecode setting. It refuses timecode changes during a take, while its clock is not set and while an ATOMOS AirGlu BT is connected."

    /// The write a picker label encodes for `property`, nil when the label is not one of its
    /// choices. An origin label is `00:00:00:00` (reset), `Reset`, `Current time` or a manual
    /// `HH:MM:SS:FF`.
    static func write(_ property: PTPPropertyCode, label: String) -> PTPCameraPropertyWrite? {
        let data: Data?
        switch property {
        case .recordTimeCodes: data = code(of: label, in: recordingOptions)
        case .countUpMethod: data = code(of: label, in: countUpOptions)
        case .dropFrame: data = code(of: label, in: dropFrameOptions)
        case .timeCodeOrigin: data = NikonTimecodeOrigin(label: label)?.payload
        default: data = nil
        }
        return data.map { PTPCameraPropertyWrite(property: property, data: $0) }
    }

    private static func code(of label: String, in options: [String]) -> Data? {
        options.firstIndex(of: label).map { Data([UInt8($0)]) }
    }

    private static func label(_ bytes: [UInt8], in options: [String]) -> String? {
        guard bytes.count == 1, Int(bytes[0]) < options.count else { return nil }
        return options[Int(bytes[0])]
    }

    /// This value with one property's readback applied, or nil when `property` is not one of the
    /// four. A value outside the spec reads as unknown.
    func applying(_ property: PTPPropertyCode, bytes: [UInt8]) -> NikonTimecodeSettings? {
        var next = self
        switch property {
        case .recordTimeCodes: next.recording = Self.label(bytes, in: Self.recordingOptions)
        case .countUpMethod: next.countUp = Self.label(bytes, in: Self.countUpOptions)
        case .dropFrame: next.dropFrame = Self.label(bytes, in: Self.dropFrameOptions)
        case .timeCodeOrigin: next.origin = NikonTimecodeOrigin(arrayBytes: bytes)
        default: return nil
        }
        return next
    }
}

/// Where the body's timecode count starts (TimeCodeOrigin `0xD1FD`, an AUINT8 of five elements:
/// mode, hour, minute, second, frame). The body ignores the time fields unless the mode is manual,
/// and reports them undefined then.
public enum NikonTimecodeOrigin: Equatable, Sendable {
    /// Mode 0: the count goes back to 00:00:00:00. Writing it is the "reset timecode" action.
    case reset
    /// Mode 1: the count starts at this value. The frame range follows the frame rate
    /// (`maxFrame(frameRate:)`).
    case manual(hour: Int, minute: Int = 0, second: Int = 0, frame: Int = 0)
    /// Mode 2: the count follows the camera clock (time of day).
    case currentTime

    /// The label the shells show: `00:00:00:00` for a reset, `HH:MM:SS:FF` for a manual value and
    /// `Current time` for the camera clock.
    public var label: String {
        switch self {
        case .reset: "00:00:00:00"
        case .manual(let hour, let minute, let second, let frame):
            [hour, minute, second, frame].map { $0 < 10 ? "0\($0)" : String($0) }
                .joined(separator: ":")
        case .currentTime: "Current time"
        }
    }

    /// The origin a label names. `00:00:00:00` and `Reset` are the reset; `Current time` is the
    /// camera clock; any other `HH:MM:SS:FF` inside the spec ranges (hour 0 to 23, minute and
    /// second 0 to 59, frame 0 to 29) is a manual value.
    public init?(label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        if trimmed == "Reset" || trimmed == Self.reset.label {
            self = .reset
            return
        }
        if trimmed == Self.currentTime.label {
            self = .currentTime
            return
        }
        let fields = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 4, fields.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) })
        else { return nil }
        let values = fields.compactMap { Int($0) }
        guard values.count == 4 else { return nil }
        self.init(hour: values[0], minute: values[1], second: values[2], frame: values[3])
    }

    /// A manual origin when every field is in the spec range, else nil.
    public init?(hour: Int, minute: Int, second: Int, frame: Int) {
        guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second),
            (0...29).contains(frame)
        else { return nil }
        self = .manual(hour: hour, minute: minute, second: second, frame: frame)
    }

    /// The SetDevicePropValue payload: UINT32 element count 5, then mode, hour, minute, second and
    /// frame. The time fields are zero unless the mode is manual (the body ignores them then).
    public var payload: Data {
        let elements: [UInt8] =
            switch self {
            case .reset: [0, 0, 0, 0, 0]
            case .manual(let hour, let minute, let second, let frame):
                [1, UInt8(hour), UInt8(minute), UInt8(second), UInt8(frame)]
            case .currentTime: [2, 0, 0, 0, 0]
            }
        return Data([5, 0, 0, 0] + elements)
    }

    /// Decodes a GetDevicePropValue answer (UINT32 count, then the elements). A short array, an
    /// unknown mode or a manual value outside the spec ranges reads as unknown.
    public init?(arrayBytes bytes: [UInt8]) {
        guard bytes.count >= 9 else { return nil }
        let count = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        guard count >= 5 else { return nil }
        switch bytes[4] {
        case 0: self = .reset
        case 1:
            self.init(
                hour: Int(bytes[5]), minute: Int(bytes[6]), second: Int(bytes[7]),
                frame: Int(bytes[8]))
        case 2: self = .currentTime
        default: return nil
        }
    }

    /// The highest frame number a manual origin may carry at `frameRate`: 23 at 24p (and 23.98p),
    /// 24 at 25, 50, 100 and 200p, 29 at 30, 60, 120 and 240p (and their 29.97 family). Nil while
    /// the rate is unknown or not one of those.
    public static func maxFrame(frameRate: Double?) -> Int? {
        guard let frameRate, frameRate > 0 else { return nil }
        let rounded = Int(frameRate.rounded())
        if rounded == 24 { return 23 }
        if [25, 50, 100, 200].contains(rounded) { return 24 }
        if [30, 60, 120, 240].contains(rounded) { return 29 }
        return nil
    }

    /// This origin with a manual frame clamped to `maxFrame`; nil leaves it unchanged.
    public func clamped(maxFrame: Int?) -> NikonTimecodeOrigin {
        guard case .manual(let hour, let minute, let second, let frame) = self, let maxFrame,
            frame > maxFrame
        else { return self }
        return .manual(hour: hour, minute: minute, second: second, frame: maxFrame)
    }
}
