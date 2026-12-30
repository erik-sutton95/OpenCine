import Foundation

/// How much of a clip an export keeps. Only `original` is the camera's own file; every other level
/// is encoded again, so none of them is called lossless.
public enum MediaExportQuality: String, CaseIterable, Codable, Sendable {
    /// The camera file as it is. A changed picture (a baked LUT, converted log) cannot be original.
    case original
    /// Full picture size at about the clip's own bit rate.
    case high
    /// Full picture size at about half the clip's bit rate.
    case medium
    /// At most 1080p, for sending and reviewing.
    case low

    /// The level a clip is encoded at: a changed picture cannot stay the original, so it is High.
    public func encoding(changesPicture: Bool) -> MediaExportQuality {
        self == .original && changesPicture ? .high : self
    }

    /// The average video bit rate, from the source's own. Low is a delivery rate, never more than
    /// half of what Medium spends on the same clip.
    public func videoBitRate(source: Double, framesPerSecond: Double) -> Double {
        switch self {
        case .original, .high: source
        case .medium: source / 2
        case .low: min(framesPerSecond > 31 ? 18_000_000 : 12_000_000, source / 4)
        }
    }

    /// The encoded size in the track's own orientation. Low fits 1920 x 1080 on its long and short
    /// sides, so portrait and 4:3 clips keep their shape; even numbers, as 4:2:0 video needs.
    public func rasterSize(width: Int, height: Int) -> (width: Int, height: Int) {
        guard self == .low, width > 0, height > 0 else { return (width, height) }
        let long = Double(max(width, height)), short = Double(min(width, height))
        let scale = min(1, 1920 / long, 1080 / short)
        guard scale < 1 else { return (width, height) }
        func even(_ value: Int) -> Int { max(2, Int((Double(value) * scale / 2).rounded()) * 2) }
        return (even(width), even(height))
    }

    /// About how large one clip becomes; nil while its size or length is unknown. The original is exact.
    public func estimatedBytes(source bytes: UInt64, seconds: Double, framesPerSecond: Double) -> UInt64? {
        guard bytes > 0 else { return nil }
        if self == .original { return bytes }
        guard seconds.isFinite, seconds > 0 else { return self == .high ? bytes : self == .medium ? bytes / 2 : nil }
        let rate = Double(bytes) * 8 / seconds
        return UInt64((videoBitRate(source: rate, framesPerSecond: framesPerSecond) * seconds / 8).rounded())
    }
}
