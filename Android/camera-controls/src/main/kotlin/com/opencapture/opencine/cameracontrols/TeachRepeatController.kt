package com.opencapture.opencine.cameracontrols

import android.content.Context
import android.content.SharedPreferences
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.core.content.edit
import com.opencapture.opencine.motion.GimbalPath
import com.opencapture.opencine.motion.GimbalWaypoint
import com.opencapture.opencine.motion.MotionAxis
import com.opencapture.opencine.motion.MotionCapabilities
import com.opencapture.opencine.motion.MotionFollowWatch
import com.opencapture.opencine.motion.PhoneLook
import com.opencapture.opencine.motion.PhoneLookFilter
import com.opencapture.opencine.motion.TaughtMove
import com.opencapture.opencine.motion.TeachRepeat
import com.opencapture.opencine.motion.TeachRepeat.Phase
import com.opencapture.opencine.vocabulary.CameraCommands
import com.opencapture.opencine.vocabulary.CameraLabelProfile
import com.opencapture.opencine.vocabulary.GimbalMode
import com.opencapture.opencine.vocabulary.MotionRefusal
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/** One run on a single live connection. Only measured, fresh poses may enter a take. */
interface TeachRepeatCamera {
    val key: String
    val current: Boolean
    val capabilities: MotionCapabilities
    /** The time between two targets. */
    val intervalMs: Long get() = 40L
    val maxZoom: Double? get() = null
    val zoomReceivedAt: Double? get() = null
    /** True when ready, false while the camera turns, null if a turn cannot be done safely. */
    suspend fun prepareFacing(selfie: Boolean): Boolean? = true
    suspend fun feedback(): GimbalWaypoint?
    suspend fun aim(target: GimbalWaypoint, zoom: Double?): Boolean
    fun stop()
}

/** What the panel asks the camera when a run cannot start. An app that cannot tell keeps the
 * defaults and the general message. */
interface TeachRepeatGate {
    /** The gate that keeps a run from starting, null when there is none or the app cannot tell. */
    val refusal: MotionRefusal? get() = null
    /** Sends the camera's Follow mode, false when the app cannot. [refusal] clears once the camera reports it. */
    fun requestFollow(): Boolean = false
    /** One line for each start, refusal and stop. The app adds what the camera last reported. */
    fun log(event: String) = Unit
}

/** The outcome of one look at the camera while it changes to Follow. */
internal sealed interface FollowWait {
    data object Ready : FollowWait
    data class Ended(val refusal: MotionRefusal) : FollowWait
}

/** Null keeps waiting. The mode change itself can move the head, so a run starts from a settled pose. */
internal fun followWait(waited: Double, refusal: MotionRefusal?): FollowWait? = when (refusal) {
    null -> FollowWait.Ready.takeIf { waited >= 0.5 }
    MotionRefusal.LiveView, MotionRefusal.OtherMove, MotionRefusal.SubjectTracking -> FollowWait.Ended(refusal)
    is MotionRefusal.Mode, MotionRefusal.ModeUnconfirmed, MotionRefusal.UnknownMode ->
        FollowWait.Ended(MotionRefusal.FollowNotConfirmed).takeIf { waited >= 3.0 }
    else -> FollowWait.Ended(refusal).takeIf { waited >= 3.0 }
}

/** Main-thread owner. The UI, sensor, gamepad and manual takeover all address this one run. */
class TeachRepeatController(
    context: Context,
    private val storage: SharedPreferences,
    private val keyPrefix: String,
    private val gate: TeachRepeatGate = object : TeachRepeatGate {},
    private val bind: (teaching: Boolean) -> TeachRepeatCamera?,
) {
    private val app = context.applicationContext
    internal var editorCamera by mutableStateOf<String?>(null)
        private set
    internal var saved by mutableStateOf<TaughtMove?>(null)
        private set
    internal var phase by mutableStateOf(Phase.IDLE)
        private set
    internal var limitedAxis by mutableStateOf<MotionAxis?>(null)
        private set
    internal var seconds by mutableIntStateOf(0)
        private set
    internal var message by mutableIntStateOf(0)
        private set
    /** The card's selected tab. It stays while the app runs, so the card reopens where it was. */
    internal var phoneTab by mutableStateOf(false)
    /** Where the operator dragged the steering buttons. They start at the left of the picture. */
    internal var stackCenter by mutableStateOf<Offset?>(null)
    /** Seconds between Play path, or the armed click, and the approach. */
    internal var startDelay by mutableIntStateOf(0)
    /** Why the last start or run ended, when it has a name. It replaces [message]. */
    internal var refusal by mutableStateOf<MotionRefusal?>(null)
        private set
    /** Counts what the controller told the operator. The same message twice is two notices, so a
     * repeated tap shows. */
    internal var notice by mutableIntStateOf(0)
        private set
    /** Waiting for the camera to report Follow. Nothing moves yet. */
    internal var switching by mutableStateOf(false)
        private set
    internal var includesZoom by mutableStateOf(false)
        private set
    private var run by mutableStateOf<Run?>(null)
    val active: Boolean get() = run != null
    internal val awaitingSave: Boolean get() = run?.pending != null
    private var wanted: Request? = null
    private var following: Job? = null

    /** A start the operator asked for, kept while the camera changes to Follow. */
    private class Request(val move: TaughtMove?, val delaySeconds: Int, val remote: Boolean, val steer: Boolean) {
        val name get() = if (move != null) "play" else if (steer) "steer" else "teach"
    }

    private class Run(val camera: TeachRepeatCamera, val remoteId: Int?, val name: String) {
        val engine = TeachRepeat(camera.capabilities)
        var teachRequested = false
        var center = false
        var lastMeasured: GimbalWaypoint? = null
        var pending by mutableStateOf<TaughtMove?>(null)
        var job: Job? = null
    }

    internal fun closeEditor() {
        cancel()
        editorCamera = null
    }

    internal fun open(cameraId: String) {
        editorCamera = cameraId
        saved = storage.getString(keyPrefix + cameraId, null)?.let { TaughtMove.decode(it) }
        message = 0
        refusal = null
        wanted = null
    }

    private fun say(text: Int, reason: MotionRefusal? = null) {
        message = text
        refusal = reason
        notice += 1
    }

    private fun refuse(event: String, reason: MotionRefusal?, otherwise: Int) {
        gate.log("$event refused: ${reason?.token ?: "no feedback"}")
        say(otherwise, reason)
    }

    /** Asks the camera for Follow and repeats the refused start once the camera reports it. */
    internal fun switchToFollow(model: GimbalChromeHost) {
        val request = wanted ?: return
        if (active || switching || refusal?.offersFollow != true) return
        if (!gate.requestFollow()) {
            refuse("follow", gate.refusal ?: MotionRefusal.FollowNotConfirmed, R.string.teach_not_ready)
            return
        }
        gate.log("follow requested")
        switching = true
        say(R.string.motion_switching)
        val since = now()
        following = CoroutineScope(Dispatchers.Main.immediate).launch {
            var step: FollowWait? = null
            while (step == null) {
                delay(50)
                step = followWait(now() - since, gate.refusal)
            }
            switching = false
            when (step) {
                FollowWait.Ready -> {
                    gate.log("follow confirmed")
                    start(model, request.move, request.delaySeconds, request.remote, request.steer)
                }
                is FollowWait.Ended -> {
                    gate.log("follow not confirmed: ${step.refusal.token}")
                    say(R.string.teach_not_ready, step.refusal)
                }
            }
        }
    }

    internal fun start(model: GimbalChromeHost, move: TaughtMove? = null, delaySeconds: Int = 0,
        remote: Boolean = false, steer: Boolean = false) {
        if (active || switching) return
        val request = Request(move, delaySeconds, remote, steer)
        wanted = request
        val remoteId = if (remote) GimbalGamepad.remoteId() else null
        if (remote && remoteId == null) {
            say(R.string.teach_no_remote)
            return
        }
        val camera = bind(move == null)
        if (camera == null || camera.key != editorCamera || !camera.current) {
            camera?.stop()
            refuse(request.name, gate.refusal, R.string.teach_not_ready)
            return
        }
        val owner = Run(camera, remoteId, request.name)
        run = owner
        phase = if (steer) Phase.STEERING else Phase.IDLE
        message = 0
        refusal = null
        gate.log("${request.name} started")
        owner.job = CoroutineScope(Dispatchers.Main.immediate).launch {
            var result = R.string.teach_interrupted
            var stall: MotionRefusal? = null
            val watch = MotionFollowWatch()
            val phone = if (move == null) PhoneOrientation(app, model) else null
            val engine = owner.engine
            try {
                if (phone != null) {
                    result = R.string.teach_no_motion
                    if (!phone.start()) return@launch
                    val deadline = now() + 1
                    while (phone.look == null && now() < deadline) delay(20)
                    if (phone.look == null) return@launch
                }
                result = R.string.teach_not_ready
                val initial = camera.feedback() ?: return@launch
                if (run !== owner || !camera.current) return@launch
                includesZoom = move?.changesZoom ?: (!steer && camera.maxZoom != null)
                fun measured(pose: GimbalWaypoint) = if (includesZoom) pose else pose.copy(zoom = 1.0)
                val desiredFacing = move?.startSelfie
                var facingReady = desiredFacing == null
                var turnStarted: Double? = null
                if (move == null) {
                    val look = phone?.calibrate() ?: return@launch
                    val ready = if (steer) engine.steer(now(), measured(initial), look)
                        else engine.teach(now(), measured(initial), look, model.gimbalPoseInvertPan.value)
                    if (!ready) return@launch
                } else {
                    if (move.changesZoom) result = R.string.teach_zoom_unavailable
                    if (!engine.play(move, now(), initial, delaySeconds, remote, camera.maxZoom)) return@launch
                }
                result = R.string.teach_interrupted
                phase = engine.phase
                seconds = engine.remaining
                var last = now()
                while (isActive && run === owner && camera.current) {
                    // A phone that steers sets the pace: its newest sample goes out at once.
                    if (phone == null) delay(camera.intervalMs) else phone.awaitSample(last, camera.intervalMs)
                    last = now()
                    if (!camera.current) break
                    val pose = camera.feedback() ?: break
                    if (!isActive || run !== owner || !camera.current || model.liveGimbalPanel != LiveGimbalPanel.EDITOR) break
                    val limit = camera.maxZoom
                    if (owner.teachRequested) {
                        includesZoom = limit != null
                        if (!engine.teach(now(), measured(pose), phone?.look ?: break, model.gimbalPoseInvertPan.value)) break
                        owner.teachRequested = false
                    }
                    val live = measured(pose)
                    if (includesZoom && limit == null) {
                        result = R.string.teach_zoom_unavailable
                        break
                    }
                    val time = now()
                    if (owner.center) {
                        engine.recenter(live, phone?.look ?: break, model.gimbalPoseInvertPan.value)
                        owner.center = false
                    }
                    val target = engine.tick(time, live, phone?.look, limit, camera.zoomReceivedAt, facingReady)
                    phase = engine.phase
                    limitedAxis = engine.limit
                    // Only a fresh, released approach can turn the head, never arming or countdown.
                    if (phase == Phase.APPROACH && desiredFacing != null && !facingReady) {
                        if (turnStarted == null) turnStarted = time
                        val ready = if (time - turnStarted <= 5.0) camera.prepareFacing(desiredFacing) else null
                        if (ready == null) {
                            result = R.string.motion_facing_failed
                            break
                        }
                        facingReady = ready
                    }
                    seconds = if (phase == Phase.COUNTDOWN) engine.remaining else engine.elapsed.toInt()
                    if (phase == Phase.FINISHED) {
                        result = R.string.teach_finished
                        break
                    }
                    if (phase == Phase.STOPPED) break
                    if (phase == Phase.TEACHING) owner.lastMeasured = live
                    if (phase == Phase.TEACHING && seconds == 120) {
                        finishCapture(owner)
                        return@launch
                    }
                    if (target != null && !camera.aim(target, engine.zoom)) break
                    // At a stop the target can rest beyond what the head reaches. That is a limit, not a stall.
                    if (watch.stalled(target.takeIf { engine.limit == null }, live, time)) {
                        stall = MotionRefusal.NotFollowing
                        break
                    }
                }
            } finally {
                phone?.stop()
                if (run === owner && owner.pending == null) finish(owner, result, stall)
            }
        }
    }

    internal fun recordSteering() {
        if (phase == Phase.STEERING) run?.teachRequested = true
    }

    internal fun manualZoom() {
        if (phase != Phase.TEACHING && phase != Phase.STEERING) cancel()
    }

    internal fun center() { run?.center = true }
    internal fun prepareForRecordConfirmation() {
        val owner = run ?: return
        if (phase == Phase.TEACHING) finishCapture(owner) else cancel()
    }

    // Stop at the last fresh tick. The time limit and REC dialog both leave the
    // operator a Save/Cancel choice without replacing the existing move.
    private fun finishCapture(owner: Run) {
        if (owner.pending != null) return
        val camera = owner.camera
        if (camera.key == editorCamera && camera.current && (!includesZoom || camera.maxZoom != null)) {
            owner.pending = owner.engine.save(now(), owner.lastMeasured)
        }
        if (owner.pending == null) finish(owner, R.string.teach_not_saved)
        else {
            limitedAxis = null
            camera.stop()
        }
        owner.job?.cancel()
    }

    internal fun save() {
        val owner = run ?: return
        if (phase != Phase.TEACHING || owner.camera.key != editorCamera) return
        finishCapture(owner)
        val take = owner.pending ?: return
        finish(owner, R.string.teach_saved)
        storage.edit { putString(keyPrefix + owner.camera.key, take.encode()) }
        saved = take
    }

    internal fun remotePress(deviceId: Int): Boolean {
        val owner = run?.takeIf { it.remoteId == deviceId } ?: return false
        if (!owner.camera.current || owner.engine.phase != Phase.ARMED) {
            cancel()
        } else {
            owner.engine.trigger(now())
            phase = owner.engine.phase
            seconds = owner.engine.remaining
        }
        return true
    }

    internal fun remoteDisconnected(deviceId: Int? = null) {
        val id = run?.remoteId ?: return
        if (deviceId == null || deviceId == id) cancel()
    }

    fun cancel() {
        if (switching) {
            following?.cancel()
            switching = false
            gate.log("stopped")
            say(R.string.teach_stopped)
        }
        val owner = run ?: return
        finish(owner, R.string.teach_stopped)
        owner.job?.cancel()
    }

    private fun finish(owner: Run, result: Int, stall: MotionRefusal? = null) {
        run = null
        owner.engine.cancel()
        if (owner.pending == null) owner.camera.stop()
        phase = Phase.IDLE
        limitedAxis = null
        // The camera is free again here, so a gate that is still closed is what ended the run.
        val reason = stall ?: if (result == R.string.teach_interrupted || result == R.string.teach_not_ready) gate.refusal else null
        // The stick or a waypoint move took over. The operator did that.
        val taken = reason == MotionRefusal.OtherMove
        gate.log("${owner.name} ended: ${reason?.token ?: app.resources.getResourceEntryName(result)}")
        say(if (taken) R.string.teach_stopped else result, reason.takeUnless { taken })
    }

    private fun now() = SystemClock.elapsedRealtimeNanos() / 1e9
}

/** One sentence with the reason and the way out, in the camera's own mode names: the resource and its arguments. */
internal fun MotionRefusal.sentence(profile: CameraLabelProfile): Pair<Int, List<String>> {
    val follow = GimbalMode.FOLLOW.label(profile)
    return when (this) {
        MotionRefusal.LiveView -> R.string.motion_refused_live_view to emptyList()
        is MotionRefusal.Mode -> R.string.motion_refused_mode to listOf(mode.label(profile), follow)
        MotionRefusal.UnknownMode -> R.string.motion_refused_unknown_mode to listOf(follow)
        MotionRefusal.ModeUnconfirmed -> R.string.motion_refused_mode_unconfirmed to emptyList()
        MotionRefusal.FollowNotConfirmed -> R.string.motion_refused_follow to listOf(follow)
        MotionRefusal.UnknownPose -> R.string.motion_refused_unknown_pose to emptyList()
        MotionRefusal.NoPose -> R.string.motion_refused_no_pose to emptyList()
        MotionRefusal.PastReach -> R.string.motion_refused_past_reach to emptyList()
        MotionRefusal.SubjectTracking -> R.string.motion_tracking_blocked to emptyList()
        MotionRefusal.OtherMove -> R.string.motion_refused_other_move to emptyList()
        MotionRefusal.Turning -> R.string.motion_refused_turning to emptyList()
        MotionRefusal.Zooming -> R.string.motion_refused_zooming to emptyList()
        MotionRefusal.NotFollowing -> R.string.motion_refused_not_following to emptyList()
    }
}

private class PhoneOrientation(context: Context, private val model: GimbalChromeHost) : SensorEventListener {
    private val poseInvertPan = model.gimbalPoseInvertPan.value
    private val mirrored = model.mirrorsHorizontally
    private val manager = context.getSystemService(SensorManager::class.java)
    private val matrix = FloatArray(9)
    private val heading = PhoneHeading(poseInvertPan, mirrored)
    private val filter = PhoneLookFilter()
    private val samples = Channel<Unit>(Channel.CONFLATED)
    private var smoothed: PhoneLook? = null
    // A changed picture reference invalidates neutral. Missing input stops the engine.
    val look: PhoneLook?
        get() = smoothed?.takeIf { model.gimbalPoseInvertPan.value == poseInvertPan && model.mirrorsHorizontally == mirrored }

    fun calibrate(): PhoneLook? = look?.also { heading.activate() }

    /** Returns with the sample nearest [intervalMs] after [last]. A phone that stopped reporting returns
     * too, so the engine can notice it. */
    suspend fun awaitSample(last: Double, intervalMs: Long) {
        val due = last + (intervalMs - SAMPLE_MS / 2) / 1e3
        do {
            withTimeoutOrNull(intervalMs) { samples.receive() }
        } while (SystemClock.elapsedRealtimeNanos() / 1e9 < due)
    }

    fun start(): Boolean {
        val service = manager ?: return false
        val sensor = service.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
            ?: service.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR) ?: return false
        return service.registerListener(this, sensor, SensorManager.SENSOR_DELAY_GAME)
    }

    fun stop() { manager?.unregisterListener(this) }

    override fun onSensorChanged(event: SensorEvent) {
        SensorManager.getRotationMatrixFromVector(matrix, event.values)
        // The rear camera points down local -Z in either screen orientation.
        heading.update(-matrix[2].toDouble(), -matrix[5].toDouble(), -matrix[8].toDouble(), event.timestamp / 1e9)
        smoothed = heading.look?.let(filter::smooth)
        samples.trySend(Unit)
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    private companion object {
        /** The period of SENSOR_DELAY_GAME. */
        const val SAMPLE_MS = 20L
    }
}

/** One run. At the pole only elevation is observable. Rebase on exit so crossing it
 * cannot turn the head by half a revolution. */
internal class PhoneHeading(private val poseInvertPan: Boolean, private val mirrored: Boolean) {
    var look: PhoneLook? = null
        private set
    private var active = false
    private var holding = false
    private var offset = 0.0

    fun activate() { active = look != null }

    fun update(east: Double, north: Double, up: Double, at: Double) {
        val horizontal = hypot(east, north)
        if (!horizontal.isFinite() || !up.isFinite() || !at.isFinite()) {
            look = null
            return
        }
        if (!active) {
            look = rearCameraLook(east, north, up, at, poseInvertPan, mirrored)
            return
        }
        val previous = look ?: return
        if (at - previous.at !in 0.0..0.2) {
            look = null
            return
        }
        if (horizontal < 0.1 || (holding && horizontal < 0.15)) {
            holding = true
            look = if (abs(up) > 0.9) previous.copy(pitch = Math.toDegrees(atan2(up, horizontal)), at = at) else null
            return
        }
        val next = rearCameraLook(east, north, up, at, poseInvertPan, mirrored) ?: return
        if (holding) {
            offset = previous.yaw - next.yaw
            holding = false
        }
        look = next.copy(yaw = GimbalPath.wrapAngle(next.yaw + offset))
    }
}

internal fun rearCameraLook(
    east: Double, north: Double, up: Double, at: Double, poseInvertPan: Boolean = false, mirrored: Boolean = false,
): PhoneLook? {
    val horizontal = hypot(east, north)
    if (horizontal < 0.1) return null
    // Match the live stick. Saved angles and replay always stay in camera coordinates.
    val yaw = Math.toDegrees(atan2(east, north))
    return PhoneLook(if (CameraCommands.liveInvertPan(poseInvertPan, mirrored)) -yaw else yaw,
        Math.toDegrees(atan2(up, horizontal)), at)
}
