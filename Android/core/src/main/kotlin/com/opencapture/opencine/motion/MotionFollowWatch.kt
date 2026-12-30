package com.opencapture.opencine.motion

/**
 * Notices a gimbal that takes targets and stays where it is. The target leads the measured pose, so
 * a gap that lasts while the pose does not change means nothing is following. Swift twin:
 * MotionFollowWatch.
 */
public class MotionFollowWatch {
    private var pose: GimbalWaypoint? = null
    private var since = 0.0

    /** True once [live] has not moved for [WINDOW_SECONDS] while [target] stayed away from it. */
    public fun stalled(target: GimbalWaypoint?, live: GimbalWaypoint, time: Double): Boolean {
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

    public companion object {
        /** How long the pose may stand still while the target is away from it. */
        public const val WINDOW_SECONDS: Double = 1.5

        /** Below this gap the operator has not turned far enough to judge. */
        public const val GAP_DEG: Double = 8.0

        /** Travel that counts as following. */
        public const val TRAVEL_DEG: Double = 1.0
    }
}
