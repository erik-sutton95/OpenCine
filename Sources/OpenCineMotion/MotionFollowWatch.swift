import Foundation

/// Notices a gimbal that takes targets and stays where it is. The target leads the measured pose, so
/// a gap that lasts while the pose does not change means nothing is following.
public struct MotionFollowWatch: Equatable, Sendable {
    /// How long the pose may stand still while the target is away from it.
    public static let window: TimeInterval = 1.5
    /// Below this gap the operator has not turned far enough to judge. It also covers a pose that
    /// settles beside its target.
    public static let gapDeg = 8.0
    /// Travel that counts as following.
    public static let travelDeg = 1.0

    private var anchor: (pose: GimbalWaypoint, since: TimeInterval)?
    private var looked = 0.0

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.anchor?.pose == b.anchor?.pose && a.anchor?.since == b.anchor?.since && a.looked == b.looked
    }

    /// True once `live` has not moved for `window` while `target` stayed away from it.
    public mutating func stalled(target: GimbalWaypoint?, live: GimbalWaypoint, at time: TimeInterval) -> Bool {
        looked = time
        guard let target, GimbalPath.angularDistance(live, target) >= Self.gapDeg else {
            anchor = nil
            return false
        }
        guard let anchor, GimbalPath.angularDistance(anchor.pose, live) < Self.travelDeg else {
            anchor = (live, time)
            return false
        }
        return time - anchor.since >= Self.window
    }

    /// True when `live` has not moved since the gap opened. `TeachRepeat` gives up on a wide gap before
    /// `window` is over. This tells a gimbal that stands still from one that lags.
    public func standsStill(_ live: GimbalWaypoint, at time: TimeInterval) -> Bool {
        guard let anchor, GimbalPath.angularDistance(anchor.pose, live) < Self.travelDeg else { return false }
        return time - anchor.since >= 0.1 && time - looked <= 0.3
    }
}
