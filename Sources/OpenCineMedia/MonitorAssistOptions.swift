import Foundation

/// Detector paint values, independent of display-theme swatches.
///
/// Yellow is one of the colours camera bodies offer for their own peaking and reads where red
/// disappears into skin and warm light. Persisted raw values never change.
/// Yellow is last so the older colours keep their positions: OpenZCine's Android shell sends the
/// Kotlin twin's ordinal over its JNI wire.
public enum MonitorPeakingColor: String, CaseIterable, Codable, Sendable, Identifiable {
    case white = "White"
    case blue = "Blue"
    case red = "Red"
    case green = "Green"
    case yellow = "Yellow"
    public var id: String { rawValue }
    public var rgb: (Double, Double, Double) {
        switch self {
        case .white: (246.0 / 255, 241.0 / 255, 226.0 / 255)
        case .blue: (64.0 / 255, 142.0 / 255, 1)
        case .red: (1, 72.0 / 255, 64.0 / 255)
        case .yellow: (1, 214.0 / 255, 10.0 / 255)
        case .green: (74.0 / 255, 220.0 / 255, 132.0 / 255)
        }
    }
}

/// The three calibrated detector steps. The operator now sets a percentage
/// (``MonitorPeakingSensitivityScale``); these remain its anchors and the persisted identities of
/// settings saved before the percentage existed.
public enum MonitorPeakingSense: String, CaseIterable, Codable, Sendable, Identifiable {
    case low = "Low"
    case medium = "Med"
    case high = "High"
    public var id: String { rawValue }
    public var ratioThreshold: Double {
        switch self { case .low: 2.30; case .medium: 2.10; case .high: 1.90 }
    }
    public var noiseGate: Double {
        switch self { case .low: 0.00522; case .medium: 0.00174; case .high: 0.00058 }
    }
    /// Where this step sits on the operator's 0 to 100% scale.
    public var percent: Int {
        switch self { case .low: 50; case .medium: 85; case .high: 100 }
    }
    /// The calibrated step nearest to a percentage, for callers that still speak in steps.
    public static func nearest(percent: Int) -> Self {
        let value = MonitorPeakingSensitivityScale.clamp(percent)
        return allCases.min { abs($0.percent - value) < abs($1.percent - value) } ?? .medium
    }
}

/// Operator peaking sensitivity as a percentage: 0 paints only the sharpest, strongest edges and
/// 100 the finest detail. The default, 85%, is exactly the calibrated Med step, so a monitor that
/// never touches the slider looks as it always has.
///
/// The scale runs through the three calibrated steps of ``MonitorPeakingSense`` (Low at 50%, Med at
/// 85%, High at 100%). Between them the ratio threshold moves linearly and the noise gate
/// geometrically, as the steps themselves do (0.2 ratio and a factor of 3 in gate per step).
/// Below 50% the Low-to-Med rate continues, ending at a ratio of about 2.59 and a gate of about
/// 0.025 at 0%: strokes remain only on sharp, high-contrast edges.
public enum MonitorPeakingSensitivityScale {
    public static let range = 0...100
    public static let defaultPercent = MonitorPeakingSense.medium.percent

    public static func clamp(_ percent: Int) -> Int {
        min(range.upperBound, max(range.lowerBound, percent))
    }

    /// Calibrated steps from Med: +1 at High (100%), -1 at Low (50%).
    static func steps(_ percent: Int) -> Double {
        let value = Double(clamp(percent))
        let anchor = Double(MonitorPeakingSense.medium.percent)
        let span = value >= anchor
            ? Double(MonitorPeakingSense.high.percent) - anchor
            : anchor - Double(MonitorPeakingSense.low.percent)
        return (value - anchor) / span
    }

    /// A calibrated step's own percentage returns that step's table values exactly, so the
    /// default stays bit-identical to the Med the renderers were calibrated and tested on.
    static func anchor(_ percent: Int) -> MonitorPeakingSense? {
        MonitorPeakingSense.allCases.first { $0.percent == clamp(percent) }
    }

    public static func ratioThreshold(percent: Int) -> Double {
        if let anchor = anchor(percent) { return anchor.ratioThreshold }
        let medium = MonitorPeakingSense.medium
        let perStep = medium.ratioThreshold - MonitorPeakingSense.high.ratioThreshold
        return medium.ratioThreshold - perStep * steps(percent)
    }

    public static func noiseGate(percent: Int) -> Double {
        if let anchor = anchor(percent) { return anchor.noiseGate }
        let medium = MonitorPeakingSense.medium
        let perStep = medium.noiseGate / MonitorPeakingSense.high.noiseGate
        return medium.noiseGate * pow(perStep, -steps(percent))
    }

    /// Slider copy, for example "85%".
    public static func label(_ percent: Int) -> String { "\(clamp(percent))%" }
}

public struct MonitorPeakingOptions: Equatable, Codable, Sendable {
    public var color: MonitorPeakingColor
    /// 0 to 100; see ``MonitorPeakingSensitivityScale``.
    public var sensitivityPercent: Int
    /// The picture under the strokes goes black and white while peaking is on. The LUT stays
    /// selected and colour returns when peaking turns off.
    public var monoBackground: Bool
    public init(
        color: MonitorPeakingColor,
        sensitivityPercent: Int = MonitorPeakingSensitivityScale.defaultPercent,
        monoBackground: Bool = false
    ) {
        self.color = color
        self.sensitivityPercent = MonitorPeakingSensitivityScale.clamp(sensitivityPercent)
        self.monoBackground = monoBackground
    }
    public init(color: MonitorPeakingColor, sensitivity: MonitorPeakingSense) {
        self.init(color: color, sensitivityPercent: sensitivity.percent)
    }
    public static let `default` = Self(color: .red)
    /// Nearest calibrated step, for callers that still speak in steps.
    public var sensitivity: MonitorPeakingSense {
        get { .nearest(percent: sensitivityPercent) }
        set { sensitivityPercent = newValue.percent }
    }
    public var overlay: MonitorPeakingOverlaySpec {
        MonitorPeakingOverlaySpec(
            color: color, sensitivityPercent: sensitivityPercent, monoBackground: monoBackground)
    }

    private enum CodingKeys: String, CodingKey {
        case color, sensitivity, sensitivityPercent, monoBackground
    }
    /// Settings saved before the percentage carry only the step name.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let color = try container.decode(MonitorPeakingColor.self, forKey: .color)
        let percent = try container.decodeIfPresent(Int.self, forKey: .sensitivityPercent)
            ?? (try container.decodeIfPresent(MonitorPeakingSense.self, forKey: .sensitivity))?.percent
            ?? MonitorPeakingSensitivityScale.defaultPercent
        self.init(
            color: color, sensitivityPercent: percent,
            monoBackground: try container.decodeIfPresent(Bool.self, forKey: .monoBackground) ?? false)
    }
    /// Writes the step name too, so an older build reading these settings keeps a close value.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(color, forKey: .color)
        try container.encode(sensitivity, forKey: .sensitivity)
        try container.encode(sensitivityPercent, forKey: .sensitivityPercent)
        try container.encode(monoBackground, forKey: .monoBackground)
    }
}

public struct MonitorPeakingOverlaySpec: Equatable, Sendable {
    public var color: MonitorPeakingColor
    public var sensitivityPercent: Int
    public var monoBackground: Bool
    public init(
        color: MonitorPeakingColor, sensitivityPercent: Int, monoBackground: Bool = false
    ) {
        self.color = color
        self.sensitivityPercent = MonitorPeakingSensitivityScale.clamp(sensitivityPercent)
        self.monoBackground = monoBackground
    }
    public init(color: MonitorPeakingColor, sensitivity: MonitorPeakingSense) {
        self.init(color: color, sensitivityPercent: sensitivity.percent)
    }
    /// Nearest calibrated step, for callers that still speak in steps.
    public var sensitivity: MonitorPeakingSense { .nearest(percent: sensitivityPercent) }
    public var rgb: (Double, Double, Double) { color.rgb }
    public var ratioThreshold: Double {
        MonitorPeakingSensitivityScale.ratioThreshold(percent: sensitivityPercent)
    }
    public var noiseGate: Double {
        MonitorPeakingSensitivityScale.noiseGate(percent: sensitivityPercent)
    }
}

public enum MonitorZebraPaint: String, CaseIterable, Codable, Sendable, Identifiable {
    case white = "White"
    case amber = "Amber"
    case red = "Red"
    case cyan = "Cyan"
    case green = "Green"
    public var id: String { rawValue }
    public var rgb: (Double, Double, Double) {
        switch self {
        case .white: (1, 1, 1)
        case .amber: (1, 0.72, 0.2)
        case .red: (1, 0.15, 0.15)
        case .cyan: (0, 0.85, 0.9)
        case .green: (0.2, 0.9, 0.35)
        }
    }
}

/// What the midtone zebra marks (#470): the operator's own level (a skin tone, say) or the
/// source's calibrated 18% grey, which moves with the curve and the clip warning. Kotlin twin
/// `MonitorZebraMidtoneTarget`.
public enum MonitorZebraMidtoneTarget: String, CaseIterable, Codable, Sendable, Identifiable {
    case level = "Level"
    case middleGray = "Mid grey"
    public var id: String { rawValue }

    /// The stripe colour this target starts with: amber for a level, green for grey.
    public var defaultPaint: MonitorZebraPaint { self == .level ? .amber : .green }

    /// The midtone to stripe on the monitor axis: the operator's level, or the source's grey.
    public func monitorIRE(level: Double, middleGrayIRE: Double) -> Double {
        self == .level ? level : middleGrayIRE
    }

    /// The paint after switching to this target: a zone still on the other target's default
    /// colour takes this target's default; an operator's own colour stays.
    public func paint(switchingFrom current: MonitorZebraPaint) -> MonitorZebraPaint {
        let other: Self = self == .level ? .middleGray : .level
        return current == other.defaultPaint ? defaultPaint : current
    }

    /// 18% grey of `transfer` on the monitor axis zebras and FALSE ride (WAVE IRE for that ceiling).
    public static func middleGrayIRE(transfer: MonitorTransfer, clipByte: Int) -> Double {
        ScopeDisplayScale.monitorPercent(
            transfer.middleGrayEncoded, transfer: transfer, clipByte: clipByte)
    }
}

/// What the LIGHTS meter draws (the EXPO choice, #470): the crush and clip lamps, the balance
/// posts between them, or both. Kotlin twin `MonitorTrafficLightsDisplay`.
public enum MonitorTrafficLightsDisplay: String, CaseIterable, Codable, Sendable, Identifiable {
    case both = "Both"
    case lights = "Lights"
    case posts = "Posts"
    public var id: String { rawValue }
    /// Whether the crush and clip lamps are drawn.
    public var showsLights: Bool { self != .posts }
    /// Whether the balance posts are drawn.
    public var showsPosts: Bool { self != .lights }
}

/// Persisted compensation identities are shared by histogram and traffic-light meters.
public enum MonitorCrushClipCompensation: Int, CaseIterable, Codable, Sendable, Identifiable {
    case zero = 0
    case quarter = 2
    case half = 5
    case threeQuarter = 7
    case one = 10
    public var id: Int { rawValue }
    public var label: String {
        switch self {
        case .zero: "0"; case .quarter: "0.25"; case .half: "0.5"
        case .threeQuarter: "0.75"; case .one: "1.0"
        }
    }
    public var compactLabel: String {
        switch self {
        case .zero: "0"; case .quarter: "¼"; case .half: "½"
        case .threeQuarter: "¾"; case .one: "1"
        }
    }
    public var stops: Double {
        switch self {
        case .zero: 0; case .quarter: 0.25; case .half: 0.5
        case .threeQuarter: 0.75; case .one: 1
        }
    }
    public var pixelFractionThreshold: Double { stops / 10 }
    public static func fromRaw(_ value: Int) -> Self {
        Self(rawValue: value) ?? (value > 10 ? .one : .zero)
    }
    public init(from decoder: any Decoder) throws {
        self = Self.fromRaw(try decoder.singleValueContainer().decode(Int.self))
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Local presentation correction; sampling and delivered source pixels are unchanged.
public enum MonitorDesqueezePreset: String, CaseIterable, Codable, Sendable {
    case x11 = "1.1×"
    case x12 = "1.2×"
    case x125 = "1.25×"
    case x133 = "1.33×"
    case x15 = "1.5×"
    case x16 = "1.6×"
    case x18 = "1.8×"
    case x2 = "2.0×"
    public var factor: Double {
        switch self {
        case .x11: 1.1; case .x12: 1.2; case .x125: 1.25; case .x133: 1.33
        case .x15: 1.5; case .x16: 1.6; case .x18: 1.8; case .x2: 2
        }
    }
    public static func matching(_ factor: Double) -> Self? {
        allCases.first { abs($0.factor - factor) < 0.005 }
    }
}

public enum MonitorDesqueezeDirection: String, CaseIterable, Sendable {
    case horizontal = "Horizontal"
    case vertical = "Vertical"
}

public enum MonitorAnamorphicDesqueeze {
    public static let factorRange = 1.0...2.0
    public static let factorStep = 0.01
    public static func snap(_ value: Double) -> Double {
        let finite = value.isFinite ? value : 1.33
        return (min(2, max(1, finite)) * 100 + 0.000_000_1).rounded() / 100
    }
    public static func label(_ value: Double) -> String {
        String(format: "%.2f×", locale: Locale(identifier: "en_US_POSIX"), snap(value))
    }
    public static func aspect(
        sourceAspect: Double?, enabled: Bool, factor: Double,
        direction: MonitorDesqueezeDirection
    ) -> Double? {
        guard let sourceAspect, sourceAspect.isFinite, sourceAspect > 0 else { return nil }
        guard enabled else { return sourceAspect }
        let correction = snap(factor)
        return direction == .horizontal ? sourceAspect * correction : sourceAspect / correction
    }
}
