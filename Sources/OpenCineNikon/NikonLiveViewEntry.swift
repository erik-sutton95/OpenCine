import Foundation

/// Why the body says remote live view must not start: `LiveViewProhibitionCondition` (`0xD1A4`,
/// UINT32 bitfield, Get only, default 0).
///
/// Source: Nikon MTP spec (ZR, Z9, Z6). `StartLiveView` may only be issued while the value is 0;
/// with any bit set the body does not guarantee live view, and the SDK's own StartLiveView refuses.
/// The bit layout is the same on every body the spec covers (gen 1 lacks bit 15 and bit 28).
public struct NikonLiveViewProhibition: Equatable, Sendable {
    /// One documented prohibition factor. Reserved bits read as ``unlisted``.
    public enum Reason: String, CaseIterable, Sendable {
        /// Bit 2: the body is in a state where the command sequence does not allow live view.
        case sequenceError
        /// Bit 8: the battery is exhausted.
        case batteryExhausted
        /// Bit 15: a shooting operation is being processed; clears when it ends.
        case shootingInProgress
        /// Bit 17: the body is too warm to start live view.
        case temperature
        /// Bit 28: a lens error, or a mount adapter that needs a firmware update.
        case lensOrMountAdapter
        /// A bit the spec reserves. The body still refuses live view while it is set.
        case unlisted
    }

    /// The raw property value.
    public let rawValue: UInt32

    /// A prohibition read from the raw property value.
    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// A prohibition read from a property payload, or `nil` when the payload is too short to hold
    /// the UINT32 (unknown, which never blocks live view).
    public init?(propertyData: Data) {
        guard propertyData.count >= 4 else { return nil }
        rawValue = ByteCoding.readUInt32LE(Array(propertyData.prefix(4)), at: 0)
    }

    /// True when nothing prohibits `StartLiveView`.
    public var allowsStart: Bool { rawValue == 0 }

    /// The set factors, documented ones first in bit order, then ``Reason/unlisted`` once.
    public var reasons: [Reason] {
        var found = Self.documentedBits.filter { rawValue & $0.mask != 0 }.map(\.reason)
        let documentedMask = Self.documentedBits.reduce(UInt32(0)) { $0 | $1.mask }
        if rawValue & ~documentedMask != 0 { found.append(.unlisted) }
        return found
    }

    /// True when the only factor is one the body clears by itself: a capture still being
    /// processed. Worth a short wait; every other factor needs the operator.
    public var clearsByItself: Bool { reasons == [.shootingInProgress] }

    /// One sentence for the operator, naming the factor that most needs their hand.
    public var operatorMessage: String {
        let ordered: [Reason] = [
            .batteryExhausted, .temperature, .lensOrMountAdapter, .shootingInProgress,
            .sequenceError, .unlisted,
        ]
        let reason = ordered.first(where: reasons.contains) ?? .unlisted
        switch reason {
        case .batteryExhausted:
            return "The camera battery is exhausted. Charge or replace it to start live view."
        case .temperature:
            return "The camera is too warm to start live view. Let it cool down, then try again."
        case .lensOrMountAdapter:
            return
                "The camera reports a lens or mount adapter problem. Check the lens, then try again."
        case .shootingInProgress:
            return "The camera is still finishing a capture. Try live view again in a moment."
        case .sequenceError, .unlisted:
            return "The camera does not allow live view in its current state."
        }
    }

    private static let documentedBits: [(mask: UInt32, reason: Reason)] = [
        (1 << 2, .sequenceError),
        (1 << 8, .batteryExhausted),
        (1 << 15, .shootingInProgress),
        (1 << 17, .temperature),
        (1 << 28, .lensOrMountAdapter),
    ]
}

/// What one `DeviceReady` (`0x90C8`) answer means right after `StartLiveView`.
///
/// Source: Nikon MTP spec (ZR), live view sequence: poll DeviceReady until the answer is anything
/// other than Device_Busy. OK means live view images can be read; any other answer means the body
/// could not enter remote live view and ended it, so polling on is pointless.
public enum NikonLiveViewReadiness: Equatable, Sendable {
    /// Live view images can be read.
    case ready
    /// The body is still entering remote live view.
    case keepPolling
    /// The body ended live view with this answer.
    case refused(PTPResponseCode)

    /// The meaning of one DeviceReady answer after StartLiveView.
    public init(response: PTPResponseCode) {
        switch response {
        case .ok: self = .ready
        case .deviceBusy: self = .keepPolling
        default: self = .refused(response)
        }
    }
}

/// Thrown instead of sending `StartLiveView` while the body prohibits live view. Both sessions
/// throw it; its description is operator copy.
public struct NikonLiveViewProhibitedError: Error, LocalizedError, Equatable, Sendable {
    /// What the body reported.
    public let prohibition: NikonLiveViewProhibition

    /// The refusal for one prohibition value.
    public init(prohibition: NikonLiveViewProhibition) {
        self.prohibition = prohibition
    }

    public var errorDescription: String? { prohibition.operatorMessage }
}

/// The shared order of entering live view, which both the iOS and the Android session run:
/// read `LiveViewProhibitionCondition`, `StartLiveView` only when nothing prohibits it, poll
/// `DeviceReady` until it is no longer busy, then read `MovieRecProhibitionCondition` (`0xD0A4`),
/// whose value the spec leaves unfixed until live view runs.
public enum NikonLiveViewEntry {
    /// DeviceReady polls after StartLiveView before giving up (with the interval, about 2 s).
    public static let readinessPollLimit = 40
    /// Milliseconds between DeviceReady polls after StartLiveView.
    public static let readinessPollIntervalMilliseconds = 50
    /// Reads of a prohibition that clears by itself before refusing (with the interval, about 2 s).
    public static let prohibitionReadLimit = 40
    /// Milliseconds between reads of a prohibition that clears by itself.
    public static let prohibitionReadIntervalMilliseconds = 50

    /// What to do after one read of the prohibition property.
    public enum Gate: Equatable, Sendable {
        /// Send StartLiveView.
        case start
        /// Wait one interval and read the property again.
        case wait
        /// Do not send StartLiveView; tell the operator why.
        case refuse(NikonLiveViewProhibition)
    }

    /// The gate for the `read`-th read (counted from 1) of the prohibition property. An unknown
    /// value (`nil`: the property is unsupported, or its read failed) never blocks live view.
    public static func gate(_ prohibition: NikonLiveViewProhibition?, read: Int) -> Gate {
        guard let prohibition, !prohibition.allowsStart else { return .start }
        if prohibition.clearsByItself, read < prohibitionReadLimit { return .wait }
        return .refuse(prohibition)
    }

    /// The sanitized connect-trace line for one live-view entry: the prohibition value when it
    /// refused, the DeviceReady refusal, or the movie record prohibition read once live view runs.
    public static func traceLine(
        cameraName: String?,
        liveViewProhibition: NikonLiveViewProhibition? = nil,
        readinessRefusal: PTPResponseCode? = nil,
        movieRecordProhibition: UInt32? = nil
    ) -> String? {
        var facts: [String: String] = [:]
        if let liveViewProhibition, !liveViewProhibition.allowsStart {
            facts["lvProhib"] = hex(liveViewProhibition.rawValue)
        }
        if let readinessRefusal { facts["ptp"] = hex(UInt32(readinessRefusal.rawValue)) }
        if let movieRecordProhibition { facts["recProhib"] = hex(movieRecordProhibition) }
        let failed = facts["lvProhib"] != nil || readinessRefusal != nil
        facts["result"] = failed ? "fail" : "ok"
        return ConnectAttemptDiagnostic.line(
            event: "connect.liveview", cameraName: cameraName, facts: facts)
    }

    private static func hex(_ value: UInt32) -> String { "0x" + String(value, radix: 16) }
}
