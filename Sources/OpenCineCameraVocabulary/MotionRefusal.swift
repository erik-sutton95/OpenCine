/// Why phone steering or a saved path cannot start, or why a run stopped by itself. Each case names
/// one thing the operator can act on. The motion panel owns the words.
public enum MotionRefusal: Hashable, Sendable {
    /// No running live view, or a recovery or a locked screen owns the session.
    case liveView
    /// Angle targets are not safe in this gimbal mode. Follow is.
    case mode(GimbalMode)
    /// The camera reports a gimbal mode the app does not know.
    case unknownMode
    /// The app changed the mode and the camera has not reported it yet.
    case modeUnconfirmed
    /// The camera was asked for Follow and did not report it.
    case followNotConfirmed
    /// The gimbal report has a layout the app cannot read as a position.
    case unknownPose
    /// No recent gimbal position.
    case noPose
    /// The gimbal is outside the range the phone can drive.
    case pastReach
    /// Subject tracking drives the gimbal.
    case subjectTracking
    /// The stick or a waypoint move drives the gimbal.
    case otherMove
    /// A camera turn has not settled.
    case turning
    /// A zoom command is still running.
    case zooming
    /// Targets went out and the reported position did not change.
    case notFollowing

    /// Follow is the way out, so the panel offers it.
    public var offersFollow: Bool {
        switch self {
        case .mode, .unknownMode, .followNotConfirmed: true
        default: false
        }
    }

    /// Short diagnostics token, for example `mode=FPV`.
    public var token: String {
        switch self {
        case .mode(let mode): "mode=\(mode.label)"
        default: "\(self)"
        }
    }
}
