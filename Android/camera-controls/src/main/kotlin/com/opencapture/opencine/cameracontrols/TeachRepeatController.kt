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
import androidx.core.content.edit
import com.opencapture.opencine.motion.GimbalPath
import com.opencapture.opencine.motion.GimbalWaypoint
import com.opencapture.opencine.motion.MotionAxis
import com.opencapture.opencine.motion.MotionCapabilities
import com.opencapture.opencine.motion.PhoneLook
import com.opencapture.opencine.motion.TaughtMove
import com.opencapture.opencine.motion.TeachRepeat
import com.opencapture.opencine.motion.TeachRepeat.Phase
import com.opencapture.opencine.vocabulary.CameraCommands
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/** One run on a single live connection. Only measured, fresh poses may enter a take. */
interface TeachRepeatCamera {
    val key: String
    val current: Boolean
    val capabilities: MotionCapabilities
    val intervalMs: Long get() = 40L
    val maxZoom: Double? get() = null
    val zoomReceivedAt: Double? get() = null
    /** True when ready, false while the camera turns, null if a turn cannot be done safely. */
    suspend fun prepareFacing(selfie: Boolean): Boolean? = true
    suspend fun feedback(): GimbalWaypoint?
    suspend fun aim(target: GimbalWaypoint, zoom: Double?): Boolean
    fun stop()
}

/** Main-thread owner. The UI, sensor, gamepad and manual takeover all address this one run. */
class TeachRepeatController(
    context: Context,
    private val storage: SharedPreferences,
    private val keyPrefix: String,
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
    internal var includesZoom by mutableStateOf(false)
        private set
    private var run by mutableStateOf<Run?>(null)
    val active: Boolean get() = run != null
    internal val awaitingSave: Boolean get() = run?.pending != null

    private class Run(val camera: TeachRepeatCamera, val remoteId: Int?) {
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
    }

    internal fun start(model: GimbalChromeHost, move: TaughtMove? = null, delaySeconds: Int = 0,
        remote: Boolean = false, steer: Boolean = false) {
        if (active) return
        val remoteId = if (remote) GimbalGamepad.remoteId() else null
        if (remote && remoteId == null) {
            message = R.string.teach_no_remote
            return
        }
        val camera = bind(move == null)
        if (camera == null || camera.key != editorCamera || !camera.current) {
            camera?.stop()
            message = R.string.teach_not_ready
            return
        }
        val owner = Run(camera, remoteId)
        run = owner
        phase = if (steer) Phase.STEERING else Phase.IDLE
        message = 0
        owner.job = CoroutineScope(Dispatchers.Main.immediate).launch {
            var result = R.string.teach_interrupted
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
                while (isActive && run === owner && camera.current) {
                    delay(camera.intervalMs)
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
                }
            } finally {
                phone?.stop()
                if (run === owner && owner.pending == null) finish(owner, result)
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
        val owner = run ?: return
        finish(owner, 0)
        owner.job?.cancel()
    }

    private fun finish(owner: Run, result: Int) {
        run = null
        owner.engine.cancel()
        if (owner.pending == null) owner.camera.stop()
        phase = Phase.IDLE
        limitedAxis = null
        message = result
    }

    private fun now() = SystemClock.elapsedRealtimeNanos() / 1e9
}

private class PhoneOrientation(context: Context, private val model: GimbalChromeHost) : SensorEventListener {
    private val poseInvertPan = model.gimbalPoseInvertPan.value
    private val mirrored = model.mirrorsHorizontally
    private val manager = context.getSystemService(SensorManager::class.java)
    private val matrix = FloatArray(9)
    private val heading = PhoneHeading(poseInvertPan, mirrored)
    // A changed picture reference invalidates neutral. Missing input stops the engine.
    val look: PhoneLook?
        get() = heading.look?.takeIf { model.gimbalPoseInvertPan.value == poseInvertPan && model.mirrorsHorizontally == mirrored }

    fun calibrate(): PhoneLook? = look?.also { heading.activate() }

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
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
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
