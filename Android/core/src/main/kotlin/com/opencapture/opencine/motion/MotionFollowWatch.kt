package com.opencapture.opencine.motion

/**
 * Notices a gimbal that takes targets and stays where it is. The target leads the measured pose, so
 * a gap that lasts while the pose does not change means nothing is following. Swift twin:
 * MotionFollowWatch.
 */
public class MotionFollowWatch {
    private var pose: GimbalWaypoint? = null
    private var since = 0.0
    private var looked = 0.0

    /** True once [live] has not moved for [WINDOW_SECONDS] while [target] stayed away from it. */
    public fun stalled(target: GimbalWaypoint?, live: GimbalWaypoint, time: Double): Boolean {
        looked = time
        if (target == null || GimbalPath.angularDistance(live, target) < GAP_DEG) {
            pose = null
            return false
        }
        val anchor = pose
        if (anchor == null || GimbalPath.angularDistance(anchor, live) >= TRAVEL_DEG) {
            pose = live
            since = time
            return false
        }
        return time - since >= WINDOW_SECONDS
    }

    /**
     * True when [live] has not moved since the gap opened. [TeachRepeat] gives up on a wide gap before
     * [WINDOW_SECONDS] is over. This tells a gimbal that stands still from one that lags.
     */
    public fun standsStill(live: GimbalWaypoint, time: Double): Boolean =
        pose?.let { GimbalPath.angularDistance(it, live) < TRAVEL_DEG } == true &&
            time - since >= 0.1 && time - looked <= 0.3

    public companion object {
        /** How long the pose may stand still while the target is away from it. */
        public const val WINDOW_SECONDS: Double = 1.5

        /** Below this gap the operator has not turned far enough to judge. */
        public const val GAP_DEG: Double = 8.0

        /** Travel that counts as following. */
        public const val TRAVEL_DEG: Double = 1.0
    }
}
