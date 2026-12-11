import Foundation

/// A picture's quarter turn, clockwise, as the monitor draws it (#468). Live view turns the
/// whole picture stack by it, so tap focus, punch-in and the guides follow the turn; playback's
/// ROT button turns a clip that carries no rotation flag upright.
///
/// Kotlin twin: `MonitorQuarterTurn` in `media`, same names.
public enum MonitorQuarterTurn: Int, CaseIterable, Sendable {
    case upright = 0
    case clockwise = 90
    case upsideDown = 180
    case counterClockwise = 270

    /// Degrees clockwise, 0 to 270 (SwiftUI `rotationEffect`, Compose `rotationZ`).
    public var degreesClockwise: Double { Double(rawValue) }

    /// The nearest quarter turn to `degrees` clockwise, of any sign or size (-90 is 270).
    public init(degreesClockwise degrees: Double) {
        guard degrees.isFinite else {
            self = .upright
            return
        }
        let quarters = Int((degrees / 90).rounded().truncatingRemainder(dividingBy: 4))
        self = Self(rawValue: ((quarters + 4) % 4) * 90) ?? .upright
    }

    /// The picture lies on its side, so its frame swaps width and height.
    public var isSideways: Bool { self == .clockwise || self == .counterClockwise }

    /// A further 90 degrees clockwise, back to upright after 270.
    public var next: Self { Self(rawValue: (rawValue + 90) % 360) ?? .upright }

    /// The drawn width over height for a source of `aspect`.
    public func displayAspect(_ aspect: Double) -> Double {
        guard isSideways, aspect.isFinite, aspect > 0 else { return aspect }
        return 1 / aspect
    }

    /// A screen-space offset (y down) in the turned picture's own axes, for a host that pans its
    /// picture inside the turn.
    public func sourceOffset(x: Double, y: Double) -> (x: Double, y: Double) {
        switch self {
        case .upright: (x, y)
        case .clockwise: (y, -x)
        case .upsideDown: (-x, -y)
        case .counterClockwise: (-y, x)
        }
    }

    /// "0°", "90°", "180°" or "270°".
    public var label: String { "\(rawValue)°" }

    public var spokenValue: String {
        switch self {
        case .upright: "Upright"
        case .clockwise: "Turned 90 degrees clockwise"
        case .upsideDown: "Upside down"
        case .counterClockwise: "Turned 90 degrees counterclockwise"
        }
    }
}

/// The live picture's rotation (#468). Auto follows the camera's orientation report; a fixed turn
/// holds the picture there whatever the camera says, which also gives FLIP (180) for an inverted
/// rig. The report gets unreliable with the lens near straight up or down, and a picture that
/// flips mid-take is the surprise to avoid, so Auto stays the default and the operator can hold.
///
/// Kotlin twin: `MonitorRotationOverride` in `media`, same names and stored values.
public enum MonitorRotationOverride: String, CaseIterable, Sendable {
    case auto
    case upright
    case clockwise
    case upsideDown
    case counterClockwise

    public init(turn: MonitorQuarterTurn?) {
        switch turn {
        case nil: self = .auto
        case .upright: self = .upright
        case .clockwise: self = .clockwise
        case .upsideDown: self = .upsideDown
        case .counterClockwise: self = .counterClockwise
        }
    }

    /// The held turn, or nil for Auto.
    public var turn: MonitorQuarterTurn? {
        switch self {
        case .auto: nil
        case .upright: .upright
        case .clockwise: .clockwise
        case .upsideDown: .upsideDown
        case .counterClockwise: .counterClockwise
        }
    }

    /// The turn to draw when the camera's own report asks for `auto`.
    public func resolved(auto: MonitorQuarterTurn) -> MonitorQuarterTurn { turn ?? auto }

    /// One tap of the tray chip: Auto, then 0, 90, 180 and 270 degrees, then Auto again.
    public var next: Self {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    /// "AUTO", or the held angle.
    public var label: String { turn?.label ?? "AUTO" }

    public var spokenValue: String {
        switch self {
        case .auto: "Auto, follows the camera"
        case .upright: "Held at 0 degrees"
        case .clockwise: "Held at 90 degrees"
        case .upsideDown: "Held at 180 degrees, flipped for an inverted rig"
        case .counterClockwise: "Held at 270 degrees"
        }
    }
}
