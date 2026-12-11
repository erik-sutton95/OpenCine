import Foundation

/// The operator's cap on the phone's camera-media cache: streamed ranges, downloaded clips and
/// photos, and thumbnails. Without one, a multi-day shoot can fill the phone, and then downloads,
/// gyro logs and diagnostics start failing. Decimal gigabytes, as phone storage is sold.
/// Kotlin `MediaCacheLimit`.
public struct MediaCacheLimit: Hashable, Sendable {
    public let gigabytes: Int

    /// The offered limits, smallest first.
    public static let choices: [MediaCacheLimit] = [20, 30, 40, 50].map(
        MediaCacheLimit.init(offered:))
    /// The limit before the operator picks one.
    public static let standard = MediaCacheLimit(offered: 40)

    /// A stored choice read back. A missing or unknown value is the default, so an old or
    /// damaged preference never shrinks the cache below what the operator chose.
    public init(storedGigabytes: Int?) {
        self = Self.choices.first { $0.gigabytes == storedGigabytes } ?? Self.standard
    }

    private init(offered gigabytes: Int) { self.gigabytes = gigabytes }

    public var bytes: UInt64 { UInt64(gigabytes) * 1_000_000_000 }
    public var label: String { "\(gigabytes) GB" }

    /// What Settings says after Clear Cache: the space it freed on this phone.
    public static func clearedSummary(freedBytes: UInt64) -> String {
        freedBytes == 0
            ? "Nothing to remove." : "Removed \(ByteCountLabel.label(freedBytes)) of offline media."
    }
}

/// One cached file as the eviction policy sees it. Kotlin `MediaCacheEvictionEntry`.
public struct MediaCacheEvictionEntry<Key: Hashable & Sendable>: Hashable, Sendable {
    public let key: Key
    public let bytes: UInt64
    /// When the file was last written or opened, in milliseconds since 1970. Oldest goes first.
    public let lastUsedMillis: Int64
    /// In use (playing, exporting or still downloading): counted, never evicted.
    public let isProtected: Bool

    public init(key: Key, bytes: UInt64, lastUsedMillis: Int64, isProtected: Bool = false) {
        self.key = key
        self.bytes = bytes
        self.lastUsedMillis = lastUsedMillis
        self.isProtected = isProtected
    }
}

/// Oldest-first eviction under a ``MediaCacheLimit``. Kotlin `MediaCacheEviction`.
public enum MediaCacheEviction {
    /// The files to remove, least recently used first, until the cache fits `limitBytes`.
    /// Protected files count toward the total but are never chosen, so protected files alone may
    /// keep the cache over the limit until they are released. Equal ages leave in the given order.
    public static func victims<Key>(_ entries: [MediaCacheEvictionEntry<Key>], limitBytes: UInt64)
        -> [Key]
    {
        var total = entries.reduce(UInt64(0)) { sum, entry in
            let (added, overflow) = sum.addingReportingOverflow(entry.bytes)
            return overflow ? .max : added
        }
        guard total > limitBytes else { return [] }
        let candidates = entries.enumerated().filter { !$0.element.isProtected }.sorted {
            ($0.element.lastUsedMillis, $0.offset) < ($1.element.lastUsedMillis, $1.offset)
        }
        var chosen: [Key] = []
        for (_, entry) in candidates {
            guard total > limitBytes else { break }
            chosen.append(entry.key)
            total -= min(total, entry.bytes)
        }
        return chosen
    }
}
