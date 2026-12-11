import Foundation

public enum MonitorGuideFamily: String, CaseIterable, Codable, Sendable, Identifiable {
    case film = "Film"
    case social = "Social"
    public var id: String { rawValue }
}

public enum MonitorGuideAspect: String, CaseIterable, Identifiable, Codable, Sendable {
    case cinema276 = "2.76:1"
    case cinema = "2.39:1"
    case cinema235 = "2.35:1"
    case twoK = "2.00:1"
    case wide = "1.85:1"
    case hd = "16:9"
    case euro = "1.66:1"
    /// The full-frame stills shape, for a shoot that also protects stills or print crops.
    case threeTwo = "3:2"
    case imax = "1.43:1"
    case academy = "4:3"
    case vertical = "9:16"
    case social = "4:5"
    case square = "1:1"
    case portrait = "2:3"
    case feed = "1.91:1"
    /// The operator's own ratio (`MonitorGuideStyle.customRatio`). The menus offer it only when
    /// the host supplies that ratio, so it is not in `ratios(for:)`.
    case custom = "Custom"

    public var id: String { rawValue }

    /// The width over height. `custom` reads the standard custom ratio; draw it with
    /// `aspectRatio(custom:)`.
    public var aspectRatio: Double { aspectRatio(custom: MonitorGuideCustomRatio.standard) }

    public func aspectRatio(custom: Double) -> Double {
        if self == .custom { return MonitorGuideCustomRatio.clamped(custom) }
        let parts = rawValue.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, parts[1] > 0 else { return 1 }
        return parts[0] / parts[1]
    }

    /// The tag drawn on the frame line: the ratio itself, and `custom` as its value ("1.90:1").
    public func label(custom: Double) -> String {
        self == .custom ? MonitorGuideCustomRatio.label(custom) : rawValue
    }

    /// The short form on the GUIDES chip: "2.39", "16:9", "1.90".
    public func shortLabel(custom: Double) -> String {
        let full = label(custom: custom)
        return full.hasSuffix(":1") ? String(full.dropLast(2)) : full
    }

    public static func ratios(for family: MonitorGuideFamily) -> [MonitorGuideAspect] {
        switch family {
        case .film: [.cinema276, .cinema, .cinema235, .twoK, .wide, .hd, .euro, .threeTwo, .imax, .academy]
        case .social: [.vertical, .social, .square, .portrait, .hd, .feed]
        }
    }

    /// The taking frame: the last chosen ratio while it draws (or before any draws), otherwise the
    /// widest ratio still selected.
    public static func primary(last: MonitorGuideAspect, selected: Set<MonitorGuideAspect>, custom: Double)
        -> MonitorGuideAspect
    {
        if selected.isEmpty || selected.contains(last) { return last }
        return selected.max {
            ($0.aspectRatio(custom: custom), $0.rawValue) < ($1.aspectRatio(custom: custom), $1.rawValue)
        } ?? last
    }

    /// The GUIDES chip badge: the primary (last chosen) ratio, and how many more draw with it.
    public static func chipLabel(primary: MonitorGuideAspect, selected: Set<MonitorGuideAspect>, custom: Double)
        -> String
    {
        let others = selected.subtracting([primary]).count
        let lead = primary.shortLabel(custom: custom)
        return others == 0 ? lead : "\(lead)+\(others)"
    }
}

/// A custom frame ratio typed as w:h ("2.2:1", "37:20") or a decimal ("1.9"), from 0.25 to 4.0.
/// Mirrors Kotlin `MonitorGuideCustomRatio`.
public enum MonitorGuideCustomRatio {
    public static let range: ClosedRange<Double> = 0.25...4.0
    public static let standard = 1.90
    public static let help = "Type w:h or a decimal, from 0.25 to 4.0."

    /// The ratio `text` names, or nil when it is not a number, not a ratio, or out of range.
    public static func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let value: Double?
        switch parts.count {
        case 1: value = Double(parts[0])
        case 2:
            guard let width = Double(parts[0]), let height = Double(parts[1]), height > 0 else { return nil }
            value = width / height
        default: value = nil
        }
        guard let value, value.isFinite, range.contains(value) else { return nil }
        return (value * 100).rounded() / 100
    }

    public static func clamped(_ ratio: Double) -> Double {
        guard ratio.isFinite else { return standard }
        return min(max(ratio, range.lowerBound), range.upperBound)
    }

    public static func label(_ ratio: Double) -> String {
        String(format: "%.2f:1", locale: Locale(identifier: "en_US_POSIX"), clamped(ratio))
    }
}

/// How the guides draw: one opacity for the grid, crosshair, frame lines and safe areas, the
/// matte's opacity, a scale for every frame line, and the custom ratio. Mirrors Kotlin
/// `MonitorGuideStyle`.
public struct MonitorGuideStyle: Codable, Equatable, Sendable {
    public static let opacitySteps = [100, 75, 50, 25]
    public static let maskOpacitySteps = [25, 50, 75, 100]
    public static let frameScaleSteps = [100, 95, 90, 85, 80, 75, 70]
    public static let standardOpacity = 100
    /// A mid step: a solid matte hides what is about to enter frame, a faint one reads as none.
    public static let standardMaskOpacity = 50
    public static let standardFrameScale = 100
    public static let standard = MonitorGuideStyle()
    public static let opacityHelp = "Fades the grid, crosshair, frame lines and safe areas together."
    public static let maskOpacityHelp = "How dark the picture outside the frame lines turns."
    public static let frameScaleHelp = "Shrinks every frame line about the centre, for stabilization or extraction margins."

    public private(set) var opacity: Int
    public private(set) var maskOpacity: Int
    public private(set) var frameScale: Int
    public private(set) var customRatio: Double

    public init(
        opacity: Int = standardOpacity, maskOpacity: Int = standardMaskOpacity,
        frameScale: Int = standardFrameScale, customRatio: Double = MonitorGuideCustomRatio.standard
    ) {
        self.opacity = Self.nearest(opacity, in: Self.opacitySteps)
        self.maskOpacity = Self.nearest(maskOpacity, in: Self.maskOpacitySteps)
        self.frameScale = Self.nearest(frameScale, in: Self.frameScaleSteps)
        self.customRatio = MonitorGuideCustomRatio.clamped(customRatio)
    }

    /// Saved values snap to the nearest step; a missing field keeps its default.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            opacity: try values.decodeIfPresent(Int.self, forKey: .opacity) ?? Self.standardOpacity,
            maskOpacity: try values.decodeIfPresent(Int.self, forKey: .maskOpacity) ?? Self.standardMaskOpacity,
            frameScale: try values.decodeIfPresent(Int.self, forKey: .frameScale) ?? Self.standardFrameScale,
            customRatio: try values.decodeIfPresent(Double.self, forKey: .customRatio)
                ?? MonitorGuideCustomRatio.standard)
    }

    public mutating func setOpacity(_ percent: Int) { opacity = Self.nearest(percent, in: Self.opacitySteps) }
    public mutating func setMaskOpacity(_ percent: Int) {
        maskOpacity = Self.nearest(percent, in: Self.maskOpacitySteps)
    }
    public mutating func setFrameScale(_ percent: Int) {
        frameScale = Self.nearest(percent, in: Self.frameScaleSteps)
    }
    public mutating func setCustomRatio(_ ratio: Double) { customRatio = MonitorGuideCustomRatio.clamped(ratio) }

    /// A guide's own opacity (the grid's 0.22, the frame lines' 0.85) at this setting.
    public func alpha(_ base: Double) -> Double { base * Double(opacity) / 100 }

    public var maskAlpha: Double { Double(maskOpacity) / 100 }

    /// `frame` shrunk about its centre to the frame scale.
    public func scaled(_ frame: MonitorRect) -> MonitorRect {
        let share = Double(frameScale) / 100
        let width = frame.width * share
        let height = frame.height * share
        return MonitorRect(
            x: frame.x + (frame.width - width) / 2, y: frame.y + (frame.height - height) / 2,
            width: width, height: height)
    }

    public static func label(_ percent: Int) -> String { "\(percent)%" }

    private static func nearest(_ value: Int, in steps: [Int]) -> Int {
        steps.min { abs($0 - value) < abs($1 - value) } ?? steps[0]
    }
}

/// Which selected frame area stays clear when the optional guide mask is enabled.
public enum MonitorGuideMaskPolicy: Equatable, Sendable {
    /// Keep the union of the actual selected frame rectangles clear.
    case union
    /// Keep their bounding rectangle clear, including space between crossing frames.
    case envelope
}

public enum MonitorGridOption: String, CaseIterable, Identifiable, Sendable {
    case thirds = "Thirds"
    case phi = "Phi Grid"
    case diagonal = "Diagonal"

    public var id: String { rawValue }

    /// The 4x4 row. It is a separate switch, not a case, so a host that switches over the
    /// options keeps compiling; the grid menu shows it when the host binds it.
    public static let fourByFourTitle = "4x4"
    public static let fourByFourFractions: [Double] = [0.25, 0.5, 0.75]
}

/// One safe area drawn inside every frame line.
public enum MonitorGuideSafeAreaKind: String, CaseIterable, Identifiable, Sendable {
    case action
    case title

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .action: "Action safe"
        case .title: "Title safe"
        }
    }
    public var help: String {
        switch self {
        case .action:
            "A dashed line inside each frame line. Keep the action inside it to leave room to stabilize or reframe."
        case .title: "A dotted line inside each frame line for text and graphics."
        }
    }
}

/// A safe area that is switched on, with its share of the frame line.
public struct MonitorGuideSafeArea: Equatable, Sendable, Identifiable {
    public let kind: MonitorGuideSafeAreaKind
    public let percent: Int
    public var id: MonitorGuideSafeAreaKind { kind }
    public init(kind: MonitorGuideSafeAreaKind, percent: Int) { self.kind = kind; self.percent = percent }
}

/// Action safe and title safe lines inside each drawn frame line. Each is a centred share of the
/// frame line's width and height, so 90% leaves 5% of the frame clear on every side. Both start
/// off at the SMPTE ST 2046-1 HD values, 93% and 90%. Mirrors Kotlin `MonitorGuideSafeAreas`.
public struct MonitorGuideSafeAreas: Codable, Equatable, Sendable {
    public static let percentRange: ClosedRange<Int> = 50...99
    public static let standardActionPercent = 93
    public static let standardTitlePercent = 90
    /// The SD defaults saved before the HD values. A saved size still equal to its old default
    /// moves to the new one; a size the operator moved stays.
    public static let legacyActionPercent = 90
    public static let legacyTitlePercent = 80
    /// Written with every save, so a migrated size is never migrated twice.
    public static let revision = 2
    public static let standard = MonitorGuideSafeAreas()
    public static let sizeHelp = "Share of the frame line's width and height, from 50% to 99%."

    public private(set) var actionSafe: Bool
    public private(set) var actionPercent: Int
    public private(set) var titleSafe: Bool
    public private(set) var titlePercent: Int

    public init(
        actionSafe: Bool = false, actionPercent: Int = standardActionPercent,
        titleSafe: Bool = false, titlePercent: Int = standardTitlePercent
    ) {
        self.actionSafe = actionSafe; self.actionPercent = Self.clamped(actionPercent)
        self.titleSafe = titleSafe; self.titlePercent = Self.clamped(titlePercent)
    }

    private enum CodingKeys: String, CodingKey {
        case actionSafe, actionPercent, titleSafe, titlePercent, revision
    }

    /// Saved values outside the range clamp; a missing field keeps its default; a size saved
    /// before `revision` 2 that still equals its old default moves to the HD default.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = (try values.decodeIfPresent(Int.self, forKey: .revision) ?? 1) < Self.revision
        var action = try values.decodeIfPresent(Int.self, forKey: .actionPercent) ?? Self.standardActionPercent
        var title = try values.decodeIfPresent(Int.self, forKey: .titlePercent) ?? Self.standardTitlePercent
        if legacy, action == Self.legacyActionPercent { action = Self.standardActionPercent }
        if legacy, title == Self.legacyTitlePercent { title = Self.standardTitlePercent }
        self.init(
            actionSafe: try values.decodeIfPresent(Bool.self, forKey: .actionSafe) ?? false,
            actionPercent: action,
            titleSafe: try values.decodeIfPresent(Bool.self, forKey: .titleSafe) ?? false,
            titlePercent: title)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(actionSafe, forKey: .actionSafe)
        try values.encode(actionPercent, forKey: .actionPercent)
        try values.encode(titleSafe, forKey: .titleSafe)
        try values.encode(titlePercent, forKey: .titlePercent)
        try values.encode(Self.revision, forKey: .revision)
    }

    public func isOn(_ kind: MonitorGuideSafeAreaKind) -> Bool {
        kind == .action ? actionSafe : titleSafe
    }

    public func percent(_ kind: MonitorGuideSafeAreaKind) -> Int {
        kind == .action ? actionPercent : titlePercent
    }

    public mutating func set(_ kind: MonitorGuideSafeAreaKind, on: Bool) {
        if kind == .action { actionSafe = on } else { titleSafe = on }
    }

    public mutating func set(_ kind: MonitorGuideSafeAreaKind, percent: Int) {
        if kind == .action { actionPercent = Self.clamped(percent) } else { titlePercent = Self.clamped(percent) }
    }

    /// The safe areas to draw, action safe first.
    public var drawn: [MonitorGuideSafeArea] {
        MonitorGuideSafeAreaKind.allCases.filter(isOn).map { MonitorGuideSafeArea(kind: $0, percent: percent($0)) }
    }

    public static func label(_ percent: Int) -> String { "\(percent)%" }

    public static func clamped(_ percent: Int) -> Int {
        min(max(percent, percentRange.lowerBound), percentRange.upperBound)
    }

    /// The centred `percent` share of `frame`'s width and height.
    public static func inset(_ frame: MonitorRect, percent: Int) -> MonitorRect {
        let share = Double(clamped(percent)) / 100
        let width = frame.width * share
        let height = frame.height * share
        return MonitorRect(
            x: frame.x + (frame.width - width) / 2, y: frame.y + (frame.height - height) / 2,
            width: width, height: height)
    }
}
