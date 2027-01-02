import Foundation

/// Shared-forward head lock mapped directly to camera-native angular targets.
/// The 100 ms native horizon is independent of programmed-path speed limits.
/// Every target lies inside `bounds`, the reach the motion service declared. Native pitch
/// targets are continuous around the calibration pose; the integration folds them into the
/// camera's wire range.
public struct HeadTrackNative: Equatable, Sendable {
    public static let commandDuration: TimeInterval = 0.1
    public static let maxHeadSampleAge: TimeInterval = 0.2
    // A discontinuity guard for a single target, independent of total tracking reach.
    private static let maxTargetDistance = 45.0
    public let bounds: MotionBounds
    public private(set) var origin: GimbalWaypoint?
    public private(set) var lastTarget: GimbalWaypoint?
    private var lookRight = 0.0
    private var previousAzimuth: Double? = 0
    private var lookUp = 0.0

    public init(bounds: MotionBounds) { self.bounds = bounds }

    public var isCentered: Bool { origin != nil }

    public mutating func reset() {
        origin = nil
        lastTarget = nil
        lookRight = 0
        previousAzimuth = 0
        lookUp = 0
    }

    /// Refuse a discontinuity before a 100 ms absolute command. Use the actual pan arc
    /// and the short native tilt distance across its wrap, even for an in-bounds target.
    package static func admits(_ target: GimbalWaypoint, from live: GimbalWaypoint) -> Bool {
        GimbalPath.angularDistance(live, target) <= maxTargetDistance
    }

    public static func headSampleIsFresh(measuredAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let measuredAt, measuredAt.isFinite, now.isFinite else { return false }
        let age = now - measuredAt
        return age >= 0 && age <= maxHeadSampleAge
    }

    public mutating func center(
        pose: GimbalWaypoint?, gyroLookRight: Double = 0,
        gyroLookUp: Double = 0, gyroYaw: Double = 0
    ) -> HeadTrack.CenterResult {
        guard let pose, let nativePitch = pose.nativePitchDeg,
            pose.yawDeg.isFinite, pose.pitchDeg.isFinite, pose.zoom.isFinite,
            nativePitch.isFinite, (-180...180).contains(nativePitch), pose == pose.clamped(to: bounds)
        else { return .waitingForGimbal }
        guard gyroLookRight.isFinite, gyroLookUp.isFinite, gyroYaw.isFinite,
            HeadTrack.gyroMagnitude(lookRight: gyroLookRight, lookUp: gyroLookUp, yaw: gyroYaw)
                < HeadTrack.calibrateStillRadPerSec
        else { return .waitingForStill }
        origin = pose
        lastTarget = pose
        lookRight = 0
        previousAzimuth = 0
        lookUp = 0
        return .centered
    }

    public mutating func target(lookRightDeg: Double, lookUpDeg: Double) -> GimbalWaypoint? {
        guard let origin, let nativePitch = origin.nativePitchDeg,
            lookRightDeg.isFinite, lookUpDeg.isFinite else { return nil }
        // The nose's horizontal projection vanishes at either pole. Use the same
        // hysteresis as phone steering, then measure deltas from the new meridian.
        let horizontal = abs(cos(lookUpDeg * .pi / 180))
        if horizontal < (previousAzimuth == nil ? 0.15 : 0.1) {
            previousAzimuth = nil
        } else {
            if let previousAzimuth {
                let delta = HeadTrack.wrapDeg(lookRightDeg - previousAzimuth)
                // A gap can straddle the entire hold band. If the projection reverses
                // within one step over a pole, rebase on this sample as well.
                let overPole = 180 - abs(lookUp + lookUpDeg)
                if abs(delta) <= 90 || overPole > Self.maxTargetDistance { lookRight += delta }
            }
            previousAzimuth = lookRightDeg
        }
        lookUp = HeadTrack.unwrap(lookUpDeg, previous: lookUp)
        let projected = bounds.project(
            lookRight: lookRight, lookUp: lookUp, yaw0: origin.yawDeg, pitch0: origin.pitchDeg)
        // Native pitch falls 1° per 1° of look-up tilt. The target stays continuous around the
        // calibration point and is never wrapped across ±180° to the far side (a +174° point
        // looking down 9° is +183°, not −177°). The offset is bounded by the tilt projection.
        let point = GimbalWaypoint(
            yawDeg: projected.yaw, pitchDeg: projected.pitch, zoom: origin.zoom,
            nativePitchDeg: nativePitch - (projected.pitch - origin.pitchDeg))
        lastTarget = point
        return point
    }
}

/// A lasting reason the gimbal cannot follow the head, such as a gimbal mode head tracking does
/// not drive or a pose past the reach. The head-track bridge stops tracking and shows `note` once
/// instead of retrying every sample.
public struct HeadTrackStop: Equatable, Sendable {
    /// Short diagnostics token, for example `mode=FPV` or `pastReach`.
    public var reason: String
    /// What the operator sees.
    public var note: String

    public init(reason: String, note: String) {
        self.reason = reason
        self.note = note
    }
}

/// Fences queued motion callbacks across stop/start and rejects old measurements.
public struct HeadTrackNativeSampleGate: Equatable, Sendable {
    private var generation: UInt64 = 0
    private var active = false

    public init() {}

    public mutating func begin() -> UInt64 {
        generation &+= 1
        active = true
        return generation
    }

    public mutating func invalidate() {
        generation &+= 1
        active = false
    }

    public func isCurrent(_ token: UInt64) -> Bool { active && token == generation }

    public func accepts(_ token: UInt64, measuredAt: TimeInterval, now: TimeInterval) -> Bool {
        isCurrent(token) && HeadTrackNative.headSampleIsFresh(measuredAt: measuredAt, now: now)
    }
}
