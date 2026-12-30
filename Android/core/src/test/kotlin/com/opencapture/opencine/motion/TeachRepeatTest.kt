package com.opencapture.opencine.motion

import com.opencapture.opencine.core.SupportStatus
import com.opencapture.opencine.motion.TeachRepeat.Phase
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.milliseconds

class TeachRepeatTest {
    private val a = GimbalWaypoint(0.0, 0.0, 1.0, 175.0)
    private val b = GimbalWaypoint(4.0, 0.0, 1.5, 175.0)
    private val limits = MotionCapabilities(setOf(MotionAxis.PAN, MotionAxis.TILT, MotionAxis.ZOOM),
        MotionReferenceFrame.HANDLE, MotionBounds(-48.0..225.0, -44.0..70.0), null, 300.milliseconds,
        0.15, SupportStatus.SUPPORTED)
    private fun phone(time: Double) = PhoneLook(179.0, 10.0, time)

    private fun take(zoom: Boolean = false): TaughtMove {
        val run = TeachRepeat(limits)
        val point = if (zoom) b else b.copy(zoom = 1.0)
        // The camera moves even though the phone input is unchanged.
        assertTrue(run.teach(0.0, a, phone(0.0)))
        run.tick(0.125, point, phone(0.125))
        run.tick(0.375, point, phone(0.375))
        return assertNotNull(run.save(0.625, a))
    }

    @Test fun steeringHasNoTakeOrDeadlineAndCanTeachFromTheCurrentFrame() {
        val run = TeachRepeat(limits)
        assertTrue(run.steer(0.0, a, phone(0.0)))
        for (i in 1..480) {
            val t = i / 4.0
            assertEquals(a, run.tick(t, a, phone(t)))
        }
        assertEquals(Phase.STEERING, run.phase)
        assertEquals(0.0, run.elapsed)
        assertNull(run.save(120.0, a))
        val right = PhoneLook(-177.0, 10.0, 120.125)
        assertEquals(4.0, run.tick(120.125, a, right)?.yawDeg)
        val lagging = a.copy(yawDeg = 2.0)
        assertTrue(run.teach(120.125, lagging, right))
        assertEquals(4.0, run.tick(120.25, lagging, right)?.yawDeg)
        val move = assertNotNull(run.save(120.375, a))
        assertEquals(0.25, move.duration)
        assertTrue(run.play(move, 121.0, a, 0, false, null))
        assertEquals(2.0, run.tick(121.125, a)?.yawDeg)
    }

    /** A quick turn arrives when the phone does. The gimbal takes its own time to follow and that never ends the run. */
    @Test fun aQuickTurnReachesTheGimbalAtOnce() {
        val run = TeachRepeat(limits)
        assertTrue(run.steer(0.0, a, PhoneLook(0.0, 0.0, 0.0)))
        for (i in 1..16) {
            val target = run.tick(i / 32.0, a, PhoneLook(i * 6.0, -i.toDouble(), i / 32.0))
            assertEquals(i * 6.0, target?.yawDeg)
            assertEquals(-i.toDouble(), target?.pitchDeg)
        }
        assertEquals(Phase.STEERING, run.phase)
    }

    /** The camera turns the short way to a target, so a target never gets near half a turn ahead. */
    @Test fun aTargetStaysWithinReachOfTheMeasuredHead() {
        val run = TeachRepeat(limits)
        assertTrue(run.steer(0.0, a, PhoneLook(0.0, 0.0, 0.0)))
        assertEquals(120.0, run.tick(0.125, a, PhoneLook(120.0, 0.0, 0.125))?.yawDeg)
        assertEquals(120.0, run.tick(0.25, a, PhoneLook(-150.0, 0.0, 0.25))?.yawDeg)
        assertEquals(210.0, run.tick(0.375, a.copy(yawDeg = 100.0), PhoneLook(-150.0, 0.0, 0.375))?.yawDeg)
    }

    /** Two readings of one report can differ by a hair. A still phone keeps asking for one angle. */
    @Test fun aStillPhoneKeepsOneTiltTargetThroughReadingNoise() {
        val run = TeachRepeat(limits)
        assertTrue(run.steer(0.0, a, phone(0.0)))
        for (i in 1..40) {
            val noisy = a.copy(pitchDeg = if (i % 2 == 0) 0.2 else -0.2)
            assertEquals(175.0, run.tick(i / 32.0, noisy, phone(i / 32.0))?.nativePitchDeg)
        }
        // A grip that really changed the reference is followed.
        var native = 175.0
        for (i in 41..200) {
            native = assertNotNull(run.tick(i / 32.0, a.copy(nativePitchDeg = 165.0), phone(i / 32.0))?.nativePitchDeg)
        }
        assertTrue(kotlin.math.abs(native - 165) < 1, "$native")
    }

    @Test fun steeringCannotResumeOrStartATakeAfterFeedbackLoss() {
        val run = TeachRepeat(limits)
        assertTrue(run.steer(0.0, a, phone(0.0)))
        assertFalse(run.teach(0.5, a, phone(0.5)))
        assertEquals(Phase.STOPPED, run.phase)
        assertNull(run.tick(0.55, a, phone(0.55)))
        assertTrue(run.steer(1.0, a, phone(1.0)))
        assertNull(run.tick(1.125, null, phone(1.125)))
        assertEquals(Phase.STOPPED, run.phase)
        assertTrue(run.steer(2.0, a, phone(2.0)))
        assertFalse(run.teach(2.25, a, phone(2.0)))
        assertEquals(Phase.STOPPED, run.phase)
    }

    @Test fun neutralWrapRateLimitsAndRecenter() {
        val run = TeachRepeat(limits.copy(maxRateDegPerSec = 20.0))
        assertTrue(run.teach(0.0, a, phone(0.0)))
        val look = PhoneLook(-179.0, 11.0, 0.125)
        assertEquals(GimbalWaypoint(2.0, 1.0, 1.0, 174.0), run.tick(0.125, a, look))
        run.center(a, look)
        assertEquals(a, run.tick(0.25, a, look))
        val fast = PhoneLook(-90.0, 11.0, 0.375)
        assertEquals(2.5, run.tick(0.375, a, fast)?.yawDeg)
        assertNull(run.tick(0.625, a, fast))
        assertEquals(Phase.STOPPED, run.phase)
        assertNull(run.save(0.625, a))
    }

    @Test fun tiltStopKeepsPanAndReversesImmediatelyWhileRecording() {
        val run = TeachRepeat(limits)
        val start = GimbalWaypoint(0.0, 69.0, 1.0, 111.0)
        assertTrue(run.steer(0.0, start, phone(0.0)))
        val high = PhoneLook(-179.0, 20.0, 0.125)
        val atStop = GimbalWaypoint(2.0, 70.0, 1.0, 110.0)
        assertEquals(atStop, run.tick(0.125, start, high))
        assertEquals(MotionAxis.TILT, run.limit)
        assertTrue(run.teach(0.125, atStop, high))
        val right = PhoneLook(-177.0, 20.0, 0.25)
        val panned = atStop.copy(yawDeg = 4.0)
        assertEquals(panned, run.tick(0.25, atStop, right))
        assertEquals(MotionAxis.TILT, run.limit)
        val down = start.copy(yawDeg = 4.0)
        assertEquals(down, run.tick(0.375, panned, right.copy(pitch = 19.0, at = 0.375)))
        assertNull(run.limit)
        assertNotNull(run.save(0.5, down))
    }

    @Test fun panStopDoesNotAccumulateExcessPhoneTravel() {
        val run = TeachRepeat(limits)
        val start = a.copy(yawDeg = -47.0)
        assertTrue(run.steer(0.0, start, phone(0.0)))
        val left = PhoneLook(169.0, 10.0, 0.125)
        val stopped = start.copy(yawDeg = -48.0)
        assertEquals(stopped, run.tick(0.125, start, left))
        assertEquals(MotionAxis.PAN, run.limit)
        assertEquals(start, run.tick(0.25, stopped, left.copy(yaw = 170.0, at = 0.25)))
        assertNull(run.limit)
    }

    @Test fun physicalRecenterSlewsFromTheMeasuredPoseWithANewNeutralGrip() {
        val run = TeachRepeat(limits)
        assertTrue(run.steer(0.0, a, phone(0.0)))
        val grip = PhoneLook(20.0, -8.0, 0.125)
        val live = GimbalWaypoint(171.0, 0.0, 1.0)
        run.recenter(live, grip, true)
        assertEquals(176.625, run.tick(0.125, live, grip)?.yawDeg)
        assertTrue(run.teach(0.125, live, grip, true))
        val tilted = GimbalWaypoint(3.0, 4.0, 1.0)
        run.recenter(tilted, phone(0.25), false)
        assertEquals(GimbalWaypoint(0.0, 0.0, 1.0), run.tick(0.25, tilted, phone(0.25)))
        val saved = assertNotNull(run.save(0.375, tilted))
        assertEquals(true, TaughtMove.decode(saved.encode())?.startSelfie)
    }

    @Test fun approachFromSelfieWaitsForMeasuredFrontBeforeStartingTheClock() {
        val run = TeachRepeat(limits)
        val front = GimbalWaypoint(-2.2, 0.0, 1.0)
        val back = GimbalWaypoint(180.0, 0.0, 1.0)
        assertTrue(run.teach(0.0, front, phone(0.0)))
        val move = assertNotNull(TaughtMove.decode(assertNotNull(run.save(0.25, front)).encode()))
        assertEquals(false, move.startSelfie)
        assertTrue(run.play(move, 0.0, back, 0, false, null))
        var live = assertNotNull(run.tick(0.25, back))
        assertEquals(168.75, live.yawDeg)
        assertEquals(live, run.tick(0.5, back))
        var time = 0.5
        while (live.yawDeg > front.yawDeg) {
            time += 0.25
            val next = assertNotNull(run.tick(time, live))
            assertTrue(next.yawDeg >= front.yawDeg && live.yawDeg - next.yawDeg in 0.0..11.25)
            live = next
        }
        assertEquals(Phase.APPROACH, run.phase)
        run.tick(time + 0.25, front)
        assertEquals(Phase.PLAYING, run.phase)
        assertEquals(0.0, run.elapsed)
        assertTrue(run.play(move, 0.0, back, 0, false, null))
        for (i in 1..49) run.tick(i / 4.0, back)
        assertEquals(Phase.STOPPED, run.phase)
    }

    @Test fun recordedFacingOverridesYawAndTheClockWaitsForAReleasedTurn() {
        val run = TeachRepeat(limits)
        assertTrue(run.teach(0.0, a, phone(0.0), true))
        val move = assertNotNull(TaughtMove.decode(assertNotNull(run.save(0.25, a)).encode()))
        assertEquals(true, move.startSelfie)
        assertNull(assertNotNull(TaughtMove.decode("0.0,80,0,1\n0.25,90,0,1")).startSelfie)
        assertTrue(run.play(move, 0.0, a, 1, true, null))
        assertNull(run.tick(0.25, a, facingReady = false))
        run.trigger(0.25)
        for (i in 2..6) assertNull(run.tick(i / 4.0, a, facingReady = false))
        assertEquals(Phase.APPROACH, run.phase)
        assertNotNull(run.tick(1.75, a, facingReady = true))
        assertEquals(Phase.PLAYING, run.phase)
        assertEquals(0.0, run.elapsed)
    }

    @Test fun pitchRemainsContinuousAfterCameraWrapsItsReport() {
        val run = TeachRepeat(limits)
        val level = a.copy(nativePitchDeg = 179.0)
        val down = a.copy(pitchDeg = -2.0, nativePitchDeg = -179.0)
        assertTrue(run.teach(0.0, level, phone(0.0)))
        assertEquals(181.0, run.tick(0.125, level, PhoneLook(179.0, 8.0, 0.125))?.nativePitchDeg)
        run.center(down, phone(0.125))
        assertEquals(182.0, run.tick(0.25, down, PhoneLook(179.0, 9.0, 0.25))?.nativePitchDeg)
    }

    @Test fun cachedLensSamplesInterpolateButDistinctEqualReportsHold() {
        val run = TeachRepeat(limits)
        assertTrue(run.teach(0.0, a, phone(0.0)))
        val receipts = listOf(0.0, 0.25, 0.375, 0.375, 0.625)
        listOf(1.0, 1.5, 1.5, 1.5, 2.0).forEachIndexed { i, factor ->
            val time = (i + 1) / 8.0
            run.tick(time, a.copy(zoom = factor), phone(time), zoomReceivedAt = receipts[i])
        }
        val move = assertNotNull(run.save(0.625, a.copy(zoom = 2.0)))
        assertTrue(run.play(move, 1.0, a, 0, false, 2.0))
        listOf(1.0, 1.25, 1.5, 1.5, 1.75).forEachIndexed { i, expected ->
            run.tick(1 + i / 8.0, a, maxZoom = 2.0)
            assertEquals(expected, run.zoom)
        }
    }

    @Test fun stopAndSaveUsesTheLastFreshTickWithoutWaitingForAnotherCommand() {
        val run = TeachRepeat(limits)
        assertTrue(run.teach(0.0, a, phone(0.0)))
        val measured = b.copy(zoom = 1.0)
        run.tick(0.25, measured, phone(0.25))
        val take = assertNotNull(run.save(0.28125, measured))
        assertEquals(0.28125, take.duration)
        assertNull(run.tick(0.3125, a, phone(0.3125)))
        assertTrue(run.teach(1.0, a, phone(1.0)))
        assertNull(run.save(1.125, a))
        assertTrue(run.teach(2.0, a, phone(2.0)))
        run.tick(2.25, measured, phone(2.25))
        assertNull(run.save(2.625, measured))
        assertEquals(Phase.STOPPED, run.phase)
    }

    @Test fun timeLimitStopsSteeringAndRetainsTheTakeForExplicitSave() {
        val run = TeachRepeat(limits)
        assertTrue(run.teach(0.0, a, phone(0.0)))
        for (i in 1..479) {
            val t = i / 4.0
            run.tick(t, a, phone(t))
        }
        assertNull(run.tick(120.01, a, phone(120.01)))
        assertNull(run.tick(121.0, b))
        assertEquals(120.0, run.save(130.0, null)?.duration)
    }

    @Test fun measuredRoundTripHoldReverseAndZoom() {
        val move = assertNotNull(TaughtMove.decode(take(zoom = true).encode()))
        val run = TeachRepeat(limits)
        assertFalse(run.play(move, 0.0, a, 0, false, 1.2))
        assertTrue(run.play(move, 0.0, a, 0, false, 2.0))
        val mounted = a.copy(nativePitchDeg = -85.0)
        val mountedB = b.copy(nativePitchDeg = -85.0)
        assertEquals(mounted, run.tick(0.0, mounted, maxZoom = 2.0))
        assertEquals(4.0, run.tick(0.125, mounted, maxZoom = 2.0)?.yawDeg)
        assertEquals(1.5, run.zoom)
        assertEquals(mountedB, run.tick(0.375, mountedB, maxZoom = 2.0))
        assertEquals(2.0, run.tick(0.5, mountedB, maxZoom = 2.0)?.yawDeg)
        assertEquals(1.25, run.zoom)
        assertNull(run.tick(0.625, mounted, maxZoom = 2.0))
        assertEquals(Phase.FINISHED, run.phase)
        run.trigger(0.75)
        assertNull(run.tick(0.75, a))
    }

    @Test fun remoteCountdownApproachAndCancel() {
        val move = take()
        val run = TeachRepeat(limits)
        assertTrue(run.play(move, 0.0, b, 1, true, null))
        assertNull(run.tick(0.25, b))
        assertEquals(Phase.ARMED, run.phase)
        run.trigger(0.25)
        for (t in listOf(0.5, 0.75, 1.0)) {
            assertNull(run.tick(t, b))
            assertEquals(1, run.remaining)
            run.trigger(t)
        }
        assertEquals(0.0, run.tick(1.25, b)?.yawDeg)
        assertEquals(Phase.APPROACH, run.phase)
        assertNull(run.zoom)
        run.tick(1.5, a)
        assertEquals(Phase.PLAYING, run.phase)
        assertEquals(0.0, run.elapsed)
        run.cancel()
        assertNull(run.tick(1.625, a))
        assertTrue(run.play(move, 2.0, a, 1, false, null))
        assertEquals(Phase.COUNTDOWN, run.phase)
        run.cancel()
        run.trigger(2.0)
        assertNull(run.tick(3.0, a))
        assertEquals(Phase.STOPPED, run.phase)
    }

    @Test fun feedbackLossOrChangedLimitsRetireTheRun() {
        val move = take(zoom = true)
        val run = TeachRepeat(limits)
        for (remote in listOf(false, true)) {
            assertTrue(run.play(move, 0.0, a, 0, remote, 2.0))
            assertNull(run.tick(0.1, null, maxZoom = 2.0))
            run.trigger(0.15)
            assertNull(run.tick(0.2, a, maxZoom = 2.0))
            assertEquals(Phase.STOPPED, run.phase)
        }
        assertTrue(run.play(move, 0.0, a, 0, false, 2.0))
        assertNull(run.tick(0.1, a))
        assertEquals(Phase.STOPPED, run.phase)
        val limited = TeachRepeat(limits.copy(axes = setOf(MotionAxis.PAN, MotionAxis.TILT)))
        assertFalse(limited.play(move, 0.0, a, 0, false, 2.0))
        assertTrue(limited.play(take(), 0.0, a, 0, false, null))
        assertNull(limited.tick(0.5, a))
        assertEquals(Phase.STOPPED, limited.phase)
    }
}
