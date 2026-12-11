package com.opencapture.opencine.multicam

import com.opencapture.opencine.core.CameraTimecode
import com.opencapture.opencine.core.MonotonicInstant
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.min
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.DurationUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay

/**
 * Timecode jam (#454): one start written to every ready camera, then checked against what each
 * camera reports.
 *
 * No supported body has a jam or sync operation: a jam is each camera's own timecode origin
 * write, dispatched together, so the cameras agree to within their write latency (a few frames),
 * never to a genlock. An integration supplies one [TimecodeJamTarget] per camera (its readiness,
 * its write and its read-back); this object plans, runs and verifies, the same for every app.
 * Swift twin: `TimecodeJam` (OpenCineMulticam). Both read `Fixtures/multicam-timecode-jam.tsv`.
 */
public object TimecodeJam {
    /**
     * How long the runner waits after the writes before it reads each camera back: a picture
     * header or two must arrive with the new count.
     */
    public val SETTLE: Duration = 1500.milliseconds

    private const val DAY: Double = 86_400.0

    /**
     * The value written to a camera counting [framesPerSecond] (null while unknown): a manual
     * start's frame clamped to the rate (24 when unknown, the lowest, so the write is never out
     * of range), or the phone's local time of day at [phoneSecondsOfDay].
     */
    public fun value(start: TimecodeJamStart, framesPerSecond: Int?, phoneSecondsOfDay: Double): CameraTimecode {
        val rate = rate(framesPerSecond)
        return when (start) {
            is TimecodeJamStart.Manual -> start.value.let {
                CameraTimecode(it.hours, it.minutes, it.seconds, min(it.frames, rate - 1))
            }
            TimecodeJamStart.CurrentTime -> timecode(phoneSecondsOfDay, rate)
        }
    }

    /**
     * What one written camera's read-back says. The running timecode must be within a second of
     * the expected count under Free Run (the write and the picture header each take a few frames)
     * and within a frame under Rec Run (the count holds between takes). Without a running
     * timecode, a stored origin that echoes the write is `Stored`, anything else `Written`.
     */
    public fun verify(
        written: CameraTimecode,
        mode: TimecodeJamMode,
        framesPerSecond: Int?,
        elapsed: Duration,
        observed: CameraTimecode?,
        stored: Boolean?,
    ): TimecodeJamOutcome {
        if (observed == null) {
            return if (stored == true) TimecodeJamOutcome.Stored(written) else TimecodeJamOutcome.Written(written)
        }
        val rate = rate(framesPerSecond)
        val elapsedSeconds = if (mode == TimecodeJamMode.FREE_RUN) elapsed.toDouble(DurationUnit.SECONDS) else 0.0
        val expected = (secondsOfDay(written, rate) + elapsedSeconds) % DAY
        var difference = secondsOfDay(observed, rate) - expected
        if (difference > DAY / 2) difference -= DAY
        if (difference <= -DAY / 2) difference += DAY
        val offset = roundHalfUp(difference * rate)
        val tolerance = if (mode == TimecodeJamMode.FREE_RUN) rate else 1
        if (abs(offset) > tolerance) {
            return TimecodeJamOutcome.Mismatch(expected = timecode(expected, rate), observed = observed)
        }
        return TimecodeJamOutcome.Verified(written, offset)
    }

    /** The line under the panel: how many cameras took the jam, and how close the verified ones read. */
    public fun summary(outcomes: List<TimecodeJamOutcome>): String {
        val jammed = outcomes.count { it.isJammed }
        if (jammed == 0) {
            val tried = outcomes.any { it !is TimecodeJamOutcome.Skipped }
            return if (tried) "No camera took the jam." else "No camera was ready to jam."
        }
        val noun = if (outcomes.size == 1) "camera" else "cameras"
        val spread = spreadFrames(outcomes)
        val suffix = when (spread) {
            null -> ""
            0 -> " · on the same frame"
            1 -> " · within 1 frame"
            else -> " · within $spread frames"
        }
        return "Jammed $jammed of ${outcomes.size} $noun$suffix"
    }

    /** How far apart the verified cameras read, in frames; null with fewer than two verified. */
    public fun spreadFrames(outcomes: List<TimecodeJamOutcome>): Int? {
        val offsets = outcomes.mapNotNull { it.offsetFrames }
        if (offsets.size < 2) return null
        return offsets.max() - offsets.min()
    }

    /**
     * Runs one jam: reads every target's readiness, writes the start to the ready ones together,
     * waits [settle], reads each written camera back and verifies it. [phoneSecondsOfDay] is read
     * again right before each write, so a Current Time start is the moment that camera's write
     * goes out.
     */
    public suspend fun run(
        request: TimecodeJamRequest,
        targets: List<TimecodeJamTarget>,
        now: () -> MonotonicInstant = MonotonicInstant::now,
        sleep: suspend (Duration) -> Unit = { delay(it) },
        settle: Duration = SETTLE,
        phoneSecondsOfDay: () -> Double,
    ): TimecodeJamReport {
        val cameras = targets.map { it.prepare() }
        val outcomes = mutableMapOf<Int, TimecodeJamOutcome>()
        cameras.filter { it.readiness != TimecodeJamReadiness.READY }
            .forEach { outcomes[it.slot] = TimecodeJamOutcome.Skipped(it.readiness) }
        // Every write starts before any is awaited, so the cameras' counts start together.
        val writes = coroutineScope {
            targets.zip(cameras).filter { it.second.readiness == TimecodeJamReadiness.READY }.map { (target, camera) ->
                async {
                    val value = value(request.start, camera.framesPerSecond, phoneSecondsOfDay())
                    try {
                        target.write(request.mode, value)
                        JamWrite(camera.slot, value, at = now())
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (failure: Exception) {
                        JamWrite(camera.slot, value, refusal = (failure as? TimecodeJamRefusal)?.message ?: TimecodeJamRefusal.GENERIC)
                    }
                }
            }.map { it.await() }
        }
        val written = mutableMapOf<Int, JamWrite>()
        for (write in writes) {
            val refusal = write.refusal
            if (refusal != null) outcomes[write.slot] = TimecodeJamOutcome.Refused(refusal) else written[write.slot] = write
        }
        if (written.isNotEmpty()) sleep(settle)
        for ((target, camera) in targets.zip(cameras)) {
            val write = written[camera.slot] ?: continue
            val readBack = target.readBack(write.value)
            outcomes[camera.slot] = verify(
                write.value, request.mode, camera.framesPerSecond,
                elapsed = now() - (write.at ?: now()), observed = readBack.running, stored = readBack.stored,
            )
        }
        return TimecodeJamReport(request, cameras, outcomes)
    }

    /** `HH:MM:SS:FF`. */
    public fun label(value: CameraTimecode): String =
        listOf(value.hours, value.minutes, value.seconds, value.frames).joinToString(":") { it.toString().padStart(2, '0') }

    private class JamWrite(val slot: Int, val value: CameraTimecode, val at: MonotonicInstant? = null, val refusal: String? = null)

    private fun rate(framesPerSecond: Int?): Int = if (framesPerSecond != null && framesPerSecond > 0) framesPerSecond else 24

    private fun secondsOfDay(value: CameraTimecode, rate: Int): Double =
        (value.hours * 3600 + value.minutes * 60 + value.seconds).toDouble() + value.frames.toDouble() / rate

    /**
     * Time of day as a timecode at [rate], the frame rounded down (a hair of slack keeps a decimal
     * fraction such as 0.6 s at 25 fps on its frame).
     */
    private fun timecode(secondsOfDay: Double, rate: Int): CameraTimecode {
        var seconds = secondsOfDay % DAY
        if (seconds < 0) seconds += DAY
        val whole = floor(seconds).toInt()
        val frames = min(floor((seconds - whole) * rate + 1e-6).toInt(), rate - 1)
        return CameraTimecode(whole / 3600, whole / 60 % 60, whole % 60, frames)
    }

    /** Rounds half up on both platforms (Kotlin's `roundToInt` and Swift's `rounded()` differ at a half). */
    private fun roundHalfUp(value: Double): Int = floor(value + 0.5).toInt()
}

/** Rec Run counts only while recording; Free Run counts all the time. */
public enum class TimecodeJamMode(public val label: String) {
    REC_RUN("Rec Run"),
    FREE_RUN("Free Run"),
    ;

    public companion object {
        public fun of(label: String): TimecodeJamMode? = entries.firstOrNull { it.label == label }
    }
}

/** Where the jammed count starts: a manual `HH:MM:SS:FF` or the phone's time of day. */
public sealed interface TimecodeJamStart {
    /** `HH:MM:SS:FF`, or `Current Time`. */
    public val label: String

    public data class Manual(public val value: CameraTimecode) : TimecodeJamStart {
        override val label: String get() = TimecodeJam.label(value)
    }

    /** The phone's local time of day at each camera's write. */
    public data object CurrentTime : TimecodeJamStart {
        override val label: String get() = CURRENT_TIME_LABEL
    }

    public companion object {
        public const val CURRENT_TIME_LABEL: String = "Current Time"

        /** The panel's presets: 00:00:00:00, 01:00:00:00, 10:00:00:00 and Current Time. */
        public val PRESETS: List<TimecodeJamStart> = listOf(
            Manual(CameraTimecode(0, 0, 0, 0)),
            Manual(CameraTimecode(1, 0, 0, 0)),
            Manual(CameraTimecode(10, 0, 0, 0)),
            CurrentTime,
        )

        /**
         * The start a label names: `Current Time` (any case), or `HH:MM:SS:FF` with two digits a
         * field inside hour 0 to 23, minute and second 0 to 59 and frame 0 to 29 (each camera
         * clamps the frame to its rate when written).
         */
        public fun of(label: String): TimecodeJamStart? {
            val trimmed = label.trim(' ')
            if (trimmed.equals(CURRENT_TIME_LABEL, ignoreCase = true)) return CurrentTime
            val fields = trimmed.split(":")
            if (fields.size != 4 || fields.any { field -> field.length != 2 || !field.all { it in '0'..'9' } }) return null
            val values = fields.map { it.toInt() }
            if (values[0] >= 24 || values[1] >= 60 || values[2] >= 60 || values[3] >= 30) return null
            return Manual(CameraTimecode(values[0], values[1], values[2], values[3]))
        }
    }
}

/** One jam: the mode and the start. */
public data class TimecodeJamRequest(
    public val mode: TimecodeJamMode = TimecodeJamMode.FREE_RUN,
    public val start: TimecodeJamStart = TimecodeJamStart.CurrentTime,
)

/** Whether a camera can take a jam now. Swift twin: `TimecodeJamReadiness` (raw values match). */
public enum class TimecodeJamReadiness(public val rawValue: String, public val reason: String?) {
    READY("ready", null),

    /** The body refuses timecode writes during a take. */
    RECORDING("recording", "Recording"),

    /** Recording timecode is off: the body refuses the run mode and the origin. */
    TIMECODE_OFF("timecodeOff", "Rec TC is off"),

    /** No open link (not connected, reconnecting or lent to Live View), or no timecode control. */
    UNAVAILABLE("unavailable", "Not connected"),
    ;

    public companion object {
        public fun of(rawValue: String): TimecodeJamReadiness? = entries.firstOrNull { it.rawValue == rawValue }
    }
}

/**
 * One camera as the panel lists it. [framesPerSecond] is the nominal rate the count runs at (24,
 * 25 or 30 for every rate of those families); null while unknown.
 */
public data class TimecodeJamCamera(
    public val slot: Int,
    public val name: String,
    public val readiness: TimecodeJamReadiness,
    public val framesPerSecond: Int? = null,
)

/**
 * What a camera reports after its write: the running count from its picture header (null when
 * none arrived) and whether its stored origin echoes the write (null when it cannot say).
 */
public data class TimecodeJamReadBack(public val running: CameraTimecode? = null, public val stored: Boolean? = null)

/** A camera's refusal of a jam write, in the operator's words. */
public class TimecodeJamRefusal(override val message: String = GENERIC) : Exception(message) {
    public companion object {
        /** The note for a write that failed without a camera's own reason. */
        public const val GENERIC: String = "The camera did not take the timecode."
    }
}

/** How one camera's jam ended. */
public sealed interface TimecodeJamOutcome {
    public data class Skipped(public val readiness: TimecodeJamReadiness) : TimecodeJamOutcome

    public data class Refused(public val message: String) : TimecodeJamOutcome

    /** The running count read within tolerance; [offsetFrames] is how far ahead it read. */
    public data class Verified(public val written: CameraTimecode, public val offset: Int) : TimecodeJamOutcome

    /** The running count read outside tolerance. */
    public data class Mismatch(public val expected: CameraTimecode, public val observed: CameraTimecode) : TimecodeJamOutcome

    /** The stored origin echoes the write, but no running count arrived. */
    public data class Stored(public val written: CameraTimecode) : TimecodeJamOutcome

    /** The camera took the write; nothing read it back. */
    public data class Written(public val written: CameraTimecode) : TimecodeJamOutcome

    /** The camera took the jam: verified, stored or written. */
    public val isJammed: Boolean get() = this is Verified || this is Stored || this is Written

    public val offsetFrames: Int? get() = (this as? Verified)?.offset

    /** The camera row's line after a jam. */
    public val label: String
        get() = when (this) {
            is Skipped -> when (readiness) {
                TimecodeJamReadiness.RECORDING -> "Skipped: recording"
                TimecodeJamReadiness.TIMECODE_OFF -> "Skipped: Rec TC is off"
                else -> "Skipped: not connected"
            }
            is Refused -> message
            is Verified -> when (offset) {
                0 -> "Verified, on time"
                1 -> "Verified, +1 frame"
                -1 -> "Verified, -1 frame"
                else -> if (offset > 0) "Verified, +$offset frames" else "Verified, $offset frames"
            }
            is Mismatch -> "Shows ${TimecodeJam.label(observed)}, expected ${TimecodeJam.label(expected)}"
            is Stored -> "Set to ${TimecodeJam.label(written)}, running timecode not seen"
            is Written -> "Set to ${TimecodeJam.label(written)}, not read back"
        }
}

/** One finished jam. */
public data class TimecodeJamReport(
    public val request: TimecodeJamRequest,
    public val cameras: List<TimecodeJamCamera>,
    public val outcomes: Map<Int, TimecodeJamOutcome>,
) {
    /** The outcomes in camera order. */
    public val ordered: List<TimecodeJamOutcome> get() = cameras.mapNotNull { outcomes[it.slot] }

    public val summary: String get() = TimecodeJam.summary(ordered)
}

/** One camera's side of a jam, supplied by its integration. Swift twin: `TimecodeJamTarget`. */
public interface TimecodeJamTarget {
    /** The camera's readiness now (it may read the camera). */
    public suspend fun prepare(): TimecodeJamCamera

    /** Writes the run mode, then the origin. Throws [TimecodeJamRefusal] with the camera's reason. */
    public suspend fun write(mode: TimecodeJamMode, origin: CameraTimecode)

    /** The camera's running count and whether its stored origin echoes [origin]. */
    public suspend fun readBack(origin: CameraTimecode): TimecodeJamReadBack
}
