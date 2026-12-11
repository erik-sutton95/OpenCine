import Foundation

/// The live tray's operator switches beside the view assists (#474): Touch AF (`AF`) turns
/// tap-to-focus on the picture on and off, and the rotation lock (`ROT`) holds the screen's turn
/// without locking any control. Neither is a `MonitorAssistTool`: each joins the tray only where
/// its host offers it, lit while on, with no options.
///
/// Kotlin twin: `MonitorLiveSwitchTool` in `monitor-ui`, same names.
public enum MonitorLiveSwitchTool: String, CaseIterable, Sendable, Identifiable {
    case touchFocus = "AF"
    case rotationLock = "ROT"

    public var id: String { rawValue }
    public var chipLabel: String { rawValue }

    public init?(id: String) { self.init(rawValue: id) }

    public var title: String {
        switch self {
        case .touchFocus: "Touch AF"
        case .rotationLock: "Rotation Lock"
        }
    }

    /// What the switch does now, read after its title.
    public func spokenValue(on: Bool) -> String {
        switch self {
        case .touchFocus: on ? "On, tapping the picture moves focus" : "Off, the picture ignores focus taps"
        case .rotationLock: on ? "On, the screen keeps its rotation" : "Off, the screen turns with the device"
        }
    }

    public var accessibilityIdentifier: String {
        switch self {
        case .touchFocus: "monitor.tool.touchFocus"
        case .rotationLock: "monitor.tool.rotationLock"
        }
    }

    /// The tray's switches, in order: AF where the app stores the Touch AF switch, ROT where the
    /// screen can hold its turn (never a desktop window).
    public static func offered(touchFocus: Bool, rotationLock: Bool) -> [Self] {
        (touchFocus ? [.touchFocus] : []) + (rotationLock ? [.rotationLock] : [])
    }
}
