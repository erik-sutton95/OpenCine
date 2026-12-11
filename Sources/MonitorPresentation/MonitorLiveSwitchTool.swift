import Foundation
import OpenCineMedia

/// The live tray's operator switches beside the view assists (#474): Touch AF (`AF`) turns
/// tap-to-focus on the picture on and off, and the rotation lock (`ROT`) holds the screen's turn
/// without locking any control. The picture turn (`TURN`, #468) steps the live picture's rotation
/// override: Auto, then 0, 90, 180 and 270 degrees, and reads the held angle while lit. None is a
/// `MonitorAssistTool`: each joins the tray only where its host offers it, with no options.
///
/// Kotlin twin: `MonitorLiveSwitchTool` in `monitor-ui`, same names.
public enum MonitorLiveSwitchTool: String, CaseIterable, Sendable, Identifiable {
    case touchFocus = "AF"
    case rotationLock = "ROT"
    case pictureTurn = "TURN"

    public var id: String { rawValue }
    public var chipLabel: String { rawValue }

    public init?(id: String) { self.init(rawValue: id) }

    public var title: String {
        switch self {
        case .touchFocus: "Touch AF"
        case .rotationLock: "Rotation Lock"
        case .pictureTurn: "Picture Rotation"
        }
    }

    /// The TURN chip's text: TURN while the picture follows the camera, else the held angle.
    public static func turnLabel(_ rotation: MonitorRotationOverride) -> String {
        rotation.turn?.label ?? pictureTurn.chipLabel
    }

    /// What the switch does now, read after its title. TURN reads its override's own value.
    public func spokenValue(on: Bool) -> String {
        switch self {
        case .touchFocus: on ? "On, tapping the picture moves focus" : "Off, the picture ignores focus taps"
        case .rotationLock: on ? "On, the screen keeps its rotation" : "Off, the screen turns with the device"
        case .pictureTurn: on ? "Held" : MonitorRotationOverride.auto.spokenValue
        }
    }

    public var accessibilityIdentifier: String {
        switch self {
        case .touchFocus: "monitor.tool.touchFocus"
        case .rotationLock: "monitor.tool.rotationLock"
        case .pictureTurn: "monitor.tool.pictureTurn"
        }
    }

    /// The tray's switches, in order: AF where the app stores the Touch AF switch, ROT where the
    /// screen can hold its turn (never a desktop window), TURN where the app stores the picture's
    /// rotation override.
    public static func offered(touchFocus: Bool, rotationLock: Bool, pictureTurn: Bool = false) -> [Self] {
        (touchFocus ? [.touchFocus] : []) + (rotationLock ? [.rotationLock] : [])
            + (pictureTurn ? [.pictureTurn] : [])
    }
}
