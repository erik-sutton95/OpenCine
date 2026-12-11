import Foundation

/// Initial scope size follows the device canvas. An operator's saved size is
/// absolute and survives device rotation instead of being multiplied again.
public enum MonitorScopeSizing {
    /// The operator's scope scale, by corner handle or pinch.
    public static let range: ClosedRange<Double> = 0.6...1.6

    public static func scale(portrait: Bool, tablet: Bool, preferred: Double? = nil) -> Double {
        if let preferred, preferred.isFinite { return clamped(preferred) }
        if tablet { return portrait ? 0.8 : 1 }
        return portrait ? 0.6 : 0.8
    }

    /// A pinch on the panel (#469): the size it started at times the pinch, in the corner
    /// handle's range. A degenerate pinch keeps the start size.
    public static func pinched(from scale: Double, magnification: Double) -> Double {
        guard magnification.isFinite, magnification > 0 else { return clamped(scale) }
        return clamped(scale * magnification)
    }

    private static func clamped(_ value: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }
}
