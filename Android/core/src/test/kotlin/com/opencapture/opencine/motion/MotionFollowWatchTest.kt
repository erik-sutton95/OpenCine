package com.opencapture.opencine.motion

import kotlin.math.min
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class MotionFollowWatchTest {
    private fun pose(yaw: Double, pitch: Double = 0.0) = GimbalWaypoint(yaw, pitch, 1.0)

    /** The first tick that reports a stall, stepping an eighth of a second. */
    private fun stall(until: Double, step: (Double) -> Pair<GimbalWaypoint?, GimbalWaypoint>): Double? {
        val watch = MotionFollowWatch()
        return (0..(until * 8).toInt()).map { it / 8.0 }.firstOrNull { time ->
            val (target, live) = step(time)
            watch.stalled(target, live, time)
        }
    }

    @Test fun aGimbalThatIgnoresTargetsIsNoticedAfterTheWindow() {
        // The phone turns 20 degrees a second. The gap reaches 8 degrees at 0.5 s (rounded up).
        assertEquals(2.0, stall(5.0) { pose(min(15.0, 20 * it)) to pose(0.0) })
        assertEquals(2.125, stall(5.0) { pose(0.0, -15 * min(1.0, it)) to pose(0.0) })
    }

    @Test fun aFollowingGimbalOrAStillPhoneIsNeverAStall() {
        // Far behind, but moving a degree a second.
        assertNull(stall(20.0) { pose(it + 15) to pose(it) })
        // A still phone, and a gimbal that settles beside its target.
        assertNull(stall(20.0) { pose(0.0) to pose(0.0) })
        assertNull(stall(20.0) { pose(7.0) to pose(0.0) })
        // No target, as while armed or counting down.
        assertNull(stall(20.0) { null to pose(0.0) })
    }

    @Test fun turningBackStartsANewWindow() {
        // Away for a second, back for a moment, then away again from 1.5 s.
        assertEquals(3.0, stall(5.0) { (if (it < 1 || it >= 1.5) pose(12.0) else pose(1.0)) to pose(0.0) })
    }

    @Test fun aWideGapTellsAGimbalThatStandsFromOneThatLags() {
        val watch = MotionFollowWatch()
        assertFalse(watch.standsStill(pose(0.0), 0.0))
        assertFalse(watch.stalled(pose(12.0), pose(0.0), 1.0))
        assertTrue(watch.standsStill(pose(0.0), 1.125))
        assertFalse(watch.standsStill(pose(2.0), 1.125))
        // Too early to tell, and a pause in the reports says nothing about the gimbal.
        assertFalse(watch.standsStill(pose(0.0), 1.05))
        assertFalse(watch.standsStill(pose(0.0), 1.5))
    }
}
