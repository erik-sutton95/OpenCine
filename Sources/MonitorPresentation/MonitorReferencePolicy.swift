import Foundation

/// What a tap on the live REF chip does (issue #466). With nothing saved, the first tap captures
/// the live frame and shows it; later taps show or hide the ghost. A reference whose framing
/// differs, or a tap while no picture can be captured, opens the options instead, so a
/// wrong-shape ghost is never trusted. Long-press always opens the options.
/// Kotlin twin: `monitorReferenceTapAction` in `Android/monitor-ui`.
public enum MonitorReferenceTapAction: Equatable, Sendable {
    case capture
    case toggle
    case options

    public static func resolve(hasReference: Bool, compatible: Bool, canCapture: Bool, saving: Bool)
        -> MonitorReferenceTapAction
    {
        if hasReference { return compatible && canCapture ? .toggle : .options }
        return canCapture && !saving ? .capture : .options
    }
}

/// The A/B blink: the reference and the live picture take turns, the reference first, each for
/// one interval of 0.1 to 10 seconds in tenths (default 1 second). A blink makes a small shift in
/// framing or position jump out, which a blend hides. Kotlin twin: `MonitorReferenceBlink`.
public enum MonitorReferenceBlink {
    public static let range: ClosedRange<Double> = 0.1...10
    public static let standard = 1.0

    /// The interval in range and rounded to a tenth; a non-finite value reads as the default.
    public static func clamped(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return standard }
        return min(100, max(1, (seconds * 10).rounded())) / 10
    }

    /// The slider position, in tenths of a second.
    public static func tenths(_ seconds: Double) -> Int { Int((clamped(seconds) * 10).rounded()) }

    /// The interval a slider position names, in range.
    public static func seconds(tenths: Int) -> Double { Double(min(100, max(1, tenths))) / 10 }

    /// Whether the reference shows `elapsed` seconds after the blink began.
    public static func showsReference(elapsed: Double, interval: Double) -> Bool {
        guard elapsed.isFinite, elapsed > 0 else { return true }
        return Int((elapsed / clamped(interval)).rounded(.down)).isMultiple(of: 2)
    }
}
