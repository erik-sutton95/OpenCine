import Foundation

/// Camera-clock capture times as `YYYYMMDDThhmmss`, the form a card listing reports.
///
/// Stamps compare as plain strings: equal length, most significant field first.
public enum MonitorMediaCaptureStamp {
    /// The first fifteen characters of a capture date when they read `YYYYMMDDThhmmss`;
    /// tenths and zone suffixes are dropped. Nil for anything else.
    public static func normalized(_ captureDate: String) -> String? {
        let head = Array(captureDate.utf8.prefix(15))
        guard head.count == 15, head[8] == UInt8(ascii: "T") else { return nil }
        let digits = head[0..<8] + head[9..<15]
        guard digits.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) else {
            return nil
        }
        return String(decoding: head, as: UTF8.self)
    }

    /// The stamp a clock in `timeZone` shows at `date`.
    public static func stamp(for date: Date, timeZone: TimeZone) -> String {
        formatter("yyyyMMdd'T'HHmmss", timeZone: timeZone).string(from: date)
    }

    /// The camera-clock capture day `YYYYMMDD` of a capture date; nil when its first eight
    /// characters are not a calendar day. A shoot day is the camera's, so no zone applies.
    public static func day(_ captureDate: String) -> String? {
        let head = Array(captureDate.utf8.prefix(8))
        guard head.count == 8,
            head.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") })
        else { return nil }
        let value = head.map { Int($0 - UInt8(ascii: "0")) }
        let month = value[4] * 10 + value[5]
        let date = value[6] * 10 + value[7]
        guard (1...12).contains(month), (1...31).contains(date) else { return nil }
        return String(decoding: head, as: UTF8.self)
    }

    /// A DATE choice label for a capture day: `11 DEC`, with the year (`11 DEC 2025`) when it is
    /// not `currentYear`. The day string itself when it is not a capture day.
    public static func dayLabel(_ day: String, currentYear: Int) -> String {
        guard let day = Self.day(day), let year = Int(day.prefix(4)),
            let month = Int(day.dropFirst(4).prefix(2)), let date = Int(day.suffix(2))
        else { return day }
        let label = "\(date) \(monthNames[month - 1])"
        return year == currentYear ? label : "\(label) \(year)"
    }

    private static let monthNames = [
        "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC",
    ]

    static func formatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}

/// A tethered review session: the captures made since the operator's session began.
///
/// No store of its own: membership is the capture date on the card, so after a reconnect (the
/// camera clears its event queue when a session closes) the scope rebuilds from the next
/// listing. Requires a camera clock within a few seconds of the phone's, which the camera
/// apps set when they connect.
public struct MonitorMediaTetherSession: Equatable, Sendable {
    /// Captures this much older than the session start still belong to it, covering the drift
    /// the camera apps leave between the phone and camera clocks.
    public static let clockGraceSeconds: TimeInterval = 5
    /// Scope choice for this session's captures.
    public static let sessionScopeID = "session"
    /// Scope choice for everything the source lists.
    public static let allScopeID = "all"

    /// When the session began on the phone.
    public let started: Date
    /// The earliest capture stamp in the session; a projection's `capturedSince`.
    public let capturedSince: String
    /// Day and time the session began, for example `11 DEC 14:32`.
    public let name: String

    /// A session that begins at `started`, read on a clock in `timeZone`.
    public init(started: Date, timeZone: TimeZone = .current) {
        self.started = started
        capturedSince = MonitorMediaCaptureStamp.stamp(
            for: started.addingTimeInterval(-Self.clockGraceSeconds), timeZone: timeZone)
        name = MonitorMediaCaptureStamp.formatter("d MMM HH:mm", timeZone: timeZone)
            .string(from: started).uppercased()
    }

    /// The scope row: this session's captures, or all media.
    public var scopeChoices: [(id: String, label: String)] {
        [(Self.sessionScopeID, "SESSION \(name)"), (Self.allScopeID, "ALL MEDIA")]
    }
}

/// Follow Latest: opens each new capture as a listing reports it.
///
/// Every listing is learned, on or off, so turning it on never reopens a capture the card
/// already held. An arrival the current filters hide is skipped; a burst frame opens through
/// the burst's cover.
public struct MonitorMediaFollowLatest: Equatable, Sendable {
    /// One listed object and its camera-clock capture stamp (nil when unknown).
    public struct Entry: Equatable, Sendable {
        public let id: MediaAssetID
        public let captureStamp: String?
        public init(id: MediaAssetID, captureStamp: String?) {
            self.id = id
            self.captureStamp = captureStamp
        }
    }

    /// Whether arrivals open.
    public var isOn: Bool
    private var known: Set<MediaAssetID>?

    /// Starts with no listing learned.
    public init(isOn: Bool = false) {
        self.isOn = isOn
    }

    /// Learns `listing` and returns the item to open: the newest arrival since the previous
    /// listing that `result` shows. Nil when off, on the first listing, or when nothing shown
    /// arrived.
    public mutating func observe(listing: [Entry], in result: MonitorMediaProjectionResult)
        -> MediaAssetID?
    {
        let previous = known
        known = Set(listing.map(\.id))
        guard isOn, let previous else { return nil }
        let arrivals = listing.enumerated().filter { !previous.contains($0.element.id) }
            .sorted { left, right in
                switch (left.element.captureStamp, right.element.captureStamp) {
                case let (l?, r?) where l != r: return l > r
                case (.some, nil): return true
                case (nil, .some): return false
                default: return left.offset < right.offset
                }
            }.map(\.element.id)
        let shown = Set(result.gridIDs)
        for id in arrivals {
            if shown.contains(id) { return id }
            if let cover = result.groups.first(where: { $0.members.contains(id) })?.representative,
                shown.contains(cover)
            {
                return cover
            }
        }
        return nil
    }
}
