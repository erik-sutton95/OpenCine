package com.opencapture.opencine.dji

import com.opencapture.opencine.motion.NativeProgramZoomCommand
import com.opencapture.opencine.motion.GimbalProgram
import com.opencapture.opencine.motion.GimbalWaypoint
import com.opencapture.opencine.vocabulary.CamFov
import com.opencapture.opencine.vocabulary.CameraCommands
import com.opencapture.opencine.vocabulary.CameraModel
import com.opencapture.opencine.vocabulary.CameraStatus
import com.opencapture.opencine.vocabulary.GimbalMode
import com.opencapture.opencine.vocabulary.GimbalStickMapping
import com.opencapture.opencine.vocabulary.MotionRefusal
import java.util.PriorityQueue
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertNull
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class NativeGimbalProgramRunnerTest {
    private class Tx {
        data class Task(val at: Double, val order: Int, val action: () -> Unit)
        val pending = PriorityQueue<Task>(compareBy<Task> { it.at }.thenBy { it.order })
        var now = 0.0
        private var order = 0
        fun schedule(delay: Double, action: () -> Unit) { pending += Task(now + delay, order++, action) }
        fun through(until: Double) {
            while (pending.peek()?.at?.let { it <= until } == true) {
                val task = pending.remove()
                now = maxOf(now, task.at)
                task.action()
            }
            now = maxOf(now, until)
        }
    }

    /** Simulated head: moves linearly toward the last timed target and records each send. */
    private class Head(private val tx: Tx, start: GimbalWaypoint) {
        private var origin = start
        private var target = start
        private var motionAt = 0.0
        private var duration = 1.0
        val sends = mutableListOf<Pair<Double, GimbalWaypoint>>()
        fun pose() = GimbalMoveEngine.lerp(origin, target, (tx.now - motionAt) / duration)
        fun send(next: GimbalWaypoint, seconds: Double): Boolean {
            origin = pose()
            target = next
            motionAt = tx.now
            duration = seconds
            sends += tx.now to next
            return true
        }
    }

    private val a = GimbalWaypoint(0.0, 0.0, 1.0, 175.0)
    private val b = GimbalWaypoint(30.0, 0.0, 1.0, 175.0)
    private val c = GimbalWaypoint(30.0, 20.0, 1.0, 155.0)

    @Test
    fun pauseFencesTimersAndResumeNeedsStableReceiptsWithoutCountdown() {
        val tx = Tx()
        var sample = NativeGimbalFeedback(a, 0.0)
        val sent = mutableListOf<Pair<Double, GimbalWaypoint>>()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        var stops = 0
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule, { sample }, { point, _ ->
            sent += tx.now to point; true
        }, { stops++ })
        fun receive() {
            sample = NativeGimbalFeedback(a, tx.now)
            if (tx.now < 4.0) tx.schedule(0.05) { receive() }
        }
        receive()
        val token = runner.start(GimbalProgram(a, b, durationAB = 4.0)) { updates += it }
        tx.through(2.5)
        assertEquals(1, sent.size)
        val oldProgress = updates.last()
        assertTrue(runner.pause(token))
        assertFalse(runner.isCurrentProgress(oldProgress))
        tx.through(2.51)
        assertEquals(1, stops)
        assertTrue(updates.last().paused)
        assertTrue(runner.resume(token))
        tx.through(2.52)
        assertTrue(updates.last().paused)
        assertTrue(updates.last().note != null)
        tx.through(2.9)
        assertEquals(1, sent.size, "paused timers cannot send another target")
        val pausedProgress = updates.last()
        assertTrue(runner.resume(token))
        tx.through(2.91)
        assertEquals(2, sent.size, "stable resume sends immediately without preparation/countdown")
        assertFalse(updates.last().paused)
        assertFalse(runner.isCurrentProgress(pausedProgress))
        assertTrue(runner.pause(token))
        tx.through(2.92)
        assertTrue(runner.cancel(token))
        assertFalse(runner.resume(token))
        tx.through(4.0)
        assertEquals(2, sent.size)
    }

    @Test
    fun continuousCurveCompletesWhileUiNeverDrainsItsCallbackQueue() {
        val tx = Tx()
        var sample = NativeGimbalFeedback(a, 0.0)
        val head = Head(tx, a)
        val sends = head.sends
        fun receive() {
            sample = NativeGimbalFeedback(head.pose(), tx.now)
            if (tx.now < 8.0) tx.schedule(0.01) { receive() }
        }
        val queuedUi = mutableListOf<NativeGimbalProgramRunner.Progress>()
        var stops = 0
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule, { sample }, head::send, { stops++ })
        receive()
        runner.start(GimbalProgram(a, b, c, 3.0, 2.0, 1.0)) { queuedUi += it }
        tx.through(8.0) // No UI callbacks are consumed during the entire take.
        assertEquals(99, sends.size)
        assertEquals(4.9, sends.last().first - sends.first().first, 0.00001)
        assertEquals(c, sends.last().second)
        assertEquals(0, stops)
        assertTrue(queuedUi.last().finished)
        assertEquals(null, queuedUi.last().failure)
        assertEquals("DONE", queuedUi.last().readout?.phase)
        assertTrue(queuedUi.size <= 40, "progress must stay within 5 Hz plus start/finish")
    }

    @Test
    fun startReadsNewFeedbackAfterPreparationAndRejectsOldReceipt() {
        val tx = Tx()
        var sample = NativeGimbalFeedback(a, 0.0)
        var stops = 0
        val sent = mutableListOf<GimbalWaypoint>()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule, { sample }, { point, _ ->
            sent += point; true
        }, { stops++ })
        // A blocked preparation queue advances clock before the start task can run.
        tx.schedule(0.0) { tx.now = 1.0 }
        runner.start(GimbalProgram(a, b)) { updates += it }
        tx.through(1.5)
        assertTrue(sent.isEmpty())
        assertTrue(updates.last().finished)
        assertTrue(updates.last().failure != null)
        assertEquals(1, stops)
        // A fresh post-preparation observation replaces the old UI-cached A pose.
        sample = NativeGimbalFeedback(c, tx.now)
        runner.start(GimbalProgram(a, b)) { updates += it }
        tx.schedule(0.24) { sample = NativeGimbalFeedback(c, tx.now) }
        tx.through(1.9)
        assertEquals(a, sent.first())
        assertEquals("APPROACH", updates.last().readout?.phase)
    }

    @Test
    fun cancelBeforePreparationFencesStartAndStopPrecedesManualCommand() {
        val tx = Tx()
        val events = mutableListOf<String>()
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(a, tx.now) }, { _, _ -> events += "target"; true }, { events += "stop" })
        val token = runner.start(GimbalProgram(a, b)) { events += "progress" }
        assertTrue(runner.cancel(token))
        assertFalse(runner.cancel(token))
        tx.schedule(0.0) { events += "manual" }
        tx.through(1.0)
        assertEquals(listOf("stop", "manual"), events)
    }

    @Test
    fun oldCancellationCannotStopNewRunAndMissingFeedbackStopsActiveRun() {
        val tx = Tx()
        var sample: NativeGimbalFeedback? = NativeGimbalFeedback(a, 0.0)
        var stops = 0
        val progress = mutableListOf<NativeGimbalProgramRunner.Progress>()
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule, { sample }, { _, _ -> true }, { stops++ })
        val old = runner.start(GimbalProgram(a, b)) { progress += it }
        runner.cancel(old)
        val current = runner.start(GimbalProgram(a, b)) { progress += it }
        assertFalse(runner.cancel(old))
        tx.schedule(0.24) { sample = NativeGimbalFeedback(a, tx.now) }
        tx.through(0.26)
        assertEquals(current, progress.last().token)
        sample = null
        tx.through(0.4)
        assertTrue(progress.last().finished)
        assertTrue(progress.last().failure != null)
        assertEquals(2, stops)
    }

    @Test
    fun directWireFeedbackRetainsSamePacketRawPitchAndReceipt() {
        val bytes = ByteArray(CameraCommands.ATTITUDE_LENGTH)
        fun i16(at: Int, value: Int) {
            bytes[at] = value.toByte()
            bytes[at + 1] = (value shr 8).toByte()
        }
        i16(0, -1718)
        i16(4, 330)
        i16(20, 89)
        val frame = DumlFrame(0, 0, 1, 0, 4, 5, bytes)
        val sample = NativeGimbalFeedback.from(frame, 12.34)!!
        assertEquals(12.34, sample.receivedAt)
        assertEquals(-171.8, sample.pose.nativePitchDeg)
        assertEquals(-8.9, sample.pose.pitchDeg)
        assertEquals(33.0, sample.pose.yawDeg)
        assertEquals(null, NativeGimbalFeedback.from(frame.copy(payload = bytes.copyOf(21)), 12.35))
    }
    @Test
    fun rebindInterruptsPendingPreparationAndActiveTimerWithoutStoppingReplacementSocket() {
        for (duringPreparation in listOf(true, false)) {
            val tx = Tx()
            val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
            var targets = 0
            var stops = 0
            val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
                { NativeGimbalFeedback(a, tx.now) }, { _, _ -> targets++; true }, { stops++ })
            runner.start(GimbalProgram(a, b)) { updates += it }
            tx.through(if (duringPreparation) 0.1 else 0.5)
            runner.interrupt()
            tx.through(3.0)
            assertEquals(0, targets)
            assertEquals(0, stops, "rebind cleanup must not STOP a replacement connection")
            assertTrue(updates.last().finished)
            assertEquals("Move interrupted: camera connection changed", updates.last().failure)
        }
    }

    @Test
    fun rejectedSocketWriteStopsRunInsteadOfClaimingTargetWasDispatched() {
        val tx = Tx()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        var rejectedTargets = 0
        var stops = 0
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(c, tx.now) }, { _, _ -> rejectedTargets++; false }, { stops++ })
        runner.start(GimbalProgram(a, b)) { updates += it }
        tx.through(1.0)
        assertEquals(1, rejectedTargets)
        assertEquals(1, stops)
        assertTrue(updates.last().finished)
        assertTrue(updates.last().failure != null)
    }
    @Test
    fun missedPhoneTargetsRetryOnlyAfterEachAxisReportsOutsideTolerance() {
        val target = a.copy(yawDeg = 4.0, zoom = 2.0)
        val early = NativeGimbalFeedback(a, 1.05, 1.05)
        assertFalse(early.retryPhoneAngle(target, 1.0))
        assertFalse(early.retryPhoneZoom(target.zoom, 1.0))
        val late = early.copy(receivedAt = 1.5)
        assertTrue(late.retryPhoneAngle(target, 1.0))
        assertFalse(late.retryPhoneAngle(target, 1.5))
        assertFalse(late.retryPhoneZoom(target.zoom, 1.0))
        assertTrue(late.copy(zoomReceivedAt = 1.5).retryPhoneZoom(target.zoom, 1.0))
        val arrived = NativeGimbalFeedback(target.copy(yawDeg = 3.9, zoom = 1.99), 1.5, 1.5)
        assertFalse(arrived.retryPhoneAngle(target, 1.0))
        assertFalse(arrived.retryPhoneZoom(target.zoom, 1.0))
    }

    @Test
    fun videoStopPreservesTheLiveHandleAndUnsavedTakeButEndsPlayback() {
        assertFalse(recordingEndedDuringPlayback(true, false, teaching = true))
        assertTrue(recordingEndedDuringPlayback(true, false, teaching = false))
        assertFalse(recordingEndedDuringPlayback(false, true, teaching = false))
    }

    @Test
    fun lostPhoneFlipRequiresStableSourceReportsAndCannotClearManualTurns() {
        val pending = GimbalStickMapping(yawTenthDeg = 0, poseSeeded = true).noteRotate180()
        assertEquals(pending, pending.reconcilePhoneTurn(true, 1000, 5000, 5999))
        assertEquals(pending, pending.reconcilePhoneTurn(true, 1000, 5801, 6000))
        val moving = pending.copy(yawTenthDeg = 650)
        assertEquals(moving, moving.reconcilePhoneTurn(true, 1000, 5700, 6000))
        val manual = pending.noteRotate180()
        assertEquals(manual, manual.reconcilePhoneTurn(true, 1000, 5700, 6000))
        val recovered = pending.reconcilePhoneTurn(true, 1000, 5800, 6000)
        assertTrue(recovered.pendingWant180.isEmpty())
        assertFalse(recovered.commanded180 || recovered.holdFace)
    }

    @Test
    fun phoneSteeringOnlyDrivesQualifiedAbsoluteModes() {
        assertTrue(GimbalMode.FOLLOW.supportsPhoneMotion)
        assertTrue(GimbalMode.TILT_LOCKED.supportsPhoneMotion)
        assertFalse(GimbalMode.FPV.supportsPhoneMotion)
        assertFalse(GimbalMode.DIRECTION_LOCK.supportsPhoneMotion)
    }

    /** Every gate that keeps the phone from steering has its own name. */
    @Test
    fun phoneMotionNamesTheGateThatRefusesIt() {
        fun attitude(size: Int, modeByte: Int = 0x86) = ByteArray(size).also { it[6] = modeByte.toByte() }
        val pose = NativeGimbalFeedback(GimbalWaypoint(0.0, 0.0, 1.0, 175.0), 1.0)
        fun gates(live: Boolean = true, tracking: Boolean = false, moving: Boolean = false, turning: Boolean = false,
            zooming: Boolean = false, mode: GimbalMode = GimbalMode.FOLLOW, confirmed: Boolean = true,
            attitude: ByteArray? = attitude(50), feedback: NativeGimbalFeedback? = pose, now: Double = 1.1) =
            PhoneMotionGates(live, tracking, moving, turning, zooming, mode, confirmed, attitude, feedback, now).refusal
        assertNull(gates())
        assertNull(gates(mode = GimbalMode.TILT_LOCKED))
        // The compact report carries no mode, so nothing confirms it there.
        assertNull(gates(confirmed = false, attitude = attitude(49), feedback = pose.copy(nativePitch = NativePitchWire.CONTINUOUS)))
        assertEquals(MotionRefusal.LiveView, gates(live = false))
        assertEquals(MotionRefusal.SubjectTracking, gates(tracking = true))
        assertEquals(MotionRefusal.OtherMove, gates(moving = true))
        assertEquals(MotionRefusal.Turning, gates(turning = true))
        assertEquals(MotionRefusal.Zooming, gates(zooming = true))
        for (mode in listOf(GimbalMode.FPV, GimbalMode.DIRECTION_LOCK)) {
            val refusal = gates(mode = mode, confirmed = false)
            assertEquals(MotionRefusal.Mode(mode), refusal)
            assertTrue(refusal!!.offersFollow)
        }
        assertEquals(MotionRefusal.UnknownMode, gates(confirmed = false, attitude = attitude(50, 0xC6)))
        assertEquals(MotionRefusal.ModeUnconfirmed, gates(confirmed = false))
        assertEquals(MotionRefusal.NoPose, gates(attitude = null, feedback = null))
        assertEquals(MotionRefusal.NoPose, gates(now = 1.31))
        assertEquals(MotionRefusal.PastReach, gates(feedback = pose.copy(pose = pose.pose.copy(pitchDeg = 75.1))))
        // Another length is never read as a position.
        assertEquals(MotionRefusal.UnknownPose, gates(attitude = attitude(52), feedback = null))
    }

    /** The log line carries what a new layout needs: its length, mode bits and bytes. */
    @Test
    fun anUnknownGimbalReportIsLoggedWithItsBytes() {
        val report = ByteArray(52).also { it[0] = 8; it[1] = 7; it[6] = 0x86.toByte(); it[7] = 0xAB.toByte() }
        val line = PhoneMotionGates(live = true, attitude = report, now = 1.0).diagnostics
        assertTrue(line.startsWith("mode=Follow modeFrom=app follow=0 attitude=52 family=2 age=- bytes=08 07 00 00 00 00 86 AB"), line)
    }

    @Test
    fun phoneSteeringKeepsTheInitialPitchBranchAndRejectsLateOrChangedAttitude() {
        val pose = GimbalWaypoint(0.0, 0.0, 1.0, 179.0)
        val wrapped = NativeGimbalFeedback(pose, 1.0)
        val continuous = wrapped.copy(nativePitch = NativePitchWire.CONTINUOUS)
        val target = pose.copy(pitchDeg = -2.0, nativePitchDeg = 181.0)
        // Absolute yaw and pitch over 100 ms. Firmware either wraps to -179 or expects +181.
        assertContentEquals(byteArrayOf(0, 0, 0, 0, 2, -7, 5, 1), wrapped.phoneTarget(target, wrapped, 1.1))
        assertContentEquals(byteArrayOf(0, 0, 0, 0, 18, 7, 5, 1), continuous.phoneTarget(target, continuous, 1.1))
        assertNull(wrapped.phoneTarget(target, continuous, 1.1))
        assertNull(wrapped.phoneTarget(target, wrapped, 1.31))
        assertNull(wrapped.phoneTarget(target.copy(yawDeg = 225.0), wrapped, 1.1))
    }

    @Test
    fun freshPhoneFeedbackAtTiltStopAllowsPanWithoutCommandingPastTheStop() {
        val sample = NativeGimbalFeedback(GimbalWaypoint(0.0, 70.2, 1.0, 109.8), 1.0)
        val bounded = GimbalWaypoint(0.0, 70.0, 1.0, 110.0)
        assertEquals(bounded, sample.phonePose(1.1))
        val right = bounded.copy(yawDeg = 2.0)
        assertContentEquals(byteArrayOf(20, 0, 0, 0, 76, 4, 5, 1), sample.phoneTarget(right, sample, 1.1))
        assertFalse(nativeGimbalTargetIsSafe(right, sample, 1.1))
        assertNull(sample.phoneTarget(sample.pose, sample, 1.1))
        assertNull(sample.phonePose(1.31))
        assertNull(sample.phoneTarget(right, sample, 1.31))
        assertNull(sample.copy(pose = sample.pose.copy(nativePitchDeg = 179.9)).phonePose(1.1))
    }

    @Test
    fun phoneFeedbackAllowsAtMostOneDegreeAndRetainsRawYawShortcutGuard() {
        val sample = NativeGimbalFeedback(GimbalWaypoint(-49.0, -45.0, 1.0, -135.0), 1.0)
        val bounded = GimbalWaypoint(-48.0, -44.0, 1.0, -136.0)
        assertEquals(bounded, sample.phonePose(1.1))
        assertNull(sample.phoneTarget(bounded.copy(yawDeg = 130.96), sample, 1.1))
        for (pose in listOf(sample.pose.copy(yawDeg = -49.1), sample.pose.copy(pitchDeg = 71.1))) {
            val outside = sample.copy(pose = pose)
            assertNull(outside.phonePose(1.1))
            assertNull(outside.phoneTarget(bounded, sample, 1.1))
        }
    }

    @Test
    fun lastMileYawGateRejectsLongShortcutAndExactlyHalfTurn() {
        val selfie = NativeGimbalFeedback(a.copy(yawDeg = 225.0), 1.0)
        assertFalse(nativeGimbalTargetIsSafe(a.copy(yawDeg = 28.7), selfie, 1.1))
        assertFalse(nativeGimbalTargetIsSafe(a.copy(yawDeg = 45.0), selfie, 1.1))
        assertTrue(nativeGimbalTargetIsSafe(a.copy(yawDeg = 45.1), selfie, 1.1))
        assertTrue(nativeGimbalTargetIsSafe(a.copy(yawDeg = 126.85), selfie, 1.1))
        assertFalse(nativeGimbalTargetIsSafe(a.copy(yawDeg = 126.85), selfie, 1.31))
        assertFalse(nativeGimbalTargetIsSafe(a.copy(yawDeg = 260.0), selfie, 1.1))
        assertFalse(nativeGimbalTargetIsSafe(a, selfie.copy(pose = a.copy(pitchDeg = -60.0)), 1.1))
    }

    @Test
    fun loopKeepsOneTokenAndCancelFencesTargetsBeforeOrAfterTurnaround() {
        for (cancelAfterReturn in listOf(false, true)) {
            val tx = Tx()
            val head = Head(tx, a)
            val sends = head.sends
            val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
            val events = mutableListOf<String>()
            val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
                { NativeGimbalFeedback(head.pose(), tx.now) }, { next, seconds ->
                    events += "target"
                    head.send(next, seconds)
                }, { events += "stop" })
            val token = runner.start(GimbalProgram(a, b, durationAB = 1.0, loop = true)) { updates += it }
            // Preparation + A hold + one-second move; reverse is dispatched at 3.25s.
            tx.through(if (cancelAfterReturn) 3.3 else 3.2)
            assertEquals(if (cancelAfterReturn) listOf(b, a) else listOf(b), sends.map { it.second })
            assertTrue(updates.all { it.token == token && !it.finished && it.failure == null })
            val countAtCancel = sends.size
            assertTrue(runner.cancel(token))
            tx.schedule(0.0) { events += "manual" }
            tx.through(10.0)
            assertEquals(countAtCancel, sends.size)
            assertEquals(listOf("stop", "manual"), events.takeLast(2))
            assertFalse(runner.resume(token))
        }
    }

    @Test
    fun loopingRunnerReversesWithoutAnotherPreparationCountdownOrHold() {
        val tx = Tx()
        val head = Head(tx, a)
        val sends = head.sends
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        var stops = 0
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(head.pose(), tx.now) }, head::send, { stops++ })
        val token = runner.start(GimbalProgram(a, b, durationAB = 1.0, loop = true)) { updates += it }
        tx.through(13.0)
        assertTrue(sends.count { it.second == b } >= 3)
        assertTrue(updates.all { it.token == token && !it.finished && it.failure == null })
        assertEquals(0, stops)
        val firstReturn = sends.first { it.second == a }.first
        val nextTake = sends.first { it.first > firstReturn && it.second == b }.first
        assertEquals(1.0, nextTake - firstReturn, 1e-8, "Turnaround adds no verification hold")
        sends.zipWithNext().forEach { (first, next) ->
            assertEquals(if (first.second == a) b else a, next.second)
            assertEquals(1.0, next.first - first.first, 1e-8)
        }
        assertTrue(updates.size <= 67, "Loop progress retains the existing 5 Hz publication bound")
        assertTrue(runner.cancel(token))
        tx.through(13.1)
        assertEquals(1, stops)
    }

    @Test fun zoomPreparationAndLoopUseDistinctTwentyHzLensTargetsWithoutMoreUiProgress() {
        val tx = Tx()
        val zooms = mutableListOf<Pair<Double, Int>>()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        var measuredZoom = 1.7
        val program = GimbalProgram(a, a.copy(zoom = 3.0), a.copy(zoom = 2.0), 1.0, 2.0, loop = true)
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(a.copy(zoom = measuredZoom), tx.now) }, { _, _ -> true }, {},
            sendZoom = { lens, _ ->
                zooms += tx.now to lens
                measuredZoom = CamFov.factorFromLens(lens)!!
                true
            })
        runner.start(program) { updates += it }
        tx.through(2.24)
        assertEquals(listOf(0.25 to CamFov.LENS_1X), zooms, "Preparation applies A once; hold is deduplicated")
        tx.through(11.3)
        zooms.zipWithNext().forEach { (first, next) ->
            assertTrue(next.first - first.first >= 0.05 - 1e-8)
            assertTrue(first.second != next.second)
        }
        for ((time, factor) in listOf(3.2 to 3.0, 5.2 to 2.0, 7.2 to 3.0, 8.2 to 1.0, 9.2 to 3.0, 11.2 to 2.0)) {
            assertTrue(zooms.any { kotlin.math.abs(it.first - time) < 1e-7 && it.second == CamFov.pinchLens(factor) },
                "Saved endpoint $factor must be requested 50 ms before $time + 50 ms")
        }
        assertTrue(updates.size <= 58, "Zoom adds no 20 Hz UI callbacks")
        assertTrue(updates.none { it.finished || it.failure != null })
    }

    @Test fun pauseResumeUsesMeasuredZoomAndCancellationFencesEveryLensCallback() {
        val tx = Tx()
        var measuredZoom = 1.0
        val zooms = mutableListOf<Pair<Double, Int>>()
        val events = mutableListOf<String>()
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(a.copy(zoom = measuredZoom), tx.now, zoomReceivedAt = tx.now) }, { _, _ -> true }, { events += "gimbal stop" },
            sendZoom = { lens, _ -> zooms += tx.now to lens; measuredZoom = CamFov.factorFromLens(lens)!!; true },
            stopZoom = { events += "zoom stop" })
        val token = runner.start(GimbalProgram(a, a.copy(zoom = 3.0), durationAB = 1.0, loop = true)) {}
        tx.through(2.65)
        assertTrue(runner.pause(token))
        tx.through(2.66)
        assertEquals(1, events.count { it == "zoom stop" })
        val pausedCount = zooms.size
        measuredZoom = 1.7
        tx.through(3.1)
        assertEquals(pausedCount, zooms.size)
        assertTrue(runner.resume(token))
        tx.through(3.11)
        assertEquals(CamFov.pinchLens(1.7 + (3.0 - 1.7) * 0.05 / 0.6), zooms.last().second)
        val beforeCancel = zooms.size
        assertTrue(runner.cancel(token))
        tx.schedule(0.0) { events += "manual zoom" }
        tx.through(10.0)
        assertEquals(beforeCancel, zooms.size)
        assertEquals(listOf("zoom stop", "gimbal stop", "manual zoom"), events.takeLast(3))
        zooms.zipWithNext().forEach { (first, next) -> assertTrue(next.first - first.first >= 0.05 - 1e-8) }
    }

    @Test fun resumeCombinesStableAttitudeWithNewerVerifiedLensFeedback() {
        val tx = Tx()
        var measuredZoom = 2.0
        var attitudeAt: Double? = null
        var lastAttitudeAt = 0.0
        var lensAt: Double? = null
        val zooms = mutableListOf<Int>()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            {
                lastAttitudeAt = attitudeAt ?: tx.now
                NativeGimbalFeedback(a.copy(zoom = measuredZoom), lastAttitudeAt, lensAt ?: tx.now)
            },
            { _, _ -> true }, {}, sendZoom = { lens, _ -> zooms += lens; true })
        val token = runner.start(GimbalProgram(a, a.copy(zoom = 3.0), durationAB = 1.0, loop = true)) { updates += it }
        tx.through(2.60)
        assertTrue(runner.pause(token))
        tx.through(2.86)
        attitudeAt = lastAttitudeAt
        lensAt = 2.86
        // The angular stability proof remains fresh, but the lens changes independently.
        tx.through(2.87)
        measuredZoom = 1.0
        lensAt = 2.87
        tx.through(3.08)
        lensAt = 3.08
        assertTrue(runner.resume(token))
        tx.through(3.081)
        assertFalse(updates.last().paused)
        assertEquals(1.0, updates.last().live?.zoom)
        assertEquals(CamFov.pinchLens(1.0 + (3.0 - 1.0) * 0.05 / 0.7), zooms.last(),
            "Resume must use the newer settled lens value, not the angular sample's cached zoom")
    }

    @Test fun rawColorOrFormatChangeStopsZoomEvenWhileTargetIsDeduplicated() {
        for (recording in listOf(false, true)) {
            for (changeColor in listOf(false, true)) {
                val tx = Tx()
                var status = CameraStatus(colorMode = CameraCommands.COLOR_NORMAL, zoomFactor = 1.0, isRecording = recording)
                val model = djiBodyProfile("Osmo Pocket 4 Pro")
                val program = GimbalProgram(a, a.copy(zoom = 6.0), durationAB = 2.0)
                val zooms = mutableListOf<Int>()
                val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
                var stops = 0
                val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
                    { NativeGimbalFeedback(a, tx.now) }, { _, _ -> true }, {},
                    zoomFailure = { nativeProgramZoomFailure(it, model, status) },
                    sendZoom = { lens, _ -> zooms += lens; true }, stopZoom = { stops++ })
                runner.start(program) { updates += it }
                tx.through(0.5)
                status = if (changeColor) status.copy(colorMode = CameraCommands.COLOR_DLOG2)
                    else status.copy(shootingMode = CameraCommands.SHOOT_SLOWMO)
                tx.through(0.6)
                assertEquals(listOf(CamFov.LENS_1X), zooms)
                assertEquals(1, stops)
                assertTrue(updates.last().finished)
                assertEquals(if (changeColor) "Zoom moves are unavailable in D-Log2" else
                    "Saved zoom exceeds the current FORMAT limit", updates.last().failure)
                tx.through(5.0)
                assertEquals(1, zooms.size)
            }
        }
    }

    @Test fun blockedPreparationAndStaleFeedbackNeverEmitFurtherZoom() {
        for (blockedAtStart in listOf(false, true)) {
            val tx = Tx()
            var fresh = true
            var zooms = 0
            var zoomStops = 0
            val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
            val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
                { if (fresh) NativeGimbalFeedback(a, tx.now) else null }, { _, _ -> true }, {},
                zoomFailure = { if (blockedAtStart) "Zoom moves are unavailable in D-Log2" else null },
                sendZoom = { _, _ -> zooms++; true }, stopZoom = { zoomStops++ })
            runner.start(GimbalProgram(a, a.copy(zoom = 3.0), durationAB = 1.0)) { updates += it }
            tx.through(0.5)
            fresh = false
            tx.through(5.0)
            assertEquals(if (blockedAtStart) 0 else 1, zooms)
            assertEquals(if (blockedAtStart) 0 else 1, zoomStops)
            assertTrue(updates.last().finished)
            assertTrue(updates.last().failure != null)
        }
    }

    @Test fun rawColorChangeBeforeFinalVerificationCompletesStillInvalidatesTake() {
        val tx = Tx()
        var status = CameraStatus(colorMode = CameraCommands.COLOR_NORMAL, zoomFactor = 1.0)
        val model = djiBodyProfile("Osmo Pocket 4 Pro")
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(a, tx.now) }, { _, _ -> true }, {},
            zoomFailure = { nativeProgramZoomFailure(it, model, status) }, sendZoom = { _, _ -> true })
        runner.start(GimbalProgram(a, a.copy(zoom = 3.0), durationAB = 1.0)) { updates += it }
        tx.through(3.545)
        assertTrue(updates.none { it.finished })
        status = status.copy(colorMode = CameraCommands.COLOR_DLOG2)
        tx.through(4.0)
        assertTrue(updates.last().finished)
        assertEquals("Zoom moves are unavailable in D-Log2", updates.last().failure)
    }

    @Test fun highRateZoomTracksLinearABCAndLoopLegsAtFiftyHzWithoutExtraUiProgress() {
        for (smoothness in listOf(0.0, 1.0)) {
            val tx = Tx()
            val commands = mutableListOf<Pair<Double, NativeProgramZoomCommand>>()
            val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
            val events = mutableListOf<String>()
            val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
                { NativeGimbalFeedback(a, tx.now, tx.now) }, { _, _ -> true }, { events += "gimbal stop" },
                stopZoom = { events += "zoom stop" }, usesHighRateZoom = true,
                sendNativeZoom = { command, _ -> commands += tx.now to command; true })
            val token = runner.start(GimbalProgram(a, a.copy(zoom = 3.0), a.copy(zoom = 2.0),
                1.1, 1.3, smoothness = smoothness, loop = true)) { updates += it }
            tx.through(2.24)
            assertEquals(listOf<Pair<Double, NativeProgramZoomCommand>>(0.25 to NativeProgramZoomCommand.Position(1.0)), commands)
            tx.through(12.0)
            val tracked = commands.filter { it.second is NativeProgramZoomCommand.Track }
            assertTrue(tracked.size > 400)
            assertEquals(2.27, tracked.first().first, 1e-8, "The first changed target follows RUN by just one sample")
            assertEquals(1.0 + 2.0 * 0.02 / 1.1, (tracked.first().second as NativeProgramZoomCommand.Track).factor, 1e-8)
            val boundaries = listOf(3.35 to 3.0, 4.65 to 2.0, 5.95 to 3.0, 7.05 to 1.0,
                8.15 to 3.0, 9.45 to 2.0, 10.75 to 3.0, 11.85 to 1.0)
            for ((time, command) in tracked) {
                var elapsed = (time - 2.25) % 4.8
                var expected = 1.0
                for ((from, to, duration) in listOf(Triple(1.0, 3.0, 1.1), Triple(3.0, 2.0, 1.3),
                        Triple(2.0, 3.0, 1.3), Triple(3.0, 1.0, 1.1))) {
                    if (elapsed <= duration + 1e-8) { expected = from + (to - from) * (elapsed / duration).coerceIn(0.0, 1.0); break }
                    elapsed -= duration
                }
                val actual = (command as NativeProgramZoomCommand.Track).factor
                assertTrue(kotlin.math.abs(expected - actual) < 1e-7 || boundaries.any {
                    time - it.first in -1e-8..0.02000001 && kotlin.math.abs(actual - it.second) < 1e-8
                }, "time=$time expected=$expected actual=$actual smoothness=$smoothness")
            }
            for ((time, zoom) in boundaries) assertTrue(tracked.any {
                it.first - time in -1e-8..0.02000001 && kotlin.math.abs((it.second as NativeProgramZoomCommand.Track).factor - zoom) < 1e-8
            }, "Every endpoint must be admitted within one sample: $time $zoom")
            tracked.zipWithNext().forEach { (first, next) ->
                assertTrue(next.first - first.first >= 0.02 - 1e-8)
                assertTrue(CamFov.pinchLens((first.second as NativeProgramZoomCommand.Track).factor) !=
                    CamFov.pinchLens((next.second as NativeProgramZoomCommand.Track).factor))
            }
            assertTrue(updates.size <= 61, "Zoom adds no 50 Hz UI callbacks")
            assertTrue(updates.none { it.finished || it.failure != null })
            val count = commands.size
            assertTrue(runner.cancel(token))
            tx.schedule(0.0) { events += "manual" }
            tx.through(14.0)
            assertEquals(count, commands.size)
            assertEquals(listOf("zoom stop", "gimbal stop", "manual"), events)
        }
    }

    @Test fun highRateZoomReachesTheFinalSavedLensBeforeNormalCompletionStopsIt() {
        val tx = Tx()
        val commands = mutableListOf<Pair<Double, NativeProgramZoomCommand>>()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        var stops = 0
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(a, tx.now, tx.now) }, { _, _ -> true }, {},
            usesHighRateZoom = true, sendNativeZoom = { command, _ -> commands += tx.now to command; true }, stopZoom = { stops++ })
        runner.start(GimbalProgram(a, a.copy(zoom = 3.0), durationAB = 1.0)) { updates += it }
        tx.through(5.0)
        assertTrue(updates.last().finished)
        assertEquals(null, updates.last().failure)
        assertEquals(NativeProgramZoomCommand.Track(3.0), commands.last().second)
        assertTrue(commands.last().first in 3.25 - 1e-8..3.27 + 1e-8)
        assertEquals(1, stops)
    }

    @Test fun duplicateLensSamplesAdvanceTheDeadlineAndReleasePendingB() {
        val tx = Tx()
        var reads = 0
        val commands = mutableListOf<Pair<Double, NativeProgramZoomCommand>>()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { reads++; NativeGimbalFeedback(a, tx.now, tx.now) }, { _, _ -> true }, {},
            usesHighRateZoom = true, sendNativeZoom = { command, _ -> commands += tx.now to command; true })
        runner.start(GimbalProgram(a, a.copy(zoom = 1.001), a.copy(zoom = 3.0), 1.0, 1.0)) { updates += it }
        tx.through(3.25)
        assertEquals(1, commands.size, "All A-B samples share the prepared lens tick")
        tx.through(5.0)
        assertTrue(updates.last().finished)
        assertEquals(null, updates.last().failure)
        assertEquals(NativeProgramZoomCommand.Track(3.0), commands.last().second)
        assertTrue(reads < 1_000, "Duplicate targets and retained endpoints cannot create busy polling")
        commands.zipWithNext().forEach { (first, next) -> assertTrue(next.first - first.first >= 0.02 - 1e-8) }
    }

    @Test fun freshAngularReportsCannotKeepHighRateZoomAliveAfterLensReportsStop() {
        val tx = Tx()
        val commands = mutableListOf<NativeProgramZoomCommand>()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        var stops = 0
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(a, tx.now, minOf(tx.now, 2.5)) }, { _, _ -> true }, {},
            usesHighRateZoom = true, sendNativeZoom = { command, _ -> commands += command; true }, stopZoom = { stops++ })
        runner.start(GimbalProgram(a, a.copy(zoom = 3.0), durationAB = 1.0, loop = true)) { updates += it }
        tx.through(3.4)
        assertTrue(updates.last().finished)
        assertEquals("Move interrupted: camera zoom feedback lost", updates.last().failure)
        assertEquals(1, stops)
        val count = commands.size
        tx.through(8.0)
        assertEquals(count, commands.size)
    }

    @Test fun highRatePauseStopsAndResumeTracksLinearlyFromMeasuredZoom() {
        val tx = Tx()
        var measured = 3.0
        val start = a.copy(zoom = measured)
        val commands = mutableListOf<Pair<Double, NativeProgramZoomCommand>>()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        var stops = 0
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(start.copy(zoom = measured), tx.now, kotlin.math.floor(tx.now / 0.4) * 0.4) }, { _, _ -> true }, {},
            usesHighRateZoom = true, sendNativeZoom = { command, _ -> commands += tx.now to command; true }, stopZoom = { stops++ })
        val token = runner.start(GimbalProgram(start, start.copy(zoom = 6.0), durationAB = 2.5)) { updates += it }
        tx.through(3.75)
        assertTrue(runner.pause(token))
        tx.through(3.76)
        assertEquals(1, stops)
        val paused = updates.last().readout!!
        val remaining = kotlin.math.ceil((paused.setDuration - paused.elapsed - 1e-9) * 10) / 10
        val count = commands.size
        measured = 5.2
        tx.through(4.5)
        assertEquals(count, commands.size)
        assertTrue(runner.resume(token))
        tx.through(4.71)
        assertFalse(updates.last().paused)
        val resumed = commands.drop(count)
        assertEquals(NativeProgramZoomCommand.Track(5.2), resumed.first().second)
        for ((time, command) in resumed) {
            val expected = 5.2 + 0.8 * (time - resumed.first().first) / remaining
            assertEquals(expected, (command as NativeProgramZoomCommand.Track).factor, 1e-7)
        }
        assertEquals(1, commands.count { it.second is NativeProgramZoomCommand.Position })
        assertTrue(runner.cancel(token))
        tx.through(4.72)
        assertEquals(2, stops)
    }

    @Test fun rejectedTrackingWriteStopsPriorOwnedZoomAndFencesFurtherWrites() {
        val tx = Tx()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        val commands = mutableListOf<NativeProgramZoomCommand>()
        var stops = 0
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(a, tx.now, tx.now) }, { _, _ -> true }, {}, usesHighRateZoom = true,
            sendNativeZoom = { command, _ -> commands += command; command !is NativeProgramZoomCommand.Track }, stopZoom = { stops++ })
        runner.start(GimbalProgram(a, a.copy(zoom = 3.0), durationAB = 1.0)) { updates += it }
        tx.through(5.0)
        assertEquals(2, commands.size)
        assertEquals(1, stops)
        assertEquals("Move interrupted: zoom command failed", updates.last().failure)
        assertTrue(updates.last().finished)
    }

    @Test fun unconfirmedStartingZoomFailsBeforeTimedMotion() {
        for (duration in listOf(2.5, 10.0)) {
            val tx = Tx()
            val start = a.copy(zoom = 3.0)
            val commands = mutableListOf<NativeProgramZoomCommand>()
            val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
            var targets = 0
            var stops = 0
            val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
                { NativeGimbalFeedback(start.copy(zoom = 1.0), tx.now, tx.now) }, { _, _ -> targets++; true }, {},
                usesHighRateZoom = true, sendNativeZoom = { command, _ -> commands += command; true }, stopZoom = { stops++ })
            runner.start(GimbalProgram(start, start.copy(zoom = 6.0), durationAB = duration)) { updates += it }
            tx.through(3.0)
            assertEquals(0, targets)
            assertEquals(listOf<NativeProgramZoomCommand>(NativeProgramZoomCommand.Position(3.0)), commands)
            assertEquals("Move interrupted: camera did not reach the starting zoom", updates.last().failure)
            assertTrue(updates.last().finished)
            assertEquals(1, stops)
        }
    }

    @Test fun equalZoomLegStopsUntilTheNextChangingLegAndTinyResumeStillTracks() {
        val tx = Tx()
        val commands = mutableListOf<Pair<Double, NativeProgramZoomCommand>>()
        val updates = mutableListOf<NativeGimbalProgramRunner.Progress>()
        val runner = NativeGimbalProgramRunner({ tx.now }, tx::schedule,
            { NativeGimbalFeedback(a, tx.now, tx.now) }, { _, _ -> true }, {}, usesHighRateZoom = true,
            sendNativeZoom = { command, _ -> commands += tx.now to command; true })
        runner.start(GimbalProgram(a, a, a.copy(zoom = 3.0), 1.0, 1.0)) { updates += it }
        tx.through(3.24)
        assertEquals(NativeProgramZoomCommand.Stop, commands.last().second)
        tx.through(5.0)
        assertEquals(NativeProgramZoomCommand.Track(3.0), commands.last().second)
        assertTrue(updates.last().finished)
        assertEquals(null, updates.last().failure)
    }
}
