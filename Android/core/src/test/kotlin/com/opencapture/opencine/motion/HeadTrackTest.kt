package com.opencapture.opencine.motion

import com.opencapture.opencine.motion.HeadTrack.CenterResult
import com.opencapture.opencine.motion.HeadTrack.Quat
import kotlin.math.PI
import kotlin.math.sqrt
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Swift TrajectoryTests and the head-frame rotation vectors reported by Android earbuds. */
class HeadTrackTest {
    private val bounds = MotionBounds(-48.0..225.0, -44.0..70.0)
    private val origin = GimbalWaypoint(-20.0, -10.0, 2.0, -171.0)
    private val track = HeadTrackNative(bounds)

    @Test fun eulerVectorIsOneRotationInRadiansIncludingZeroAndHalfTurns() {
        assertEquals(Quat.identity, Quat.fromEulerVector(0.0, 0.0, 0.0))
        val diagonal = PI / sqrt(2.0)
        val rotation = Quat.fromEulerVector(diagonal, diagonal, 0.0)
        val (x, y, z) = rotation.rotate(0.0, 1.0, 0.0)
        assertEquals(1.0, x, 1e-12)
        assertEquals(0.0, y, 1e-12)
        assertEquals(0.0, z, 1e-12)
        assertEquals(90.0, HeadTrack.look(Quat.fromEulerVector(0.0, 0.0, -PI / 2), Quat.identity).right, 1e-9)
        assertEquals(-30.0, HeadTrack.look(Quat.fromEulerVector(-PI / 6, 0.0, 0.0), Quat.identity).up, 1e-9)
    }

    @Test fun nodAtATurnedHeadingAndRollPreserveCalibratedPan() {
        val zero = Quat.axisAngle(2.0, -1.0, 1.0, 75.0)
        val right = zero.multiply(Quat.axisAngle(0.0, 0.0, -1.0, 30.0))
        val nod = right.multiply(Quat.axisAngle(1.0, 0.0, 0.0, 40.0))
        val roll = nod.multiply(Quat.fromEulerVector(0.0, PI / 3, 0.0))
        for (pose in listOf(nod, roll)) {
            val look = HeadTrack.look(pose, zero)
            assertEquals(30.0, look.right, 1e-9)
            assertEquals(40.0, look.up, 1e-9)
        }
    }

    @Test fun dialsShareTheSameForwardAndChoosePositiveHalfTurns() {
        assertEquals(20.0, HeadTrack.bodyLookRightDeg(-170.0, 170.0))
        assertEquals(20.0, HeadTrack.bodyLookUpDeg(25.0, 5.0))
        assertEquals(-90.0, HeadTrack.yawDialDeg(270.0))
        assertEquals(60.0, HeadTrack.pitchDialDeg(30.0))
        assertEquals(110.0, HeadTrack.pitchDialDeg(-20.0))
        assertEquals(180.0, HeadTrack.wrapDeg(-540.0))
        assertEquals(181.0, HeadTrack.unwrap(-179.0, 179.0))
    }

    @Test fun calibrationRequiresCompleteReachablePoseAndStillnessAcrossAllAxes() {
        for (invalid in listOf(null, origin.copy(nativePitchDeg = null), origin.copy(nativePitchDeg = 181.0),
            origin.copy(nativePitchDeg = Double.NaN), origin.copy(yawDeg = Double.NaN), origin.copy(zoom = Double.POSITIVE_INFINITY),
            origin.copy(pitchDeg = -44.1), origin.copy(pitchDeg = 70.1), origin.copy(yawDeg = 225.01))) {
            assertEquals(CenterResult.WAITING_FOR_GIMBAL, track.center(invalid))
        }
        assertEquals(CenterResult.WAITING_FOR_STILL, track.center(origin, gyroYaw = 0.08))
        assertEquals(CenterResult.WAITING_FOR_STILL, track.center(origin, 0.05, 0.05, 0.05))
        assertEquals(CenterResult.WAITING_FOR_STILL, track.center(origin, gyroLookUp = Double.NaN))
        assertFalse(track.isCentered)
        assertNull(track.target(10.0, 0.0))
        assertTrue(track.center(origin, 0.079).ok)
        assertEquals(origin, track.target(0.0, 0.0))
        assertEquals(origin.copy(yawDeg = 33.0, pitchDeg = 2.0, nativePitchDeg = -183.0), track.target(53.0, 12.0))
        assertNull(track.target(Double.NaN, 0.0))
        assertNull(track.target(0.0, Double.POSITIVE_INFINITY))
        track.reset()
        assertFalse(track.isCentered)
        assertNull(track.lastTarget)
        assertNull(track.target(5.0, 0.0))
    }

    @Test fun hardStopsLimitNativeTiltAndKeepContinuousPanAcrossTheCut() {
        track.center(origin.copy(yawDeg = 0.0))
        assertEquals(170.0, track.target(170.0, 0.0)?.yawDeg)
        assertEquals(190.0, track.target(-170.0, 0.0)?.yawDeg)
        assertEquals(GimbalWaypoint(225.0, 70.0, 2.0, -251.0), track.target(-100.0, 81.0))
        track.center(origin)
        assertEquals(GimbalWaypoint(-48.0, -44.0, 2.0, -137.0), track.target(-80.0, -75.0))
        for (pan in -360..360 step 7) for (tilt in -90..90 step 9) {
            assertTrue(assertNotNull(track.target(pan.toDouble(), tilt.toDouble())) in bounds)
        }
    }

    @Test fun verticalNodsHoldPanAndRebaseEvenWhenSamplesSkipThePole() {
        for (sign in listOf(-1.0, 1.0)) {
            track.center(origin.copy(yawDeg = 100.0))
            for (pitch in listOf(0, 89, 91, 89, 0, 88, 98, 110, 91, 89, 0, 80, 100, 80, 0)) {
                val look = HeadTrack.look(Quat.axisAngle(1.0, 0.0, 0.0, sign * pitch), Quat.identity)
                assertEquals(100.0, track.target(look.right, look.up)?.yawDeg)
            }
            track.target(0.0, sign * 88)
            track.target(100.0, sign * 83)
            assertEquals(100.0, track.target(130.0, sign * 80)?.yawDeg)
            assertEquals(108.0, track.target(138.0, 0.0)?.yawDeg)
        }
    }

    @Test fun discontinuityUsesTheFullPanArcAndShortNativePitchDistance() {
        assertTrue(HeadTrackNative.admits(origin.copy(yawDeg = 25.0), origin))
        assertFalse(HeadTrackNative.admits(origin.copy(yawDeg = 25.01), origin))
        assertFalse(HeadTrackNative.admits(origin.copy(yawDeg = 15.0, nativePitchDeg = -141.0), origin))
        assertTrue(HeadTrackNative.admits(origin.copy(nativePitchDeg = 179.0), origin))
        assertFalse(HeadTrackNative.admits(origin.copy(yawDeg = 179.0), origin.copy(yawDeg = -179.0)))
        assertFalse(HeadTrackNative.admits(origin.copy(yawDeg = Double.NaN), origin))
    }

    @Test fun referenceFitsRateAndAccelerationAndHoldsWhenStale() {
        assertNull(HeadTrack.reference(emptyList(), 1.0, 0.3))
        val samples = (0..6).map {
            val t = it * 0.04
            HeadTrack.Sample(10.0 + t, 5 + 30 * t + 20 * t * t, 3.0)
        }
        val head = assertNotNull(HeadTrack.reference(samples, 10.29, 0.3))
        assertEquals(39.6, head.yawRate, 1e-6)
        assertEquals(40.0, head.yawAccel, 1e-6)
        assertEquals(15.382, head.yaw, 1e-6)
        assertEquals(0.0, head.pitchRate, 1e-9)
        val line = listOf(HeadTrack.Sample(1.0, 0.0, 0.0), HeadTrack.Sample(1.04, 2.0, 0.0))
        assertEquals(7.0, assertNotNull(HeadTrack.reference(line, 1.14, 0.3)).yaw, 1e-6)
        assertEquals(HeadTrack.Reference(2.0, 0.0), HeadTrack.reference(line, 9.0, 0.3))
        assertEquals(HeadTrack.Reference(2.0, 0.0), HeadTrack.reference(line, 1.14, 0.01))
    }

    @Test fun onlyFreshMeasurementsFromTheCurrentSubscriptionAreAdmitted() {
        val gate = HeadTrackNativeSampleGate()
        val first = gate.begin()
        assertTrue(gate.accepts(first, 4.0, 4.2))
        assertFalse(gate.accepts(first, 4.0, 4.201))
        assertFalse(gate.accepts(first, 4.1, 4.0))
        assertFalse(gate.accepts(first, Double.NaN, 4.0))
        assertFalse(gate.accepts(first, 4.0, Double.POSITIVE_INFINITY))
        assertFalse(HeadTrackNative.headSampleIsFresh(null, 4.0))
        gate.invalidate()
        assertFalse(gate.accepts(first, 4.0, 4.0))
        val second = gate.begin()
        assertFalse(gate.accepts(first, 4.0, 4.0))
        assertTrue(gate.accepts(second, 4.0, 4.0))
    }
}
