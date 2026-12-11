import Foundation

/// The class a measured card read speed puts a camera link in (#464): a USB 2 cable or a weak
/// Wi-Fi link shows by name. Classified from bytes per second, so the floors are the one place to
/// tune. Kotlin twin: `MediaLinkClass`.
public enum MediaLinkClass: String, CaseIterable, Sendable {
    case usb3, usb2, fastWiFi, typicalWiFi, constrainedWiFi

    /// USB reads at or above this are USB 3: USB 2 carries well under it in practice.
    public static let usb3Floor: UInt64 = 45_000_000
    /// Wi-Fi reads at or above this are fast (a good 5 GHz link).
    public static let fastWiFiFloor: UInt64 = 8_000_000
    /// Wi-Fi reads under this are constrained (weak signal, 2.4 GHz airtime or interference).
    public static let typicalWiFiFloor: UInt64 = 3_000_000

    public static func classify(bytesPerSecond rate: UInt64, overUSB: Bool) -> MediaLinkClass {
        if overUSB { return rate >= usb3Floor ? .usb3 : .usb2 }
        if rate >= fastWiFiFloor { return .fastWiFi }
        return rate >= typicalWiFiFloor ? .typicalWiFi : .constrainedWiFi
    }

    public var label: String {
        switch self {
        case .usb3: return "USB 3"
        case .usb2: return "USB 2"
        case .fastWiFi: return "Fast Wi-Fi"
        case .typicalWiFi: return "Typical Wi-Fi"
        case .constrainedWiFi: return "Constrained Wi-Fi"
        }
    }
}

/// One session's measured card reads (#464): the latest read, its link class and the session
/// peak. Fed by the link speed test and by finished downloads. Kotlin twin: `MediaReadSpeedLog`.
public struct MediaReadSpeedLog: Equatable, Sendable {
    /// Reads smaller than this measure request latency, not the link.
    public static let minimumBytes: UInt64 = 4_000_000
    /// Reads shorter than this measure a buffer, not the link.
    public static let minimumSeconds = 0.25

    /// Bytes per second of the latest counted read.
    public private(set) var latest: UInt64?
    /// The fastest counted read since the session (or transport) began.
    public private(set) var peak: UInt64?
    /// Whether the counted reads came over USB.
    public private(set) var overUSB: Bool?

    public init() {}

    /// Folds one finished read in and returns its bytes per second, or nil when the read is too
    /// small or short to count. A read over another transport starts the log over.
    @discardableResult
    public mutating func record(bytes: UInt64, seconds: Double, overUSB: Bool) -> UInt64? {
        guard bytes >= Self.minimumBytes, seconds.isFinite, seconds >= Self.minimumSeconds else {
            return nil
        }
        let rate = UInt64((Double(bytes) / seconds).rounded())
        if self.overUSB != overUSB { self = .init() }
        self.overUSB = overUSB
        latest = rate
        peak = max(peak ?? 0, rate)
        return rate
    }

    /// The session ended: the next link is a different link.
    public mutating func reset() { self = .init() }

    /// The latest read's link class, nil until measured.
    public var linkClass: MediaLinkClass? {
        guard let latest, let overUSB else { return nil }
        return MediaLinkClass.classify(bytesPerSecond: latest, overUSB: overUSB)
    }

    /// "40 MB/s · USB 2 · peak 61 MB/s", without the peak while the latest read is the peak.
    /// Nil until measured.
    public var readout: String? {
        guard let latest, let peak, let linkClass else { return nil }
        let parts = [MediaTransferRate.label(bytesPerSecond: latest), linkClass.label]
        let peakPart =
            peak > latest ? ["peak \(MediaTransferRate.label(bytesPerSecond: peak))"] : []
        return (parts + peakPart).joined(separator: " · ")
    }
}

/// Test Link Speed (#464): reads the start of the largest object on the card and times it. The
/// read stops at `readLength` or `timeLimit`, whichever comes first. Kotlin twin:
/// `MediaLinkSpeedTest`.
public enum MediaLinkSpeedTest {
    /// Long enough to settle past request latency, short enough to finish in seconds.
    public static func sampleBytes(overUSB: Bool) -> UInt64 {
        overUSB ? 64_000_000 : 16_000_000
    }
    public static let timeLimit: Duration = .seconds(6)

    /// The object to read: the first of the largest ones, when it is big enough to count.
    public static func sourceIndex(sizes: [UInt64]) -> Int? {
        var best: Int?
        for index in sizes.indices where sizes[index] > (best.map { sizes[$0] } ?? 0) {
            best = index
        }
        guard let best, sizes[best] >= MediaReadSpeedLog.minimumBytes else { return nil }
        return best
    }

    /// What Settings says when a test gives no reading, the same on every app.
    public static let needsListing = "Open Media to list the card, then test."
    public static let needsLargerClip = "No clip on the card is large enough to test."
    public static let readTooShort = "Too little was read to measure. Try again."
    public static let readFailed = "The test read failed. Check the link and try again."

    /// How many bytes of an object of `objectBytes` the test reads.
    public static func readLength(objectBytes: UInt64, overUSB: Bool) -> UInt64 {
        min(objectBytes, sampleBytes(overUSB: overUSB))
    }
}
