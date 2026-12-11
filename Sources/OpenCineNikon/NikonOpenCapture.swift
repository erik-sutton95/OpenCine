import Foundation

/// The body's own multi-frame runs, started with `InitiateOpenCaptureV` (0x9445): its focus shift
/// (#458) and its interval timer (#459). The body shoots from its own menu settings; the host can
/// only start, stop and read progress. Nikon MTP spec (ZR, Z9, Z8, Z6III, Zf, Z5II, Z50II). Gate on
/// `ZCameraOperationPolicy.supportsOpenCapture`. Kotlin twin: `NikonOpenCapture`, checked against
/// `Fixtures/nikon-open-capture.tsv`.
public enum NikonOpenCaptureSort: UInt32, Sendable, CaseIterable {
    /// The body's interval timer shooting (its menu sets interval, count and start).
    case intervalTimer = 1
    /// The body's focus shift shooting (its menu sets shots, step width and interval).
    case focusShift = 2

    /// The name the operator reads in notices.
    public var title: String {
        switch self {
        case .intervalTimer: "Camera interval timer"
        case .focusShift: "Camera focus shift"
        }
    }

    /// What a refused `InitiateOpenCaptureV` tells the operator. Keyed by the raw response code:
    /// the body's answers here follow the PTP table (0x200F Access_Denied, 0x2013
    /// Store_Not_Available), which `PTPResponseCode` does not model by those names.
    public func refusalMessage(rawResponseCode code: UInt16) -> String {
        switch code {
        case 0x200F:
            "\(title) refused. Check the camera is in photo mode with Bulb, Time, HDR, bracketing,"
                + " pixel shift and high-speed frame capture off."
        case 0x200C: "\(title) refused: the card is full."
        case 0x2013: "\(title) refused: no memory card."
        case 0x200E: "\(title) refused: the card is write-protected."
        case 0xA022: "\(title) refused: the card is not formatted."
        case 0xA021: "\(title) refused: the card could not be read."
        case 0x2019: "\(title) refused: the camera is busy. Try again."
        case 0x2005, 0x2006: "\(title) is not available on this camera."
        default: "\(title) refused (0x\(String(format: "%04X", code)))."
        }
    }
}

/// Why an open capture command did not run: the body's raw response code (see
/// ``NikonOpenCaptureSort/refusalMessage(rawResponseCode:)``), or nil when it never answered.
public struct NikonOpenCaptureRefusal: Error, Equatable, Sendable {
    public let rawResponseCode: UInt16?

    public init(rawResponseCode: UInt16?) {
        self.rawResponseCode = rawResponseCode
    }

    /// The notice for a refused `sort`; a missing answer reads as a lost connection.
    public func message(for sort: NikonOpenCaptureSort) -> String {
        guard let rawResponseCode else { return "\(sort.title): the camera did not answer." }
        return sort.refusalMessage(rawResponseCode: rawResponseCode)
    }
}

/// `SpecialShootingMode` (0x0001_D002, UINT8) and the condition field of the status dataset: which
/// open capture run the body is in.
public enum NikonSpecialShootingMode: Equatable, Sendable {
    case off
    case intervalTimer
    case focusShift
    case other(UInt8)

    public init(rawValue: UInt8) {
        switch rawValue {
        case 0: self = .off
        case 1: self = .intervalTimer
        case 2: self = .focusShift
        default: self = .other(rawValue)
        }
    }

    /// Decodes the property's UINT8 value; nil for an empty read.
    public init?(data: Data) {
        guard let first = data.first else { return nil }
        self.init(rawValue: first)
    }
}

/// A started run, from the `InitiateOpenCaptureV` response: p1 the shots the body will take, p2
/// the seconds it will take (always 0 for focus shift).
public struct NikonOpenCaptureStart: Equatable, Sendable {
    public let sort: NikonOpenCaptureSort
    public let shots: UInt32
    public let seconds: UInt32

    public init(sort: NikonOpenCaptureSort, responseParameters: [UInt32]) {
        self.sort = sort
        shots = responseParameters.first ?? 0
        seconds = responseParameters.count > 1 ? responseParameters[1] : 0
    }

    /// "Camera focus shift started: 20 shots."
    public var message: String {
        var text = "\(sort.title) started: \(shots) shot\(shots == 1 ? "" : "s")"
        if seconds > 0 { text += " over \(Self.duration(seconds))" }
        return text + "."
    }

    /// "1 h 2 min 5 s", leaving out the zero parts.
    static func duration(_ seconds: UInt32) -> String {
        let parts = [(seconds / 3600, "h"), (seconds % 3600 / 60, "min"), (seconds % 60, "s")]
        return parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }
}

/// The `GetOpenCaptureInfo` (0x9447) dataset: UINT16 version (0x0064), UINT16 condition, UINT32
/// shots, UINT32 seconds (0 for focus shift). The shots and seconds are the ones set for the sort
/// asked about; they read 0 while the body runs the other sort.
public struct NikonOpenCaptureInfo: Equatable, Sendable {
    public let condition: NikonSpecialShootingMode
    public let shots: UInt32
    public let seconds: UInt32

    public init(condition: NikonSpecialShootingMode, shots: UInt32, seconds: UInt32) {
        self.condition = condition
        self.shots = shots
        self.seconds = seconds
    }

    /// Nil when the dataset is shorter than its 12 bytes.
    public init?(data: Data) {
        let bytes = Array(data)
        guard bytes.count >= 12 else { return nil }
        let condition = ByteCoding.readUInt16LE(bytes, at: 2)
        self.condition = NikonSpecialShootingMode(rawValue: UInt8(clamping: condition))
        shots = ByteCoding.readUInt32LE(bytes, at: 4)
        seconds = ByteCoding.readUInt32LE(bytes, at: 8)
    }

    /// Whether the body is running this sort now.
    public func isRunning(_ sort: NikonOpenCaptureSort) -> Bool {
        switch sort {
        case .intervalTimer: condition == .intervalTimer
        case .focusShift: condition == .focusShift
        }
    }
}

/// `OpenCaptureComplete` (0xC10F), delivered through `GetEventEx`: a run ended, also when it was
/// stopped. p1 is the start's TransactionID (0 when started on the body), p2 the end factor.
public struct NikonOpenCaptureCompletion: Equatable, Sendable {
    public static let eventCode: UInt16 = 0xC10F

    public enum EndFactor: Equatable, Sendable {
        case finished
        case cardFull
        case bufferFull
        case other(UInt32)

        init(rawValue: UInt32) {
            switch rawValue {
            case 0: self = .finished
            case 1: self = .cardFull
            case 2: self = .bufferFull
            default: self = .other(rawValue)
            }
        }
    }

    public let startTransactionID: UInt32
    public let endFactor: EndFactor

    public init(startTransactionID: UInt32, endFactor: EndFactor) {
        self.startTransactionID = startTransactionID
        self.endFactor = endFactor
    }

    /// The run was started on the camera, not by this host.
    public var startedOnCamera: Bool { startTransactionID == 0 }

    /// "Camera focus shift done." or why it stopped.
    public func message(for sort: NikonOpenCaptureSort) -> String {
        switch endFactor {
        case .finished: "\(sort.title) done."
        case .cardFull: "\(sort.title) stopped: the card is full."
        case .bufferFull: "\(sort.title) stopped: the camera's buffer is full."
        case .other: "\(sort.title) stopped."
        }
    }
}

/// `CaptureSkip` (0xC103): the body's interval timer skipped frames (p1 the count), for example
/// while the previous frame was still being written.
public struct NikonCaptureSkip: Equatable, Sendable {
    public static let eventCode: UInt16 = 0xC103

    public let skipCount: UInt32

    public init(skipCount: UInt32) {
        self.skipCount = skipCount
    }

    /// "Camera interval timer skipped 2 frames."
    public var message: String {
        "\(NikonOpenCaptureSort.intervalTimer.title) skipped \(skipCount)"
            + " frame\(skipCount == 1 ? "" : "s")."
    }
}

extension PTPEvent {
    /// The open capture completion this event carries; nil for every other event. Read from the
    /// raw code so `PTPEventCode` (switched over exhaustively by the shells) keeps its cases.
    public var openCaptureCompletion: NikonOpenCaptureCompletion? {
        guard rawEventCode == NikonOpenCaptureCompletion.eventCode else { return nil }
        let factor = parameters.count > 1 ? parameters[1] : 0xFFFF_FFFF
        return NikonOpenCaptureCompletion(
            startTransactionID: parameters.first ?? 0,
            endFactor: .init(rawValue: factor))
    }

    /// The interval timer's skipped frames this event reports; nil for every other event.
    public var captureSkip: NikonCaptureSkip? {
        guard rawEventCode == NikonCaptureSkip.eventCode else { return nil }
        return NikonCaptureSkip(skipCount: parameters.first ?? 0)
    }
}
