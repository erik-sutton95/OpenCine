package com.opencapture.opencine.appkit

import android.os.SystemClock
import com.opencapture.opencine.motion.GimbalWaypoint
import com.opencapture.opencine.motion.HeadTrack
import com.opencapture.opencine.motion.HeadTrackNative
import com.opencapture.opencine.motion.HeadTrackNativeSampleGate
import com.opencapture.opencine.motion.HeadTrackStop
import com.opencapture.opencine.motion.MotionBounds
import kotlin.math.atan2
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Main-thread camera adapter. A token owns one connection and must fence any queued commands. */
public interface HeadTrackHost {
    /** Focused, unlocked live view with no manual input, other motion owner or stale picture. */
    public val headTrackCanDrive: Boolean
    public val headTrackStop: HeadTrackStop? get() = null
    /** Recent camera-reported pose, including native pitch. */
    public val freshGimbalWaypoint: GimbalWaypoint?
    public var controlNote: String?
    public fun beginNativeHeadTrack(): Long?
    /** Accept the latest target only. [measuredAt] is elapsed realtime in seconds. */
    public fun updateNativeHeadTrack(target: GimbalWaypoint, token: Long, measuredAt: Double): Boolean
    public fun endNativeHeadTrack(token: Long)
}

public enum class HeadTrackSensorStatus(public val text: String) {
    DISABLED("Head tracking is off."),
    ANDROID_VERSION_TOO_OLD("Head tracking needs Android 13 or newer."),
    NO_COMPATIBLE_EARBUDS("Connect earbuds that share head motion with Android."),
    SENSOR_CONNECTED("Earbuds connected. Face forward and tap Calibrate Head Lock."),
    WAITING_FOR_STILL("Hold still to set forward."),
    TRACKING_ACTIVE("Head lock set. The gimbal follows your head."),
    SENSOR_DISCONNECTED("Earbuds disconnected. Reconnect them and calibrate again."),
}

public data class HeadTrackAxisPose(
    public val yawDeg: Double,
    public val pitchDeg: Double,
    public val rollDeg: Double,
    public val gimbalYawDeg: Double?,
    public val gimbalPitchDeg: Double?,
)

public data class HeadTrackState(
    public val status: HeadTrackSensorStatus = HeadTrackSensorStatus.DISABLED,
    public val statusText: String = status.text,
    public val axisPose: HeadTrackAxisPose? = null,
) {
    public val enabled: Boolean get() = status != HeadTrackSensorStatus.DISABLED
    public val tracking: Boolean get() = status == HeadTrackSensorStatus.TRACKING_ACTIVE
    public val canStop: Boolean get() = tracking || status == HeadTrackSensorStatus.WAITING_FOR_STILL
    public val canRecenter: Boolean get() = axisPose != null && (tracking || status == HeadTrackSensorStatus.SENSOR_CONNECTED)
}

/**
 * Main-thread owner of an explicit head lock. Enabling only observes the earbuds. Every loss of
 * ownership clears the lock, so neither a reconnect nor returning to live view can start a move.
 */
public class HeadphoneMotionBridge(
    private val host: HeadTrackHost,
    bounds: MotionBounds,
    private val backend: HeadTrackSensorBackend,
    private val now: () -> Double = { SystemClock.elapsedRealtimeNanos() / 1e9 },
) : AutoCloseable {
    private val track = HeadTrackNative(bounds)
    private val gate = HeadTrackNativeSampleGate()
    private val snapshot = MutableStateFlow(HeadTrackState())
    public val state: StateFlow<HeadTrackState> = snapshot.asStateFlow()

    private class Sample(val time: Double, val attitude: HeadTrack.Quat, val speed: Double?)
    private var sample: Sample? = null
    private var neutral: HeadTrack.Quat? = null
    private var token: Long? = null
    private var pending = false
    private val armed get() = pending || token != null
    private var connected = false

    public fun setEnabled(enabled: Boolean) {
        if (enabled == state.value.enabled) return
        if (!enabled) {
            gate.invalidate()
            connected = false
            val wasArmed = armed
            clearLock()
            snapshot.value = HeadTrackState()
            backend.stop()
            if (wasArmed) note(HeadTrackSensorStatus.DISABLED.text)
            return
        }
        snapshot.value = HeadTrackState(HeadTrackSensorStatus.NO_COMPATIBLE_EARBUDS)
        backend.start(Subscription(gate.begin()))
    }

    override fun close(): Unit = setEnabled(false)

    private inner class Subscription(private val generation: Long) : HeadTrackSensorBackend.Listener {
        override fun onStatus(status: HeadTrackSensorStatus, spatializerAvailable: Boolean?) {
            if (!gate.isCurrent(generation)) return
            if (status == HeadTrackSensorStatus.SENSOR_CONNECTED) {
                if (connected) return
                connected = true
                snapshot.value = HeadTrackState(status, WAITING_FOR_MOTION)
                return
            }
            connected = false
            val wasArmed = armed
            clearLock()
            val text = when {
                spatializerAvailable != true -> status.text
                status == HeadTrackSensorStatus.SENSOR_DISCONNECTED ->
                    "Earbuds disconnected. Android detects a tracker, but no motion is coming through."
                status == HeadTrackSensorStatus.NO_COMPATIBLE_EARBUDS ->
                    "Android detects a head tracker. Waiting for the earbuds to share motion."
                else -> status.text
            }
            snapshot.value = HeadTrackState(status, text)
            if (wasArmed || status == HeadTrackSensorStatus.SENSOR_DISCONNECTED) note(text)
        }

        override fun onDiscontinuity() {
            if (!gate.isCurrent(generation) || !connected) return
            if (armed) halt("Earbud position changed. Face forward and calibrate again.")
            else resetPreview()
        }

        override fun onSample(measuredAt: Double, attitude: HeadTrack.Quat, speedRadPerSec: Double?) {
            if (!connected || !gate.isCurrent(generation)) return
            val time = now()
            // Check the previous measurement before replacing it. The main thread may have
            // missed the watchdog tick during a gap in delivery.
            expire(time)
            if (!gate.accepts(generation, measuredAt, time) || measuredAt <= (sample?.time ?: Double.NEGATIVE_INFINITY)) return
            val norm = attitude.w * attitude.w + attitude.x * attitude.x + attitude.y * attitude.y + attitude.z * attitude.z
            if (norm !in 0.999..1.001) {
                onDiscontinuity()
                return
            }
            if (neutral == null) neutral = attitude
            val next = Sample(measuredAt, attitude, speedRadPerSec?.takeIf { it >= 0.0 && it.isFinite() })
            sample = next
            if (armed) drive(next) else publishPose(next)
        }

        override fun onTick() {
            if (gate.isCurrent(generation)) tick()
        }
    }

    public fun calibrateOrStop() {
        if (armed) stop() else calibrate()
    }

    /** Rebase at the current pose, never command a move to mechanical center or arm an idle camera. */
    public fun recenter() {
        if (!connected || pending) return
        expire(now())
        val current = sample ?: return
        if (token != null) {
            clearLock()
            sample = current
            calibrate()
        } else {
            neutral = current.attitude
            publishPose(current)
        }
    }

    private fun calibrate() {
        if (!connected) return
        expire(now())
        val current = sample ?: return note(WAITING_FOR_MOTION)
        pending = true
        drive(current)
    }

    public fun stop() {
        if (armed) halt("Head lock cleared. Tap Calibrate Head Lock to start again.")
    }

    public fun onFocusLost() {
        if (armed) halt("Head tracking stopped. Return to live view and calibrate again.")
    }

    public fun updateCanDrive(): Unit = tick()

    /** Called even if the earbuds stop producing events. Never replay a cached target. */
    public fun tick() {
        expire(now())
        if (!armed || !allowed()) return
        if (token != null && livePose() == null) halt(GIMBAL_LOST)
    }

    private fun livePose(): GimbalWaypoint? = host.freshGimbalWaypoint?.takeIf {
        it in track.bounds && it.zoom.isFinite() && it.nativePitchDeg?.let { pitch -> pitch in -180.0..180.0 } == true
    }

    private fun resetPreview() {
        sample = null
        neutral = null
        snapshot.value = HeadTrackState(HeadTrackSensorStatus.SENSOR_CONNECTED, WAITING_FOR_MOTION)
    }

    private fun expire(time: Double) {
        val last = sample ?: return
        if (HeadTrackNative.headSampleIsFresh(last.time, time)) return
        if (armed) halt(MOTION_LOST)
        else resetPreview()
    }

    private fun allowed(): Boolean {
        val stop = host.headTrackStop
        if (stop != null) halt(stop.note)
        else if (!host.headTrackCanDrive) onFocusLost()
        return armed
    }

    private fun drive(current: Sample) {
        if (!allowed()) return
        var live = livePose()
        if (pending) {
            val result = track.center(live, gyroLookRight = current.speed ?: Double.NaN)
            if (!result.ok) {
                val status = HeadTrackSensorStatus.WAITING_FOR_STILL
                val text = if (result == HeadTrack.CenterResult.WAITING_FOR_GIMBAL) "Waiting for gimbal position." else status.text
                if (state.value.statusText != text) note(text)
                snapshot.value = HeadTrackState(status, text)
                return
            }
            neutral = current.attitude
            val acquired = host.beginNativeHeadTrack()
                ?: return halt(host.headTrackStop?.note ?: "Gimbal unavailable. Check live view and calibrate again.")
            if (!pending) {
                host.endNativeHeadTrack(acquired)
                return
            }
            token = acquired
            pending = false
            if (!allowed()) return
            // Capture the acquired connection's own measurement. Never steer back to a
            // different cached preview pose when the first target goes out.
            live = livePose()
            if (!HeadTrackNative.headSampleIsFresh(current.time, now())) return halt(MOTION_LOST)
            if (live != track.origin && !track.center(live).ok) return halt(GIMBAL_LOST)
        }
        val owner = token ?: return
        if (live == null) return halt(GIMBAL_LOST)
        val look = HeadTrack.look(current.attitude, neutral ?: return)
        val target = track.target(look.right, look.up)
        if (target == null || !HeadTrackNative.admits(target, live)) {
            return halt("Head tracking stopped. Face forward and calibrate again.")
        }
        if (!host.updateNativeHeadTrack(target, owner, current.time)) {
            if (token == owner) halt(host.headTrackStop?.note ?: GIMBAL_LOST)
            return
        }
        if (token != owner) return
        if (!state.value.tracking) note(HeadTrackSensorStatus.TRACKING_ACTIVE.text)
        publishPose(current, live, look)
    }

    private fun publishPose(current: Sample, live: GimbalWaypoint? = null, look: HeadTrack.Look? = null) {
        val origin = neutral ?: return
        val head = look ?: HeadTrack.look(current.attitude, origin)
        val relative = origin.conjugate.multiply(current.attitude)
        // Roll about the nose is a readout only. The target uses the nose direction above.
        val roll = HeadTrack.radToDeg(atan2(-relative.rotate(1.0, 0.0, 0.0).third, relative.rotate(0.0, 0.0, 1.0).third))
        val start = track.origin
        val pose = HeadTrackAxisPose(head.right, head.up, roll,
            if (live != null && start != null) HeadTrack.bodyLookRightDeg(live.yawDeg, start.yawDeg) else null,
            if (live != null && start != null) HeadTrack.bodyLookUpDeg(live.pitchDeg, start.pitchDeg) else null)
        val status = if (token != null) HeadTrackSensorStatus.TRACKING_ACTIVE else HeadTrackSensorStatus.SENSOR_CONNECTED
        snapshot.value = HeadTrackState(status, axisPose = pose)
    }

    private fun clearLock() {
        val owner = token
        token = null
        pending = false
        track.reset()
        sample = null
        neutral = null
        if (owner != null) host.endNativeHeadTrack(owner)
    }

    private fun halt(text: String) {
        clearLock()
        snapshot.value = HeadTrackState(HeadTrackSensorStatus.SENSOR_CONNECTED, text)
        note(text)
    }

    private fun note(text: String) {
        if (host.controlNote != text) host.controlNote = text
    }

    private companion object {
        const val WAITING_FOR_MOTION = "Waiting for earbud motion."
        const val MOTION_LOST = "Head motion lost. Check your earbuds and calibrate again."
        const val GIMBAL_LOST = "Gimbal position lost. Check the camera and calibrate again."
    }
}
