package com.opencapture.opencine.appkit

import com.opencapture.opencine.motion.GimbalWaypoint
import com.opencapture.opencine.motion.HeadTrack
import com.opencapture.opencine.motion.HeadTrackStop
import com.opencapture.opencine.motion.MotionBounds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.test.runTest
import kotlin.math.PI
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class HeadphoneMotionBridgeTest {
    private class Camera : HeadTrackHost {
        override var headTrackCanDrive = true
        override var headTrackStop: HeadTrackStop? = null
        override var freshGimbalWaypoint: GimbalWaypoint? = GimbalWaypoint(15.0, 5.0, 2.0, 175.0)
        override var controlNote: String? = null
        var admit = true
        var accept = true
        var next = 0L
        var owner: Long? = null
        val ended = mutableListOf<Long>()
        val sent = mutableListOf<Pair<GimbalWaypoint, Double>>()

        override fun beginNativeHeadTrack(): Long? {
            assertNull(owner)
            return if (admit) (++next).also { owner = it } else null
        }

        override fun updateNativeHeadTrack(target: GimbalWaypoint, token: Long, measuredAt: Double): Boolean {
            assertEquals(owner, token)
            sent += target to measuredAt
            return accept
        }

        override fun endNativeHeadTrack(token: Long) {
            assertEquals(owner, token)
            ended += token
            owner = null
        }
    }

    private class Earbuds : HeadTrackSensorBackend {
        var initial = HeadTrackSensorStatus.SENSOR_CONNECTED
        var listener: HeadTrackSensorBackend.Listener? = null
        lateinit var readings: HeadTrackerReadings

        override fun start(listener: HeadTrackSensorBackend.Listener) {
            this.listener = listener
            readings = HeadTrackerReadings(listener)
            listener.onStatus(initial)
        }

        override fun stop() { listener = null }
    }

    private val camera = Camera()
    private val buds = Earbuds()
    private var time = 10.0
    private val bounds = MotionBounds(-48.0..225.0, -44.0..70.0)
    private val bridge = HeadphoneMotionBridge(camera, bounds, buds) { time }
    private val state get() = bridge.state.value
    private val listener get() = checkNotNull(buds.listener)

    private fun sample(yaw: Double = 0.0, pitch: Double = 0.0, roll: Double = 0.0, speed: Double = 0.0) {
        time += 0.02
        val q = HeadTrack.Quat.axisAngle(0.0, 0.0, -1.0, yaw)
            .multiply(HeadTrack.Quat.axisAngle(1.0, 0.0, 0.0, pitch))
            .multiply(HeadTrack.Quat.axisAngle(0.0, 1.0, 0.0, roll))
        listener.onSample(time, q, speed)
    }

    private fun start() {
        bridge.setEnabled(true)
        sample()
        bridge.calibrateOrStop()
        assertTrue(state.tracking)
        assertEquals(1L, camera.owner)
        assertEquals(camera.freshGimbalWaypoint, camera.sent.single().first)
    }

    private fun assertStopped() {
        assertFalse(state.canStop)
        assertNull(camera.owner)
        assertEquals(listOf(1L), camera.ended)
        val count = camera.sent.size
        sample(10.0)
        listener.onTick()
        assertEquals(count, camera.sent.size, "No automatic restart")
    }

    @Test fun oldAndroidAndMissingEarbudsNeverAcquireTheGimbal() {
        assertEquals(HeadTrackSensorStatus.DISABLED, state.status)
        buds.initial = HeadTrackSensorStatus.ANDROID_VERSION_TOO_OLD
        bridge.setEnabled(true)
        assertTrue(state.statusText.contains("Android 13"))
        bridge.calibrateOrStop()
        bridge.setEnabled(false)
        buds.initial = HeadTrackSensorStatus.NO_COMPATIBLE_EARBUDS
        bridge.setEnabled(true)
        listener.onStatus(buds.initial, true)
        val hinted = state.statusText
        listener.onStatus(buds.initial, false)
        assertTrue(hinted != state.statusText)
        bridge.calibrateOrStop()
        bridge.recenter()
        listener.onStatus(HeadTrackSensorStatus.SENSOR_CONNECTED)
        sample()
        assertEquals(HeadTrackSensorStatus.SENSOR_CONNECTED, state.status)
        assertTrue(state.canRecenter)
        assertNull(camera.owner)
        assertTrue(camera.sent.isEmpty())
    }

    @Test fun lockWaitsForMeasuredPoseAndAStillHeadAndMayBeCancelled() {
        bridge.setEnabled(true)
        bridge.calibrateOrStop()
        assertNull(camera.owner)
        val pose = camera.freshGimbalWaypoint
        camera.freshGimbalWaypoint = null
        sample()
        bridge.calibrateOrStop()
        assertTrue(state.statusText.contains("gimbal"))
        camera.freshGimbalWaypoint = pose
        sample(speed = 0.08)
        assertEquals(HeadTrackSensorStatus.WAITING_FOR_STILL, state.status)
        bridge.calibrateOrStop()
        sample()
        assertNull(camera.owner)
        bridge.calibrateOrStop()
        assertTrue(state.tracking)
    }

    @Test fun zeroVelocityRequiresTwoSamplesAndMeasuresTheShortRotationAcrossPi() {
        bridge.setEnabled(true)
        fun event(angle: Double, velocity: Float = 0f) {
            time += 0.02
            buds.readings.receive(floatArrayOf(0f, 0f, angle.toFloat(), 0f, velocity, 0f), time, false)
        }
        event(3.0)
        bridge.calibrateOrStop()
        assertEquals(HeadTrackSensorStatus.WAITING_FOR_STILL, state.status)
        event(PI - 0.0005)
        assertNull(camera.owner, "Rotation without a reported rate is still motion")
        event(PI - 0.0005, 0.1f)
        assertNull(camera.owner, "A reported rate takes precedence")
        event(-PI + 0.0005)
        assertTrue(state.tracking)
        event(-PI + 0.0005 + PI / 18)
        assertEquals(5.0, camera.sent.last().first.yawDeg, 0.001)
        assertEquals(time, camera.sent.last().second)
    }

    @Test fun rollIsDisplayOnlyAndRecenterCapturesBothCurrentPosesWithoutAJump() {
        start()
        sample(12.0, -10.0, 30.0)
        val sent = camera.sent.last().first
        assertEquals(27.0, sent.yawDeg, 1e-9)
        assertEquals(-5.0, sent.pitchDeg, 1e-9)
        assertEquals(185.0, sent.nativePitchDeg!!, 1e-9)
        assertEquals(30.0, assertNotNull(state.axisPose).rollDeg, 1e-9)
        camera.freshGimbalWaypoint = GimbalWaypoint(23.0, -4.0, 2.0, -176.0)
        sample(12.0, -10.0, 30.0)
        assertEquals(8.0, state.axisPose?.gimbalYawDeg)
        assertEquals(-9.0, state.axisPose?.gimbalPitchDeg)
        bridge.recenter()
        assertEquals(listOf(1L), camera.ended)
        assertEquals(2L, camera.owner)
        assertEquals(23.0, camera.sent.last().first.yawDeg, 1e-9)
        assertEquals(-176.0, camera.sent.last().first.nativePitchDeg!!, 1e-9)
        assertEquals(0.0, assertNotNull(state.axisPose).pitchDeg, 1e-9)
        bridge.stop()
        sample(12.0)
        bridge.recenter()
        assertNull(camera.owner, "Recenter alone never arms head tracking")
    }

    @Test fun disconnectAndReconnectRetireTheOldLock() {
        start()
        listener.onStatus(HeadTrackSensorStatus.SENSOR_DISCONNECTED)
        assertEquals(HeadTrackSensorStatus.SENSOR_DISCONNECTED, state.status)
        assertNull(state.axisPose)
        sample(5.0)
        listener.onStatus(HeadTrackSensorStatus.SENSOR_CONNECTED)
        assertStopped()
    }

    @Test fun discoverySubscribesToAnAlreadyConnectedPairAndNeverHandsItsLockToAnotherPair() {
        buds.initial = HeadTrackSensorStatus.NO_COMPATIBLE_EARBUDS
        bridge.setEnabled(true)
        val unavailable = Any()
        val first = Any()
        val second = Any()
        val attached = mutableListOf(unavailable, first)
        var streaming: Any? = null
        val discovery = HeadTrackerDiscovery(listener, { attached }, subscribe = { sensor ->
            assertNull(streaming, "Only one pair at a time")
            if (sensor !== unavailable) streaming = sensor
            streaming != null
        }, unsubscribe = { streaming = null })
        discovery.discover(spatializerAvailable = false)
        assertEquals(first, streaming)
        sample()
        bridge.calibrateOrStop()
        attached += second
        discovery.connected(first)
        discovery.connected(second)
        discovery.discover(spatializerAvailable = true)
        discovery.disconnected(unavailable)
        assertEquals(first, streaming)
        assertTrue(state.tracking)
        discovery.disconnected(first)
        assertEquals(second, streaming)
        assertStopped()
        discovery.close()
        discovery.connected(first)
        discovery.discover(spatializerAvailable = true)
        assertNull(streaming)
    }

    @Test fun discontinuityStopsBeforeEvenASmallJumpAndDropsPendingCalibration() {
        start()
        time += 0.02
        buds.readings.receive(floatArrayOf(0f, 0f, 0.1f, 0f, 0f, 0f), time, true)
        assertTrue(camera.controlNote.orEmpty().contains("calibrate again"))
        assertEquals(1, camera.sent.size)
        assertStopped()
        sample(speed = 1.0)
        bridge.calibrateOrStop()
        listener.onDiscontinuity()
        sample()
        assertNull(camera.owner)
    }

    @Test fun firstDiscontinuousReadingStartsAPreviewWithoutReportingALostLock() {
        bridge.setEnabled(true)
        buds.readings.receive(FloatArray(6), time, true)
        assertNull(camera.controlNote)
        assertTrue(state.canRecenter)
        bridge.calibrateOrStop()
        assertNull(camera.owner)
        time += 0.02
        buds.readings.receive(FloatArray(6), time, false)
        assertTrue(state.tracking)
        time += 0.02
        buds.readings.receive(FloatArray(0), time, true)
        assertNull(state.axisPose)
        assertStopped()
    }

    @Test fun invalidHeadOrGimbalPoseReleasesTheOwnerInsteadOfShowingInvalidDials() {
        start()
        time += 0.02
        listener.onSample(time, HeadTrack.Quat(Double.NaN, 0.0, 0.0, 0.0), 0.0)
        assertNull(state.axisPose)
        assertStopped()
        bridge.calibrateOrStop()
        camera.freshGimbalWaypoint = camera.freshGimbalWaypoint?.copy(nativePitchDeg = Double.NaN)
        listener.onTick()
        assertNull(camera.owner)
        assertEquals(listOf(1L, 2L), camera.ended)
    }

    @Test fun watchdogStopsOnSilenceWithoutReplayingTheLastMeasurement() {
        start()
        time += 0.2
        listener.onTick()
        assertTrue(state.tracking)
        assertEquals(1, camera.sent.size)
        time += 0.001
        listener.onTick()
        assertNull(state.axisPose)
        assertStopped()
    }

    @Test fun latePumpCannotHideAGapOrReplayOldOrFutureEvents() {
        start()
        listener.onSample(time - 0.01, HeadTrack.Quat.identity, 0.0)
        listener.onSample(time + 0.01, HeadTrack.Quat.identity, 0.0)
        time += 0.21
        sample(5.0)
        assertEquals(1, camera.sent.size)
        assertStopped()
    }

    @Test fun focusLossStopsImmediatelyAndCancelsAHoldStillRequest() {
        start()
        bridge.onFocusLost()
        assertStopped()
        sample(speed = 0.5)
        bridge.calibrateOrStop()
        bridge.onFocusLost()
        sample()
        assertNull(camera.owner)
    }

    @Test fun lossOfDrivePermissionAndManualTakeoverNeedExplicitRearming() {
        start()
        camera.headTrackCanDrive = false
        bridge.updateCanDrive()
        camera.headTrackCanDrive = true
        assertStopped()
        bridge.calibrateOrStop()
        camera.headTrackCanDrive = false
        sample(20.0)
        assertEquals(listOf(1L, 2L), camera.ended)
    }

    @Test fun lastingHostRefusalIsReportedOnceAndReleaseOfTheGateDoesNotResume() {
        start()
        camera.headTrackStop = HeadTrackStop("mode", "Choose Follow first.")
        listener.onTick()
        assertEquals("Choose Follow first.", camera.controlNote)
        camera.headTrackStop = null
        assertStopped()
    }

    @Test fun targetJumpAndLossOfFeedbackNeverDispatchAnotherTarget() {
        start()
        sample(46.0)
        assertEquals(1, camera.sent.size)
        assertStopped()
        bridge.calibrateOrStop()
        camera.freshGimbalWaypoint = null
        listener.onTick()
        assertNull(camera.owner)
        assertEquals(2, camera.sent.size)
    }

    @Test fun commandRefusalCannotRetryBehindTheOperatorsBack() {
        camera.admit = false
        bridge.setEnabled(true)
        sample()
        bridge.calibrateOrStop()
        assertFalse(state.canStop)
        camera.admit = true
        sample()
        assertTrue(camera.sent.isEmpty())
        camera.accept = false
        bridge.calibrateOrStop()
        assertStopped()
    }

    @Test fun toggleOffReleasesExactlyOnceAndFencesQueuedCallbacksAfterRestart() {
        start()
        val old = listener
        bridge.setEnabled(false)
        bridge.close()
        assertNull(buds.listener)
        assertEquals(HeadTrackSensorStatus.DISABLED, state.status)
        assertEquals(state.statusText, camera.controlNote)
        assertEquals(listOf(1L), camera.ended)
        bridge.setEnabled(true)
        old.onSample(time, HeadTrack.Quat.identity, 0.0)
        bridge.calibrateOrStop()
        assertNull(camera.owner)
        sample()
        bridge.calibrateOrStop()
        old.onDiscontinuity()
        old.onStatus(HeadTrackSensorStatus.SENSOR_DISCONNECTED)
        assertEquals(2L, camera.owner)
        bridge.calibrateOrStop()
        assertEquals(listOf(1L, 2L), camera.ended)
    }

    @Test fun slowCameraNeverQueuesOldPositionsAndStopsIfTheCommandStalls() = runTest {
        val pose = GimbalWaypoint(20.0, 7.0, 1.0, -7.0)
        val reply = CompletableDeferred<Boolean>()
        val sent = mutableListOf<GimbalWaypoint>()
        var held = false
        val host = HeadTrackCamera(this, { true }, { camera.freshGimbalWaypoint }, acquire = {
            held = true
            HeadTrackCamera.Drive({ pose }, { sent += it; reply.await() }, { held = false })
        }, presentNote = {})
        val motion = HeadphoneMotionBridge(host, bounds, buds) { time }
        motion.setEnabled(true)
        sample()
        motion.calibrateOrStop()
        assertTrue(held)
        sample(5.0)
        assertEquals(listOf(pose), sent, "The first target holds the acquired pose")
        time += 0.1
        sample(10.0)
        time += 0.09
        sample(15.0)
        assertFalse(held)
        assertFalse(motion.state.value.canStop)
        reply.complete(true)
        sample(20.0)
        assertEquals(listOf(pose), sent)
    }

    @Test fun aRejectedAsynchronousCommandAndMissingBoundFeedbackCannotFallBackToIdleTelemetry() = runTest {
        var feedback = camera.freshGimbalWaypoint
        var released = 0
        val reply = CompletableDeferred<Boolean>()
        val host = HeadTrackCamera(this, { true }, { camera.freshGimbalWaypoint }, acquire = {
            HeadTrackCamera.Drive({ feedback }, { reply.await() }, { released++ })
        }, presentNote = { camera.controlNote = it })
        val motion = HeadphoneMotionBridge(host, bounds, buds) { time }
        motion.setEnabled(true)
        sample()
        motion.calibrateOrStop()
        assertTrue(motion.state.value.tracking)
        reply.complete(false)
        testScheduler.runCurrent()
        listener.onTick()
        assertEquals(1, released)
        assertFalse(motion.state.value.canStop)
        assertTrue(camera.controlNote.orEmpty().contains("gimbal"))
        feedback = null
        sample()
        motion.calibrateOrStop()
        assertEquals(2, released)
        assertFalse(motion.state.value.canStop)
    }
}
