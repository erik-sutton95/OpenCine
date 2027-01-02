package com.opencapture.opencine.motion

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos

/** A lasting refusal from the camera, with a diagnostic reason and a note for the operator. */
public data class HeadTrackStop(public val reason: String, public val note: String)

/** Project an unbounded look onto the service's single reachable pan arc and tilt range. */
public fun MotionBounds.project(lookRight: Double, lookUp: Double, yaw0: Double, pitch0: Double): Pair<Double, Double> =
    (yaw0 + lookRight).coerceIn(pan) to (pitch0 + lookUp).coerceIn(tilt)

/** One shared forward mapped to absolute gimbal angles. All times are monotonic seconds. */
public class HeadTrackNative(public val bounds: MotionBounds) {
    public companion object {
        public const val commandDuration: Double = 0.1
        public const val maxHeadSampleAge: Double = 0.2
        public const val maxTargetDistance: Double = 45.0

        /** Pan follows the full reachable arc. Only native tilt can take the short way around. */
        public fun admits(target: GimbalWaypoint, from: GimbalWaypoint): Boolean =
            GimbalPath.angularDistance(from, target) <= maxTargetDistance

        public fun headSampleIsFresh(measuredAt: Double?, now: Double): Boolean =
            measuredAt != null && measuredAt.isFinite() && now.isFinite() &&
                now >= measuredAt && now <= measuredAt + maxHeadSampleAge
    }

    public var origin: GimbalWaypoint? = null
        private set
    public var lastTarget: GimbalWaypoint? = null
        private set
    public val isCentered: Boolean get() = origin != null

    private var lookRight = 0.0
    private var previousAzimuth: Double? = 0.0
    private var lookUp = 0.0

    public fun reset() {
        origin = null
        lastTarget = null
        lookRight = 0.0
        previousAzimuth = 0.0
        lookUp = 0.0
    }

    public fun center(
        pose: GimbalWaypoint?,
        gyroLookRight: Double = 0.0,
        gyroLookUp: Double = 0.0,
        gyroYaw: Double = 0.0,
    ): HeadTrack.CenterResult {
        if (pose == null || pose !in bounds || !pose.zoom.isFinite() ||
            pose.nativePitchDeg == null || pose.nativePitchDeg !in -180.0..180.0
        ) return HeadTrack.CenterResult.WAITING_FOR_GIMBAL
        val speed = HeadTrack.gyroMagnitude(gyroLookRight, gyroLookUp, gyroYaw)
        if (!speed.isFinite() || speed >= HeadTrack.calibrateStillRadPerSec) return HeadTrack.CenterResult.WAITING_FOR_STILL
        reset()
        origin = pose
        lastTarget = pose
        return HeadTrack.CenterResult.CENTERED
    }

    public fun target(lookRightDeg: Double, lookUpDeg: Double): GimbalWaypoint? {
        val start = origin ?: return null
        val native = start.nativePitchDeg ?: return null
        if (!lookRightDeg.isFinite() || !lookUpDeg.isFinite()) return null

        // Near a vertical nose the azimuth is undefined. Resume on the new meridian only
        // after leaving the wider hold band, even if a sample gap skipped the pole entirely.
        val horizontal = abs(cos(lookUpDeg * PI / 180.0))
        val previous = previousAzimuth
        if (horizontal < (if (previous == null) 0.15 else 0.1)) {
            previousAzimuth = null
        } else {
            if (previous != null) {
                val delta = HeadTrack.wrapDeg(lookRightDeg - previous)
                val overPole = 180.0 - abs(lookUp + lookUpDeg)
                if (abs(delta) <= 90.0 || overPole > maxTargetDistance) lookRight += delta
            }
            previousAzimuth = lookRightDeg
        }
        lookUp = HeadTrack.unwrap(lookUpDeg, lookUp)
        val (yaw, pitch) = bounds.project(lookRight, lookUp, start.yawDeg, start.pitchDeg)
        // Keep native pitch continuous around the origin. Only the integration folds it for the wire.
        return GimbalWaypoint(yaw, pitch, start.zoom, native - (pitch - start.pitchDeg)).also { lastTarget = it }
    }
}

/** One sensor subscription. Callbacks queued before disable cannot enter a later run. */
public class HeadTrackNativeSampleGate {
    private var generation = 0L
    private var active = false

    public fun begin(): Long {
        active = true
        return ++generation
    }

    public fun invalidate() {
        active = false
        generation++
    }

    public fun isCurrent(token: Long): Boolean = active && token == generation

    public fun accepts(token: Long, measuredAt: Double, now: Double): Boolean =
        isCurrent(token) && HeadTrackNative.headSampleIsFresh(measuredAt, now)
}
