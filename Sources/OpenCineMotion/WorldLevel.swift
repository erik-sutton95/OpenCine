import Foundation

/// Camera attitude against gravity. The attitude is a unit quaternion that maps world to
/// camera (camera x forward, y up; world gravity -y); the integration decodes it from its own
/// report. Heading is free and unused.
public enum WorldLevel {
    /// Unit gravity (down) in the camera frame.
    public static func gravity(_ q: HeadTrack.Quat) -> (x: Double, y: Double, z: Double) {
        q.rotate((0, -1, 0))
    }

    /// Unit gravity in the camera frame from a camera's own roll and look-up tilt, in degrees: the
    /// inverse of `LevelReading`'s gauges, for a body that reports angles (a body's own virtual horizon)
    /// rather than an attitude. Kotlin twin: `WorldLevel.gravity(rollDeg, tiltDeg)`.
    public static func gravity(rollDeg: Double, tiltDeg: Double) -> (x: Double, y: Double, z: Double) {
        let roll = rollDeg * .pi / 180
        let tilt = tiltDeg * .pi / 180
        return (-sin(tilt), -cos(tilt) * cos(roll), cos(tilt) * sin(roll))
    }

    static func deg(_ r: Double) -> Double { r * 180 / .pi }
    static func asinDeg(_ v: Double) -> Double { deg(asin(min(1, max(-1, v)))) }
}

/// Smoothed world level for the LEVEL assist and the Double-tap Level snap.
public struct LevelReading: Sendable, Equatable {
    public enum Mode: Sendable, Equatable {
        case unavailable
        /// Picture roll and look-up tilt from the horizon, degrees.
        case gauges(rollDeg: Double, tiltDeg: Double)
        /// Offset of the lens from plumb in picture axes (x right, y up), degrees.
        case bubble(xDeg: Double, yDeg: Double)
    }

    public static let staleAfter: TimeInterval = 1.0
    /// About 10 Hz, with room for report jitter.
    public static let minInterval: TimeInterval = 0.08
    public static let smoothing = 0.3
    public static let bubbleEnterDeg = 65.0
    public static let bubbleExitDeg = 60.0

    private var g: (x: Double, y: Double, z: Double)?
    private var acceptedAt: TimeInterval = -.infinity
    private var bubble = false

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.acceptedAt == b.acceptedAt && a.bubble == b.bubble && a.g?.x == b.g?.x
            && a.g?.y == b.g?.y && a.g?.z == b.g?.z
    }

    public mutating func ingest(attitude q: HeadTrack.Quat, now: TimeInterval) {
        ingest(gravity: WorldLevel.gravity(q), now: now)
    }

    /// A camera that reports its own roll and look-up tilt in degrees (a body's own virtual horizon)
    /// takes the same smoothing, bubble and hysteresis as a gimbal attitude (issue #467).
    /// Non-finite angles are ignored.
    public mutating func ingest(rollDeg: Double, tiltDeg: Double, now: TimeInterval) {
        guard rollDeg.isFinite, tiltDeg.isFinite else { return }
        ingest(gravity: WorldLevel.gravity(rollDeg: rollDeg, tiltDeg: tiltDeg), now: now)
    }

    private mutating func ingest(gravity sample: (x: Double, y: Double, z: Double), now: TimeInterval) {
        guard now.isFinite else { return }
        // After a gap, start over: pre-gap gravity must not bleed into a new pose.
        if now - acceptedAt > Self.staleAfter {
            g = nil
            bubble = false
        }
        if let prev = g {
            guard now - acceptedAt >= Self.minInterval else { return }
            let k = Self.smoothing
            let x = prev.x * (1 - k) + sample.x * k
            let y = prev.y * (1 - k) + sample.y * k
            let z = prev.z * (1 - k) + sample.z * k
            let n = (x * x + y * y + z * z).squareRoot()
            g = n > 0 ? (x / n, y / n, z / n) : sample
        } else {
            g = sample
        }
        acceptedAt = now
        let tilt = abs(Self.tilt(g!))
        bubble = bubble ? tilt >= Self.bubbleExitDeg : tilt >= Self.bubbleEnterDeg
    }

    /// Smoothed look-up tilt, or `nil` when stale.
    public func tiltDeg(now: TimeInterval) -> Double? {
        guard let g, now - acceptedAt <= Self.staleAfter else { return nil }
        return Self.tilt(g)
    }

    /// Signed pitch-plane angle, look-up positive, unfolded past ±90° (lens past
    /// nadir reads −92, not −88). The snap plans and judges on this; `nil` when stale.
    public func pitchDeg(now: TimeInterval) -> Double? {
        guard let g, now - acceptedAt <= Self.staleAfter else { return nil }
        return WorldLevel.deg(atan2(-g.x, -g.y))
    }

    /// `viewFlip`: the camera's pan inversion XOR MIRROR (picture-relative, like the stick), so
    /// readings follow the picture.
    public func mode(now: TimeInterval, viewFlip: Bool) -> Mode {
        guard let g, now - acceptedAt <= Self.staleAfter else { return .unavailable }
        let side = viewFlip ? -1.0 : 1.0
        if bubble {
            return .bubble(xDeg: side * -WorldLevel.asinDeg(g.z), yDeg: -WorldLevel.asinDeg(g.y))
        }
        return .gauges(rollDeg: side * WorldLevel.deg(atan2(g.z, -g.y)), tiltDeg: Self.tilt(g))
    }

    static func tilt(_ g: (x: Double, y: Double, z: Double)) -> Double {
        -WorldLevel.asinDeg(g.x)
    }
}

public enum WorldLevelTarget: Sendable, Equatable {
    case horizon, plumbDown, plumbUp

    public var tiltDeg: Double {
        switch self {
        case .horizon: 0
        case .plumbDown: -90
        case .plumbUp: 90
        }
    }

    public static func nearest(tiltDeg: Double) -> Self {
        if abs(tiltDeg) < 45 { return .horizon }
        return tiltDeg < 0 ? .plumbDown : .plumbUp
    }

    public var successNote: String {
        switch self {
        case .horizon: "Leveled to world"
        case .plumbDown: "Leveled top-down"
        case .plumbUp: "Leveled straight up"
        }
    }
}

/// One-shot timed move to the nearest world target, judged on the smoothed world tilt.
/// Roll is not commanded.
public struct WorldLevelSnap: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case pending
        case arrived
        /// Judged more than `LevelReading.staleAfter` past the deadline (attitude
        /// stopped mid-move): drop silently, never a late toast or stop.
        case expired
        /// Remaining error to 0.1°, or `nil` when the reading went stale.
        case failed(errorDeg: Double?)
    }

    public static let toleranceDeg = 0.5
    public static let settleGrace: TimeInterval = 1.5
    public static let noLevelData = "No level data"
    public static let fpvRollNote = " · roll follows the handle in FPV"
    /// No live native pitch, or yaw in the unreachable pan gap.
    public static let unreachableNote = "Couldn't level from this pose"

    public let target: WorldLevelTarget
    public let deadline: TimeInterval

    /// 0.1 s per 2°, clamped 0.5…3.0 s on the 0.1 s wire grid.
    public static func duration(distanceDeg: Double) -> TimeInterval {
        min(3.0, max(0.5, (abs(distanceDeg) * 0.5).rounded() / 10))
    }

    public init(target: WorldLevelTarget, deadline: TimeInterval) {
        self.target = target
        self.deadline = deadline
    }

    /// The timed move from `pose` to the nearest world target: the native pitch goal and the
    /// move duration. Native pitch moves opposite to look-up tilt (`native = 180 - tilt`), so
    /// the live native reading plus the world error gives the goal. `nil` without a native pitch.
    public static func move(tiltDeg: Double, pose: GimbalWaypoint)
        -> (target: WorldLevelTarget, nativePitchDeg: Double, duration: TimeInterval)?
    {
        guard tiltDeg.isFinite, let native = pose.nativePitchDeg, native.isFinite else { return nil }
        let target = WorldLevelTarget.nearest(tiltDeg: tiltDeg)
        let error = target.tiltDeg - tiltDeg
        var goal = native - error
        while goal > 180 { goal -= 360 }
        while goal < -180 { goal += 360 }
        return (target, goal, duration(distanceDeg: error))
    }

    /// `tiltDeg` is the unfolded `LevelReading.pitchDeg`.
    public func evaluate(tiltDeg: Double?, now: TimeInterval) -> Outcome {
        if now - deadline > LevelReading.staleAfter { return .expired }
        guard let tiltDeg else { return .failed(errorDeg: nil) }
        let error = abs(tiltDeg - target.tiltDeg)
        if error <= Self.toleranceDeg { return .arrived }
        return now >= deadline ? .failed(errorDeg: (error * 10).rounded() / 10) : .pending
    }

    public static func failureNote(errorDeg: Double?) -> String {
        guard let errorDeg else { return noLevelData }
        return String(format: "Couldn't level: %.1f° off", errorDeg)
    }
}
