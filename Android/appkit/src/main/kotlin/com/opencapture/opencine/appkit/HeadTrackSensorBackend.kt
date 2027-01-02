package com.opencapture.opencine.appkit

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioManager
import android.media.Spatializer
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.RequiresApi
import com.opencapture.opencine.motion.HeadTrack
import com.opencapture.opencine.motion.HeadTrackNative
import kotlin.math.abs
import kotlin.math.atan2

/** Callbacks run on the main thread. Keep ticking during sensor silence so a lost stream stops. */
public interface HeadTrackSensorBackend {
    public interface Listener {
        public fun onStatus(status: HeadTrackSensorStatus, spatializerAvailable: Boolean? = null)
        public fun onDiscontinuity()
        public fun onSample(measuredAt: Double, attitude: HeadTrack.Quat, speedRadPerSec: Double?)
        public fun onTick()
    }

    public fun start(listener: Listener)
    public fun stop()
}

/** One sensor frame. No velocity and no preceding measurement means stillness is unknown. */
internal class HeadTrackerReadings(private val listener: HeadTrackSensorBackend.Listener) {
    private var previous: HeadTrack.Quat? = null
    private var previousTime = 0.0

    fun receive(values: FloatArray, at: Double, discontinuity: Boolean) {
        if (discontinuity) {
            previous = null
            listener.onDiscontinuity()
        }
        if (values.size < 6 || !at.isFinite() || (0..5).any { !values[it].isFinite() }) return
        val last = previous
        if (last != null && at <= previousTime) return
        val attitude = HeadTrack.Quat.fromEulerVector(values[0].toDouble(), values[1].toDouble(), values[2].toDouble())
        val speed = HeadTrack.gyroMagnitude(values[3].toDouble(), values[4].toDouble(), values[5].toDouble())
        val measuredSpeed = when {
            speed > 0 -> speed
            last == null || !HeadTrackNative.headSampleIsFresh(previousTime, at) -> null
            else -> {
                // q and -q represent the same orientation. Take the short rotation across the cut.
                val delta = last.conjugate.multiply(attitude)
                2 * atan2(HeadTrack.gyroMagnitude(delta.x, delta.y, delta.z), abs(delta.w)) / (at - previousTime)
            }
        }
        previous = attitude
        previousTime = at
        listener.onSample(at, attitude, measuredSpeed)
    }
}

/** The initial list and dynamic callbacks can overlap. Only one sensor owns the stream at a time. */
internal class HeadTrackerDiscovery<S : Any>(
    private val listener: HeadTrackSensorBackend.Listener,
    private val attached: () -> List<S>,
    private val subscribe: (S) -> Boolean,
    private val unsubscribe: () -> Unit,
) {
    var selected: S? = null
        private set
    private var closed = false
    private var hint: Boolean? = null
    private var waiting = HeadTrackSensorStatus.NO_COMPATIBLE_EARBUDS

    fun discover(spatializerAvailable: Boolean?) {
        if (closed) return
        hint = spatializerAvailable
        if (selected != null) return
        attached().forEach(::connected)
        if (selected == null) listener.onStatus(waiting, hint)
    }

    fun connected(sensor: S) {
        if (closed || selected != null || !subscribe(sensor)) return
        selected = sensor
        listener.onStatus(HeadTrackSensorStatus.SENSOR_CONNECTED)
    }

    fun disconnected(sensor: S) {
        if (sensor !== selected) return
        selected = null
        unsubscribe()
        waiting = HeadTrackSensorStatus.SENSOR_DISCONNECTED
        listener.onStatus(waiting, hint)
        // Retire the lock before considering another pair, even if the list still includes the old one.
        if (!closed) attached().forEach { if (it !== sensor) connected(it) }
    }

    fun close() {
        closed = true
        if (selected != null) {
            selected = null
            unsubscribe()
        }
    }
}

/** Subscribe only while enabled. Keep all framework head-tracker types in the API 33 session. */
public class AndroidHeadTrackSensorBackend(context: Context) : HeadTrackSensorBackend {
    private val app = context.applicationContext
    private var session: Session? = null

    override fun start(listener: HeadTrackSensorBackend.Listener) {
        stop()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val sensors = app.getSystemService(SensorManager::class.java)
            if (sensors == null) {
                listener.onStatus(HeadTrackSensorStatus.NO_COMPATIBLE_EARBUDS)
                return
            }
            val run = Session(sensors, listener)
            session = run
            run.start(app)
        } else {
            listener.onStatus(HeadTrackSensorStatus.ANDROID_VERSION_TOO_OLD)
        }
    }

    override fun stop() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            session?.close()
            session = null
        }
    }

    @RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private class Session(
        private val sensors: SensorManager,
        private val listener: HeadTrackSensorBackend.Listener,
    ) : SensorManager.DynamicSensorCallback(), SensorEventListener, Runnable {
        private val main = Handler(Looper.getMainLooper())
        private var readings: HeadTrackerReadings? = null
        private var spatializer: Spatializer? = null
        private var watching = false
        private val discovery = HeadTrackerDiscovery(listener,
            attached = { runCatching { sensors.getDynamicSensorList(Sensor.TYPE_HEAD_TRACKER) }.getOrNull().orEmpty() },
            subscribe = ::subscribe, unsubscribe = ::releaseSensor)
        private val availability = Spatializer.OnHeadTrackerAvailableListener { _, available ->
            discovery.discover(available)
        }

        fun start(app: Context) {
            // Spatial audio can be off while a usable sensor exists. A hint alone never arms motion.
            var hint: Boolean? = null
            spatializer = runCatching {
                val audio = app.getSystemService(AudioManager::class.java)?.spatializer ?: return@runCatching null
                hint = audio.isHeadTrackerAvailable
                audio.addOnHeadTrackerAvailableListener(app.mainExecutor, availability)
                audio
            }.getOrNull()
            watching = runCatching { sensors.registerDynamicSensorCallback(this, main) }.isSuccess
            discovery.discover(hint)
        }

        override fun onDynamicSensorConnected(sensor: Sensor) {
            if (sensor.type == Sensor.TYPE_HEAD_TRACKER) discovery.connected(sensor)
        }

        override fun onDynamicSensorDisconnected(sensor: Sensor) = discovery.disconnected(sensor)

        private fun subscribe(sensor: Sensor): Boolean {
            val registered = runCatching {
                sensors.registerListener(this, sensor, SensorManager.SENSOR_DELAY_GAME, main)
            }.getOrDefault(false)
            if (!registered) return false
            readings = HeadTrackerReadings(listener)
            main.postDelayed(this, TICK_MS)
            return true
        }

        override fun onSensorChanged(event: SensorEvent) {
            if (event.sensor === discovery.selected) {
                readings?.receive(event.values, event.timestamp / 1e9, event.firstEventAfterDiscontinuity)
            }
        }

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

        override fun run() {
            if (discovery.selected == null) return
            listener.onTick()
            if (discovery.selected != null) main.postDelayed(this, TICK_MS)
        }

        private fun releaseSensor() {
            readings = null
            main.removeCallbacks(this)
            unregister { sensors.unregisterListener(this) }
        }

        fun close() {
            discovery.close()
            if (watching) unregister { sensors.unregisterDynamicSensorCallback(this) }
            unregister { spatializer?.removeOnHeadTrackerAvailableListener(availability) }
        }

        private inline fun unregister(remove: () -> Unit) {
            try {
                remove()
            } catch (_: RuntimeException) {
                // A failed system service must not prevent release of the other listeners.
            }
        }

        private companion object {
            const val TICK_MS = 25L
        }
    }
}
