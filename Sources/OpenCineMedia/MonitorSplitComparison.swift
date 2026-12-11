import Foundation

/// The LUT split comparison's divider (#474): the log picture on the left or top, the graded one
/// on the right or bottom, split where the operator drags the line. The boundary is a fraction of
/// the picture's width (Left / Right) or height (Top / Bottom) from its top-left corner, kept in
/// `boundaryRange` so both sides stay visible. Every renderer and the on-picture marks follow it.
///
/// Kotlin twin: `MonitorSplitComparison` in `:media`, same names.
public enum MonitorSplitComparison {
    /// Where a split starts and where Center puts it back.
    public static let centered = 0.5
    public static let boundaryRange: ClosedRange<Double> = 0.05...0.95
    /// One adjustable step (VoiceOver, TalkBack).
    public static let step = 0.05

    public static func clamped(_ boundary: Double) -> Double {
        guard boundary.isFinite else { return centered }
        return min(boundaryRange.upperBound, max(boundaryRange.lowerBound, boundary))
    }

    /// Whether a point on the shown picture (normalized, origin top-left) is on the graded side.
    public static func isGradedSide(x: Double, y: Double, vertical: Bool, boundary: Double) -> Bool {
        let line = clamped(boundary)
        return vertical ? x >= line : y >= line
    }

    /// The boundary a touch at `position` along the divider's axis asks for, where the picture
    /// starts at `start` and is `length` long on that axis.
    public static func boundary(at position: Double, start: Double, length: Double) -> Double {
        guard length > 0, position.isFinite, start.isFinite else { return centered }
        return clamped((position - start) / length)
    }

    /// The renderers' one split value: 0 for no split, else the clamped boundary (never 0).
    public static func shaderValue(enabled: Bool, boundary: Double) -> Float {
        enabled ? Float(clamped(boundary)) : 0
    }

    /// The divider's position read after its label, in whole percent from the left or top.
    public static func spokenValue(_ boundary: Double, vertical: Bool) -> String {
        let percent = Int((clamped(boundary) * 100).rounded())
        return vertical ? "\(percent) percent from the left" : "\(percent) percent from the top"
    }
}
