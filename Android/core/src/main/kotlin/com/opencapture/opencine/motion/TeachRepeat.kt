package com.opencapture.opencine.motion

import com.opencapture.opencine.core.SupportStatus
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.hypot
import kotlin.math.min

/** Rear-camera heading (right positive) and elevation (up positive), degrees and uptime seconds. */
public data class PhoneLook(public val yaw: Double, public val pitch: Double, public val at: Double) {
    internal fun fresh(now: Double): Boolean = yaw.isFinite() && pitch in -90.0..90.0 && now - at in 0.0..0.2
}

/** Native pitch is mounting-dependent. Save only measured handle coordinates, time and lens. */
internal class TaughtSample(val time: Double, live: GimbalWaypoint) {
    val pose = live.copy(nativePitchDeg = null)
}

public class TaughtMove internal constructor(internal val samples: List<TaughtSample>, private val selfie: Boolean? = null) {
    /** Older takes have no latch. Infer it only at a settled pole, never from a pan across the midpoint. */
    public val startSelfie: Boolean? get() = selfie ?: samples.first().pose.yawDeg.let { yaw ->
        when {
            abs(yaw) <= 15 -> false
            abs(yaw - 180) <= 15 -> true
            else -> null
        }
    }
    public val duration: Double get() = samples.last().time
    public val changesZoom: Boolean = samples.any { it.pose.zoom != samples.first().pose.zoom }

    public fun encode(): String = samples.joinToString("\n", prefix = selfie?.let { "selfie=$it\n" }.orEmpty()) {
        "${it.time},${it.pose.yawDeg},${it.pose.pitchDeg},${it.pose.zoom}"
    }

    public companion object {
        public fun decode(value: String): TaughtMove? {
            val path = mutableListOf<TaughtSample>()
            var selfie: Boolean? = null
            for (row in value.lineSequence()) {
                if (path.isEmpty() && selfie == null && row.startsWith("selfie=")) {
                    selfie = row.removePrefix("selfie=").toBooleanStrictOrNull() ?: return null
                    continue
                }
                val fields = row.split(',')
                if (fields.size != 4) return null
                val (time, yaw, pitch, zoom) = fields.map { it.toDoubleOrNull()?.takeIf(Double::isFinite) ?: return null }
                if (time !in 0.0..120.0 || zoom < 1 || path.size >= 6002) return null
                if (if (path.isEmpty()) time != 0.0 else time <= path.last().time) return null
                path += TaughtSample(time, GimbalWaypoint(yaw, pitch, zoom))
            }
            if (path.size < 2 || path.last().time < 0.25) return null
            return TaughtMove(path, selfie)
        }
    }
}

/** Swift TeachRepeat twin. Call tick with fresh camera feedback, or null on loss of control. */
public class TeachRepeat(private val capabilities: MotionCapabilities) {
    public enum class Phase { IDLE, STEERING, TEACHING, ARMED, COUNTDOWN, APPROACH, PLAYING, FINISHED, STOPPED }

    public var phase: Phase = Phase.IDLE
        private set
    public var limit: MotionAxis? = null
        private set
    public var elapsed: Double = 0.0
        private set
    public var remaining: Int = 0
        private set
    public var zoom: Double? = null
        private set

    private val samples = mutableListOf<TaughtSample>()
    private lateinit var origin: GimbalWaypoint
    private lateinit var neutral: PhoneLook
    private var turn = 0.0
    private var previous: GimbalWaypoint? = null
    /** Recenter drives to a pose the operator did not turn to, so it goes there at [SLEW_RATE]. */
    private var recentering = false
    private var nativeReference: Double? = null
    /** Native plus display pitch while the phone steers. */
    private var pitchSum: Double? = null
    private var lensIndex = 0
    private var last = 0.0
    private var start = 0.0
    private var index = 0
    private var requiredZoom: Double? = null
    private var startingSelfie: Boolean? = null

    private fun valid(live: GimbalWaypoint): Boolean =
        capabilities.frame == MotionReferenceFrame.HANDLE && capabilities.pose == SupportStatus.SUPPORTED &&
            capabilities.target(live) != null && (live.nativePitchDeg == null || live.nativePitchDeg in -180.0..180.0)

    /** Steer the live camera without running a take clock or collecting samples. */
    public fun steer(now: Double, live: GimbalWaypoint, phone: PhoneLook): Boolean {
        if (!valid(live) || !phone.fresh(now)) return false
        cancel()
        phase = Phase.STEERING
        last = now
        center(live, phone)
        return true
    }

    public fun teach(now: Double, live: GimbalWaypoint, phone: PhoneLook, selfie: Boolean? = null): Boolean {
        if (phase == Phase.STEERING) {
            // Keep the original neutral and the last target, even while the head is catching up.
            if (!valid(live) || !phone.fresh(now) || now - last !in 0.0..0.3) {
                cancel()
                return false
            }
        } else if (!steer(now, live, phone)) return false
        phase = Phase.TEACHING
        startingSelfie = selfie
        start = now
        samples += TaughtSample(0.0, live)
        return true
    }

    public fun center(live: GimbalWaypoint, phone: PhoneLook) {
        if (phase != Phase.STEERING && phase != Phase.TEACHING) return
        if (!valid(live) || !phone.fresh(maxOf(last, phone.at))) return
        origin = live
        previous = live
        neutral = phone
        turn = 0.0
        limit = null
        recentering = false
        pitchSum = measuredPitchSum(live)
    }

    /** Put level at the current grip, letting the regular rate limiter drive there from the measured pose. */
    public fun recenter(live: GimbalWaypoint, phone: PhoneLook, selfie: Boolean) {
        if (phase != Phase.STEERING && phase != Phase.TEACHING) return
        val level = GimbalWaypoint(if (selfie && 180.0 in capabilities.bounds.pan) 180.0 else 0.0, 0.0, live.zoom)
        if (!valid(live) || !valid(level) || !phone.fresh(maxOf(last, phone.at))) return
        center(live, phone)
        origin = level
        recentering = true
    }

    public fun save(now: Double, live: GimbalWaypoint?): TaughtMove? {
        if (phase != Phase.TEACHING) return null
        try {
            if (elapsed == 120.0) return TaughtMove(samples.toList(), startingSelfie)
            if (live == null || !valid(live) || now - last !in 0.0..0.3 || now - start < 0.25) return null
            val end = min(120.0, now - start)
            if (end > samples.last().time) record(end, live, null)
            return TaughtMove(samples.toList(), startingSelfie)
        } finally {
            cancel()
        }
    }

    public fun play(
        move: TaughtMove, now: Double, live: GimbalWaypoint, delay: Int, remote: Boolean, maxZoom: Double?,
    ): Boolean {
        if (!valid(live) || !now.isFinite() || delay !in 0..60 ||
            move.samples.any { capabilities.target(it.pose) == null }) return false
        val peak = if (move.changesZoom) move.samples.maxOf { it.pose.zoom } else null
        if (peak != null && (MotionAxis.ZOOM !in capabilities.axes ||
                maxZoom == null || !maxZoom.isFinite() || peak > maxZoom)) return false
        cancel()
        samples.addAll(move.samples)
        requiredZoom = peak
        last = now
        remaining = delay
        phase = Phase.ARMED
        if (!remote) trigger(now)
        return true
    }

    public fun trigger(now: Double) {
        if (phase != Phase.ARMED) return
        if (now - last !in 0.0..0.3) return cancel()
        start = now + remaining
        phase = if (remaining > 0) Phase.COUNTDOWN else Phase.APPROACH
    }

    public fun cancel() {
        samples.clear()
        previous = null
        nativeReference = null
        lensIndex = 0
        index = 0
        requiredZoom = null
        startingSelfie = null
        elapsed = 0.0
        remaining = 0
        zoom = null
        limit = null
        phase = Phase.STOPPED
    }

    private fun stop(): GimbalWaypoint? {
        cancel()
        return null
    }

    // Only a new lens receipt brackets a zoom segment. Repeated cached readings between
    // receipts are not holds, but two distinct reports with the same zoom are.
    private fun record(time: Double, live: GimbalWaypoint, lensAt: Double?) {
        val anchor = samples[lensIndex]
        if (live.zoom != anchor.pose.zoom || lensAt == null || lensAt > start + anchor.time) {
            if (live.zoom != anchor.pose.zoom) {
                for (i in (lensIndex + 1) until samples.size) {
                    val sample = samples[i]
                    val u = (sample.time - anchor.time) / (time - anchor.time)
                    val value = anchor.pose.zoom + (live.zoom - anchor.pose.zoom) * u
                    samples[i] = TaughtSample(sample.time, sample.pose.copy(zoom = value))
                }
            }
            lensIndex = samples.size
        }
        samples += TaughtSample(time, live)
    }

    public fun tick(
        now: Double, live: GimbalWaypoint?, phone: PhoneLook? = null, maxZoom: Double? = null,
        zoomReceivedAt: Double? = null, facingReady: Boolean = true,
    ): GimbalWaypoint? {
        when (phase) {
            Phase.IDLE, Phase.FINISHED, Phase.STOPPED -> return null
            else -> Unit
        }
        if (phase == Phase.TEACHING && elapsed == 120.0) return null
        val dt = now - last
        if (live == null || !valid(live) || dt !in 0.0..0.3) return stop()
        requiredZoom?.let { if (maxZoom == null || !maxZoom.isFinite() || it > maxZoom) return stop() }
        last = now
        if (phase == Phase.ARMED) return null
        if (phase == Phase.COUNTDOWN) {
            remaining = ceil(start - now).toInt().coerceAtLeast(0)
            if (remaining > 0) return null
            phase = Phase.APPROACH
        }

        val target: GimbalWaypoint
        if (phase == Phase.STEERING || phase == Phase.TEACHING) {
            if (phone == null || !phone.fresh(now)) return stop()
            if (phase == Phase.TEACHING) {
                elapsed = min(120.0, now - start)
                if (elapsed == 120.0 || elapsed - samples.last().time >= 0.02) record(elapsed, live, zoomReceivedAt)
                if (elapsed == 120.0) return null
            }
            val delta = GimbalPath.wrapAngle(phone.yaw - neutral.yaw - turn)
            // Swift HeadTrack.unwrap resolves an exact half turn to positive yaw.
            turn += if (delta == -180.0) 180.0 else delta
            val rise = phone.pitch - neutral.pitch
            val bounds = capabilities.bounds
            target = GimbalWaypoint(origin.yawDeg + turn, origin.pitchDeg + rise, live.zoom).clamped(bounds)
            // Discard excess travel only on the axis at its stop so reversing moves it immediately.
            val tiltStop = target.pitchDeg == bounds.tilt.start || target.pitchDeg == bounds.tilt.endInclusive
            val panStop = target.yawDeg == bounds.pan.start || target.yawDeg == bounds.pan.endInclusive
            if (tiltStop) origin = origin.copy(pitchDeg = target.pitchDeg - rise)
            if (panStop) origin = origin.copy(yawDeg = target.yawDeg - turn)
            limit = when {
                tiltStop -> MotionAxis.TILT
                panStop -> MotionAxis.PAN
                else -> null
            }
        } else {
            // The approach is outside the recorded clock. Wait for actual arrival at both ends.
            if (phase == Phase.APPROACH) {
                if (!facingReady) return if (now - start > 12) stop() else null
                if (arrived(live, samples.first().pose)) {
                    start = now
                    phase = Phase.PLAYING
                } else if (now - start > 12) return stop()
            }
            if (phase == Phase.PLAYING) elapsed = now - start
            val end = samples.last()
            if (elapsed >= end.time) {
                if (arrived(live, end.pose)) {
                    elapsed = end.time
                    phase = Phase.FINISHED
                    zoom = null
                    return null
                }
                if (elapsed - end.time > 2) return stop()
            }
            while (index + 1 < samples.lastIndex && elapsed >= samples[index + 1].time) index++
            val a = samples[index]
            val b = samples[index + 1]
            target = GimbalPath.lerp(a.pose, b.pose, (elapsed - a.time) / (b.time - a.time))
            if (requiredZoom != null) zoom = target.zoom
        }

        // The phone and a saved path set their own speed, as the head does in head tracking. Stay on the
        // reachable arc.
        val slewing = phase == Phase.APPROACH || recentering
        val declared = capabilities.maxRateDegPerSec
        val rate = if (slewing) min(SLEW_RATE, declared ?: SLEW_RATE) else declared
        val from = previous ?: live
        val distance = hypot(from.yawDeg - target.yawDeg, from.pitchDeg - target.pitchDeg)
        val fraction = if (distance > 0 && rate != null) min(1.0, rate * dt / distance) else 1.0
        var next = if (fraction == 1.0) target else GimbalPath.lerp(from, target, fraction)
        val lead = hypot(next.yawDeg - live.yawDeg, next.pitchDeg - live.pitchDeg)
        if (slewing) {
            // Give the head time to catch up without advancing the recorded clock.
            if (lead > 15) next = from else if (fraction == 1.0) recentering = false
        } else if (lead > MAX_LEAD) {
            next = GimbalPath.lerp(live, next, MAX_LEAD / lead)
        }
        if (next !in capabilities.bounds) return stop()
        val steered = phase == Phase.STEERING || phase == Phase.TEACHING
        val pitch = measuredPitchSum(live)?.let { if (steered) heldPitchSum(it, dt) else it }?.minus(next.pitchDeg)
        return next.copy(zoom = zoom ?: live.zoom, nativePitchDeg = pitch)
            .also { previous = it }
    }

    /** Native plus display pitch, continuous even if a later camera reading crosses +/-180. */
    private fun measuredPitchSum(live: GimbalWaypoint): Double? {
        val native = live.nativePitchDeg ?: return null
        val reference = nativeReference ?: native
        nativeReference = reference
        return reference + GimbalPath.wrapAngle(native - reference) + live.pitchDeg
    }

    /** The two pitches of one report differ by a hair from report to report. Passing that on would give a
     * still phone a new target every time, so only a real change is followed, gently. */
    private fun heldPitchSum(measured: Double, dt: Double): Double {
        val held = pitchSum ?: measured
        val drift = measured - held
        return (if (abs(drift) > 0.5) held + drift * min(1.0, dt / 0.5) else held).also { pitchSum = it }
    }

    private companion object {
        /** The speed toward a pose the operator did not turn to: a saved path's start, or the center. */
        const val SLEW_RATE = 45.0
        /** The camera turns the short way to a target, so a target never gets near half a turn ahead. */
        const val MAX_LEAD = 120.0
    }

    private fun arrived(live: GimbalWaypoint, target: GimbalWaypoint): Boolean =
        GimbalPath.angularDistance(live, target) <= capabilities.arrivalToleranceDeg &&
            (requiredZoom == null || abs(live.zoom - target.zoom) <= 0.03)
}
