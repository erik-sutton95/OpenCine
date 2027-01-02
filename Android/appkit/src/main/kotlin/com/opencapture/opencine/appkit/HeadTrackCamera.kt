package com.opencapture.opencine.appkit

import com.opencapture.opencine.motion.GimbalWaypoint
import com.opencapture.opencine.motion.HeadTrackNative
import com.opencapture.opencine.motion.HeadTrackStop
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Adapts a camera with a suspending angle command to a main-thread [HeadTrackHost]. Each [Drive]
 * must stay bound to the connection that opened it. Its feedback becomes null on loss of control
 * or stale telemetry, and stop must retire any commands still queued by the transport.
 */
public class HeadTrackCamera(
    private val scope: CoroutineScope,
    private val canDrive: () -> Boolean,
    private val idlePose: () -> GimbalWaypoint?,
    private val acquire: () -> Drive?,
    private val presentNote: (String) -> Unit,
    private val refusal: () -> HeadTrackStop? = { null },
) : HeadTrackHost {
    public class Drive(
        public val feedback: () -> GimbalWaypoint?,
        public val aim: suspend (GimbalWaypoint) -> Boolean,
        public val stop: () -> Unit,
    )

    private var generation = 0L
    private var drive: Drive? = null
    private var command: Job? = null
    private var commandTime: Double? = null
    private var rejected = false

    override val headTrackCanDrive: Boolean get() = scope.isActive && canDrive()
    override val headTrackStop: HeadTrackStop? get() = when {
        rejected -> HeadTrackStop("aim", "The gimbal stopped responding. Check the camera and calibrate again.")
        drive == null -> refusal()
        else -> null
    }
    override val freshGimbalWaypoint: GimbalWaypoint?
        get() {
            val active = drive ?: return idlePose()
            return active.feedback()
        }
    override var controlNote: String? = null
        set(value) {
            field = value
            if (value != null) presentNote(value)
        }

    override fun beginNativeHeadTrack(): Long? {
        if (drive != null || !headTrackCanDrive || headTrackStop != null) return null
        drive = acquire() ?: return null
        return ++generation
    }

    override fun updateNativeHeadTrack(target: GimbalWaypoint, token: Long, measuredAt: Double): Boolean {
        val active = drive ?: return false
        if (token != generation || !headTrackCanDrive || rejected) return false
        // Never queue a backlog of old poses. The next fresh sample will get the next free slot.
        if (command?.isActive == true) return HeadTrackNative.headSampleIsFresh(commandTime, measuredAt)
        commandTime = measuredAt
        command = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            val accepted = try {
                active.aim(target)
            } catch (cancelled: CancellationException) {
                if (token == generation && drive === active) rejected = true
                throw cancelled
            } catch (_: Exception) {
                false
            }
            if (!accepted && token == generation && drive === active) rejected = true
        }
        return !rejected
    }

    override fun endNativeHeadTrack(token: Long) {
        val active = drive ?: return
        if (token != generation) return
        drive = null
        rejected = false
        command?.cancel()
        command = null
        commandTime = null
        active.stop()
    }
}
