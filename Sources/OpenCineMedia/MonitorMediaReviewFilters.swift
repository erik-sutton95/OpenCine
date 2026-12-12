import Foundation

/// Upright frame shape for the SHAPE filter.
public enum MonitorMediaShape: String, CaseIterable, Sendable {
    case wide = "WIDE"
    case tall = "TALL"
    case square = "SQUARE"
    /// The source reported no frame size.
    case unknown = "UNKNOWN"

    /// Widths within this fraction of the height count as square (a 1:1 crop reports exact
    /// sides; the margin covers odd sensor rows).
    public static let squareTolerance = 0.02

    /// The upright shape of a `width` by `height` frame. EXIF orientations 5 to 8 turn the frame
    /// a quarter, as the gallery's cell sizing does. Unknown when either side is missing.
    public static func classify(width: Int?, height: Int?, exifOrientation: Int? = nil)
        -> MonitorMediaShape
    {
        guard let width, let height, width > 0, height > 0 else { return .unknown }
        let quarterTurn = (5...8).contains(exifOrientation ?? 1)
        let aspect = quarterTurn ? Double(height) / Double(width) : Double(width) / Double(height)
        if abs(aspect - 1) <= squareTolerance { return .square }
        return aspect > 1 ? .wide : .tall
    }
}

/// Star rating thresholds for the RATING filter: `1+` keeps one star and above.
public enum MonitorMediaRatingThreshold {
    /// The thresholds a gallery can offer, lowest first.
    public static let all = Array(1...5)

    /// The choice label for a threshold, for example `3+`.
    public static func label(_ minimum: Int) -> String { "\(minimum)+" }
}

extension MonitorMediaProjection {
    /// SHAPE choices that split `rows`: a shape is offered when some rows have it and some do
    /// not. Rows with no shape fact count only toward the total.
    static func offeredShapes(_ rows: [MonitorMediaProjectionFacts]) -> [String] {
        let shapes = rows.map(\.shape)
        return MonitorMediaShape.allCases.map(\.rawValue).filter { shape in
            let matched = shapes.count { $0 == shape }
            return matched > 0 && matched < rows.count
        }
    }

    /// RATING thresholds that split `rows`; an unknown rating counts as no stars.
    static func offeredRatings(_ rows: [MonitorMediaProjectionFacts]) -> [Int] {
        let ratings = rows.map { $0.rating ?? 0 }
        return MonitorMediaRatingThreshold.all.filter { minimum in
            let matched = ratings.count { $0 >= minimum }
            return matched > 0 && matched < rows.count
        }
    }
}
