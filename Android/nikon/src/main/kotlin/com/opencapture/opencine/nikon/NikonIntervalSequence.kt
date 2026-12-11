package com.opencapture.opencine.nikon

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor

/**
 * App-timed interval sequences (#459): the operator's settings, their ladders and estimates, when
 * a sequence may start, saved presets, and the run from Start to its end. The body's own interval
 * timer runs only its menu settings and refuses Bulb and Time, so the app times its own sequence.
 * Twin of Swift `NikonIntervalSequence.swift` (`NikonIntervalSettings`, `NikonIntervalRun`,
 * `NikonIntervalPresets`); both read `Fixtures/nikon-interval-sequence.tsv`.
 */
public object NikonIntervalSequence {
    public val SHOT_RANGE: IntRange = 1..1_000_000
    public val OPEN_RANGE: ClosedFloatingPointRange<Double> = 0.1..86_400.0
    public val DURATION_RANGE: ClosedFloatingPointRange<Double> = 0.1..604_800.0
    public val DELAY_RANGE: ClosedFloatingPointRange<Double> = 0.0..86_400.0
    public val GAP_RANGE: ClosedFloatingPointRange<Double> = 0.0..86_400.0

    /** Frames per second of the clip length readout. */
    public const val CLIP_FRAMES_PER_SECOND: Double = 30.0

    /** Releases in a row that may fail before the sequence ends. */
    public const val MAX_FAILED_RELEASES_IN_A_ROW: Int = 3

    public val shotOptions: List<Double> =
        listOf(
            1.0, 2.0, 3.0, 5.0, 10.0, 15.0, 20.0, 30.0, 50.0, 75.0, 100.0, 150.0, 200.0, 300.0,
            500.0, 750.0, 1000.0, 1500.0, 2000.0, 3000.0, 5000.0, 7500.0, 10_000.0, 20_000.0,
            50_000.0, 100_000.0, 200_000.0, 500_000.0, 1_000_000.0,
        )
    public val waitOptions: List<Double> =
        listOf(
            0.0, 0.5, 1.0, 2.0, 3.0, 4.0, 5.0, 8.0, 10.0, 15.0, 20.0, 30.0, 45.0, 60.0, 90.0, 120.0,
            180.0, 300.0, 600.0, 900.0, 1200.0, 1800.0, 2700.0, 3600.0, 5400.0, 7200.0, 10_800.0,
            14_400.0, 21_600.0, 28_800.0, 43_200.0, 86_400.0,
        )
    public val openOptions: List<Double> =
        listOf(
            0.1, 0.2, 0.5, 1.0, 2.0, 3.0, 4.0, 5.0, 8.0, 10.0, 15.0, 20.0, 30.0, 45.0, 60.0, 90.0,
            120.0, 180.0, 240.0, 300.0, 420.0, 600.0, 900.0, 1200.0, 1800.0, 2700.0, 3600.0, 5400.0,
            7200.0, 10_800.0, 14_400.0, 21_600.0, 28_800.0, 43_200.0, 86_400.0,
        )
    public val durationOptions: List<Double> =
        listOf(
            1.0, 5.0, 10.0, 15.0, 30.0, 60.0, 120.0, 300.0, 600.0, 900.0, 1200.0, 1800.0, 2700.0,
            3600.0, 5400.0, 7200.0, 10_800.0, 14_400.0, 21_600.0, 28_800.0, 43_200.0, 86_400.0,
            172_800.0, 259_200.0, 345_600.0, 432_000.0, 518_400.0, 604_800.0,
        )

    /** How each frame is exposed. */
    public enum class Shutter(public val key: String, public val label: String) {
        /** The camera's shutter setting: a plain release. */
        CAMERA("camera", "Camera"),

        /** ShutterSpeed Bulb, held open by the app for the open time. */
        BULB("bulb", "Bulb"),

        /** ShutterSpeed Time, opened and closed by the app like Bulb. [verify-on-HW] */
        TIME("time", "Time"),
        ;

        /** The ShutterSpeed label the body must show; null for the camera's own setting. */
        public val shutterLabel: String? get() = if (this == CAMERA) null else label

        /** Bulb and Time: the app holds the shutter open. */
        public val isOpenExposure: Boolean get() = this != CAMERA
    }

    /** When a sequence ends by itself. */
    public enum class Finish(public val key: String, public val label: String) {
        SHOTS("shots", "Shots"),
        DURATION("duration", "Duration"),
        STOPPED("stopped", "Until stopped"),
    }

    /** What the gap measures: end to start ([GAP]) or start to start ([INTERVAL]). */
    public enum class Spacing(public val key: String, public val label: String) {
        GAP("gap", "Gap"),
        INTERVAL("interval", "Interval"),
    }

    /** The settings a stepper walks. */
    public enum class Field(public val key: String) {
        SHOTS("shots"),
        OPEN("open"),
        DURATION("duration"),
        DELAY("delay"),
        GAP("gap"),
    }

    /** The operator's choices; every time is kept in tenths of a second inside its range. */
    public data class Settings private constructor(
        val shutter: Shutter,
        val openSeconds: Double,
        val finish: Finish,
        val shots: Int,
        val durationSeconds: Double,
        val delaySeconds: Double,
        val gapSeconds: Double,
        val spacing: Spacing,
    ) {
        /** Every setting as `key=value` pairs, the preset storage form. */
        val spec: String
            get() =
                listOf(
                    "shutter=${shutter.key}",
                    "open=${number(openSeconds)}",
                    "finish=${finish.key}",
                    "shots=$shots",
                    "duration=${number(durationSeconds)}",
                    "delay=${number(delaySeconds)}",
                    "gap=${number(gapSeconds)}",
                    "spacing=${spacing.key}",
                ).joinToString(",")

        public fun value(field: Field): Double =
            when (field) {
                Field.SHOTS -> shots.toDouble()
                Field.OPEN -> openSeconds
                Field.DURATION -> durationSeconds
                Field.DELAY -> delaySeconds
                Field.GAP -> gapSeconds
            }

        /** These settings with one field set (kept in its range). */
        public fun setting(field: Field, value: Double): Settings =
            invoke(
                shutter = shutter,
                openSeconds = if (field == Field.OPEN) value else openSeconds,
                finish = finish,
                shots = if (field == Field.SHOTS) roundHalfUp(value).toInt() else shots,
                durationSeconds = if (field == Field.DURATION) value else durationSeconds,
                delaySeconds = if (field == Field.DELAY) value else delaySeconds,
                gapSeconds = if (field == Field.GAP) value else gapSeconds,
                spacing = spacing,
            )

        /** These settings with the field's stepper moved [delta] places along its ladder. */
        public fun stepping(field: Field, delta: Int): Settings =
            setting(field, step(value(field), options(field), delta))

        public fun withShutter(shutter: Shutter): Settings =
            invoke(shutter, openSeconds, finish, shots, durationSeconds, delaySeconds, gapSeconds, spacing)

        public fun withFinish(finish: Finish): Settings =
            invoke(shutter, openSeconds, finish, shots, durationSeconds, delaySeconds, gapSeconds, spacing)

        public fun withSpacing(spacing: Spacing): Settings =
            invoke(shutter, openSeconds, finish, shots, durationSeconds, delaySeconds, gapSeconds, spacing)

        /** The field as the stepper shows it: "20" shots, "2 s", "3 min". */
        public fun label(field: Field): String =
            if (field == Field.SHOTS) "$shots" else NikonClockText.duration(value(field))

        /** Seconds one frame keeps the shutter open (0 when the camera's speed is unknown). */
        public fun exposureSeconds(cameraExposure: Double?): Double =
            if (shutter.isOpenExposure) openSeconds else maxOf(0.0, cameraExposure ?: 0.0)

        private fun period(exposure: Double): Double =
            when (spacing) {
                Spacing.GAP -> exposure + gapSeconds
                Spacing.INTERVAL -> maxOf(gapSeconds, exposure)
            }

        /** The frames the sequence will take; null until stopped or when nothing spaces them. */
        public fun plannedFrames(cameraExposure: Double?): Int? =
            when (finish) {
                Finish.SHOTS -> shots
                Finish.STOPPED -> null
                Finish.DURATION -> {
                    val period = period(exposureSeconds(cameraExposure))
                    if (period > 0) maxOf(1, ceil(durationSeconds / period).toInt()) else null
                }
            }

        /** Seconds from Start to the end of the last frame. */
        public fun estimatedSeconds(cameraExposure: Double?): Double? {
            val frames = plannedFrames(cameraExposure) ?: return null
            val exposure = exposureSeconds(cameraExposure)
            return delaySeconds + (frames - 1) * period(exposure) + exposure
        }

        /** Seconds of video the frames make at [CLIP_FRAMES_PER_SECOND]. */
        public fun clipSeconds(cameraExposure: Double?): Double? =
            plannedFrames(cameraExposure)?.let { it / CLIP_FRAMES_PER_SECOND }

        /** The name a saved preset gets: "Bulb 3 min, 50 frames, 2 s gap". */
        val summary: String
            get() {
                val parts = mutableListOf<String>()
                if (shutter.isOpenExposure) {
                    parts += "${shutter.label} ${NikonClockText.duration(openSeconds)}"
                }
                parts +=
                    when (finish) {
                        Finish.SHOTS -> "$shots frame${if (shots == 1) "" else "s"}"
                        Finish.DURATION -> NikonClockText.duration(durationSeconds)
                        Finish.STOPPED -> "until stopped"
                    }
                parts += "${NikonClockText.duration(gapSeconds)} ${spacing.label.lowercase()}"
                if (delaySeconds > 0) parts += "${NikonClockText.duration(delaySeconds)} delay"
                return parts.joinToString(", ").replaceFirstChar { it.uppercaseChar() }
            }

        /**
         * Why Start is locked, or null. Bulb and Time exist only in M, and Time only where the
         * body lists it among its shutter speeds.
         */
        public fun blockedReason(
            isPhotography: Boolean,
            exposureMode: String?,
            offersTime: Boolean,
        ): String? =
            when {
                !isPhotography -> "Interval sequences take stills: switch the camera to photo mode."
                !shutter.isOpenExposure -> null
                exposureMode == null -> "Waiting for the camera's exposure mode."
                exposureMode != "M" -> "Bulb and Time exposures need the camera in M."
                shutter == Shutter.TIME && !offersTime ->
                    "This camera does not offer Time here: choose Bulb."
                else -> null
            }

        public companion object {
            public operator fun invoke(
                shutter: Shutter = Shutter.CAMERA,
                openSeconds: Double = 180.0,
                finish: Finish = Finish.SHOTS,
                shots: Int = 20,
                durationSeconds: Double = 3600.0,
                delaySeconds: Double = 0.0,
                gapSeconds: Double = 2.0,
                spacing: Spacing = Spacing.GAP,
            ): Settings =
                Settings(
                    shutter,
                    kept(openSeconds, OPEN_RANGE),
                    finish,
                    shots.coerceIn(SHOT_RANGE),
                    kept(durationSeconds, DURATION_RANGE),
                    kept(delaySeconds, DELAY_RANGE),
                    kept(gapSeconds, GAP_RANGE),
                    spacing,
                )

            /**
             * The defaults with the spec's `key=value` pairs laid over them; unknown keys and
             * values are skipped. The same text [spec] writes.
             */
            public fun fromSpec(spec: String): Settings {
                val fields =
                    spec.split(",").mapNotNull { pair ->
                        val parts = pair.split("=", limit = 2).map { it.trim() }
                        if (parts.size == 2) parts[0] to parts[1] else null
                    }.toMap()
                val base = invoke()

                fun number(key: String, fallback: Double): Double =
                    fields[key]?.toDoubleOrNull()?.takeIf { it.isFinite() } ?: fallback
                return invoke(
                    shutter =
                        Shutter.entries.firstOrNull { it.key == fields["shutter"] } ?: base.shutter,
                    openSeconds = number("open", base.openSeconds),
                    finish =
                        Finish.entries.firstOrNull { it.key == fields["finish"] } ?: base.finish,
                    shots = roundHalfUp(number("shots", base.shots.toDouble())).toInt(),
                    durationSeconds = number("duration", base.durationSeconds),
                    delaySeconds = number("delay", base.delaySeconds),
                    gapSeconds = number("gap", base.gapSeconds),
                    spacing =
                        Spacing.entries.firstOrNull { it.key == fields["spacing"] } ?: base.spacing,
                )
            }

            private fun kept(value: Double, range: ClosedFloatingPointRange<Double>): Double {
                val tenths = roundHalfUp((if (value.isFinite()) value else range.start) * 10) / 10
                return tenths.coerceIn(range)
            }

            private fun number(value: Double): String =
                if (value == floor(value)) value.toLong().toString() else value.toString()
        }
    }

    public fun options(field: Field): List<Double> =
        when (field) {
            Field.SHOTS -> shotOptions
            Field.OPEN -> openOptions
            Field.DURATION -> durationOptions
            Field.DELAY, Field.GAP -> waitOptions
        }

    /**
     * One place up the ladder is the next option above [value], one place down the next option
     * below it, so a value between options (from a preset) steps to its neighbours. The ends hold.
     */
    public fun step(value: Double, options: List<Double>, delta: Int): Double {
        var current = value
        repeat(abs(delta)) {
            val next =
                if (delta > 0) {
                    options.firstOrNull { it > current + 1e-9 }
                } else {
                    options.lastOrNull { it < current - 1e-9 }
                }
            current = next ?: return current
        }
        return current
    }

    /**
     * Seconds a ShutterSpeed label exposes: "1/250", "3/10", "30s". Null for Bulb, Time, X-sync
     * and anything else without a fixed time.
     */
    public fun exposureSeconds(shutterLabel: String): Double? {
        if (shutterLabel.endsWith("s")) {
            val seconds = shutterLabel.dropLast(1).toDoubleOrNull()
            if (seconds != null && seconds.isFinite() && seconds > 0) return seconds
        }
        val parts = shutterLabel.split("/")
        if (parts.size != 2) return null
        val numerator = parts[0].toDoubleOrNull() ?: return null
        val denominator = parts[1].toDoubleOrNull()?.takeIf { it > 0 } ?: return null
        return numerator / denominator
    }

    /** How a sequence ended. */
    public data class Outcome(
        val reason: Reason,
        val frames: Int,
        /** Releases the camera refused or failed along the way. */
        val failedReleases: Int,
    ) {
        public enum class Reason(public val key: String) {
            COMPLETED("completed"),
            STOPPED("stopped"),
            FAILED("failed"),
        }

        val message: String
            get() {
                val failed =
                    if (failedReleases > 0) {
                        ", $failedReleases release${if (failedReleases == 1) "" else "s"} failed"
                    } else {
                        ""
                    }
                return when (reason) {
                    Reason.COMPLETED -> "Interval sequence done: ${frames(frames)}$failed."
                    Reason.STOPPED ->
                        if (frames == 0) {
                            "Interval sequence stopped before the first frame."
                        } else {
                            "Interval sequence stopped after ${frames(frames)}$failed."
                        }
                    Reason.FAILED ->
                        "Interval sequence ended: $failedReleases releases in a row failed (${frames(frames)} taken)."
                }
            }

        private fun frames(count: Int) = "$count frame${if (count == 1) "" else "s"}"
    }

    /** What the app does next for a run. */
    public sealed interface Action {
        /** Release frame [frame]; with [openSeconds], hold it open that long, then close. */
        public data class Expose(val frame: Int, val openSeconds: Double?) : Action

        /** Wait until the clock reads [until], then report `waitEnded`. */
        public data class Wait(val until: Double) : Action

        /** Close the open shutter now and report `exposureEnded`. */
        public data object Close : Action

        /** Paused; `resume` continues. */
        public data object Paused : Action

        /** The sequence is over. */
        public data class Finished(val outcome: Outcome) : Action
    }

    public sealed interface Phase {
        public data object Idle : Phase

        public data class Delay(val until: Double) : Phase

        public data class Exposing(val frame: Int, val since: Double) : Phase

        public data class Waiting(val until: Double) : Phase

        public data object Paused : Phase

        public data class Finished(val outcome: Outcome) : Phase
    }

    /**
     * One app-timed sequence from Start to its end. The app owns the clock: it passes the time of
     * every event (seconds on any monotonic clock) and carries out the action each call returns.
     */
    public class Run(public val settings: Settings) {
        public var phase: Phase = Phase.Idle
            private set
        public var framesTaken: Int = 0
            private set
        public var failedReleases: Int = 0
            private set
        public var isPauseRequested: Boolean = false
            private set
        public var isStopRequested: Boolean = false
            private set
        private var failedInARow = 0
        private var lastStart = 0.0
        private var deadline: Double? = null
        private var pausedAt = 0.0

        public val isRunning: Boolean get() = phase != Phase.Idle && phase !is Phase.Finished

        public val isPaused: Boolean get() = phase == Phase.Paused

        public val outcome: Outcome? get() = (phase as? Phase.Finished)?.outcome

        /** "3/20" for a shot count, else the frames taken. */
        public val progressLabel: String
            get() = if (settings.finish == Finish.SHOTS) "$framesTaken/${settings.shots}" else "$framesTaken"

        /** Seconds until the next frame starts, while waiting for it. */
        public fun secondsUntilNextFrame(now: Double): Double? =
            when (val phase = phase) {
                is Phase.Delay -> maxOf(0.0, phase.until - now)
                is Phase.Waiting -> maxOf(0.0, phase.until - now)
                else -> null
            }

        /** The sequence section's status line. */
        public fun statusLabel(now: Double): String {
            val of = if (settings.finish == Finish.SHOTS) "/${settings.shots}" else ""
            return when (val phase = phase) {
                Phase.Idle -> "Ready"
                is Phase.Delay -> "Starts in ${NikonClockText.countdown(phase.until - now)}"
                is Phase.Exposing ->
                    if (!settings.shutter.isOpenExposure) {
                        "Frame ${phase.frame}$of"
                    } else {
                        val open = NikonClockText.clock(roundHalfUp(settings.openSeconds).toInt())
                        "Frame ${phase.frame}$of: open ${NikonClockText.elapsed(now - phase.since)} of $open"
                    }
                is Phase.Waiting -> "Next frame in ${NikonClockText.countdown(phase.until - now)}"
                Phase.Paused ->
                    if (framesTaken == 0) "Paused before the first frame" else "Paused after frame $framesTaken$of"
                is Phase.Finished -> phase.outcome.message
            }
        }

        /**
         * The monitor's sequence badge: the progress, the countdown, or both; null when neither
         * is shown or the sequence is not running. A pause always shows.
         */
        public fun overlayLabel(now: Double, showCountdown: Boolean, showProgress: Boolean): String? {
            val timing =
                when (val phase = phase) {
                    Phase.Idle, is Phase.Finished -> return null
                    is Phase.Delay -> "Starts in ${NikonClockText.countdown(phase.until - now)}"
                    is Phase.Waiting -> "Next in ${NikonClockText.countdown(phase.until - now)}"
                    is Phase.Exposing ->
                        if (settings.shutter.isOpenExposure) {
                            "Open ${NikonClockText.elapsed(now - phase.since)}"
                        } else {
                            "Exposing"
                        }
                    Phase.Paused -> "Paused"
                }
            val parts = mutableListOf<String>()
            if (showProgress) parts += progressLabel
            if (showCountdown || phase == Phase.Paused) parts += timing
            return parts.takeIf { it.isNotEmpty() }?.joinToString(" · ")
        }

        /** The first action; null when this run already started. */
        public fun start(now: Double): Action? {
            if (phase != Phase.Idle) return null
            if (settings.delaySeconds > 0) {
                val until = now + settings.delaySeconds
                phase = Phase.Delay(until)
                return Action.Wait(until)
            }
            return expose(now)
        }

        /** The wait the last [Action.Wait] asked for is over. */
        public fun waitEnded(now: Double): Action? =
            when (phase) {
                is Phase.Delay, is Phase.Waiting -> expose(now)
                else -> null
            }

        /**
         * The frame in flight ended: [succeeded] false when the camera refused or failed it, which
         * is retried at the next slot until [MAX_FAILED_RELEASES_IN_A_ROW] fail in a row.
         */
        public fun exposureEnded(succeeded: Boolean, now: Double): Action? {
            if (phase !is Phase.Exposing) return null
            if (succeeded) {
                framesTaken += 1
                failedInARow = 0
            } else {
                failedReleases += 1
                failedInARow += 1
                if (failedInARow >= MAX_FAILED_RELEASES_IN_A_ROW) return finish(Outcome.Reason.FAILED)
            }
            if (isStopRequested) return finish(Outcome.Reason.STOPPED)
            if (settings.finish == Finish.SHOTS && framesTaken >= settings.shots) {
                return finish(Outcome.Reason.COMPLETED)
            }
            val next =
                if (settings.spacing == Spacing.GAP) {
                    now + settings.gapSeconds
                } else {
                    maxOf(lastStart + settings.gapSeconds, now)
                }
            deadline?.let { if (next >= it) return finish(Outcome.Reason.COMPLETED) }
            if (isPauseRequested) {
                isPauseRequested = false
                pausedAt = now
                phase = Phase.Paused
                return Action.Paused
            }
            if (next <= now) return expose(now)
            phase = Phase.Waiting(next)
            return Action.Wait(next)
        }

        /** Pauses now while waiting, or after the frame in flight. */
        public fun pause(now: Double): Action? =
            when (phase) {
                is Phase.Delay, is Phase.Waiting -> {
                    pausedAt = now
                    phase = Phase.Paused
                    Action.Paused
                }
                is Phase.Exposing -> {
                    isPauseRequested = true
                    null
                }
                else -> null
            }

        /** Continues a paused sequence with a frame now; paused time does not count toward a duration. */
        public fun resume(now: Double): Action? {
            if (phase != Phase.Paused) return null
            deadline = deadline?.let { it + (now - pausedAt) }
            return expose(now)
        }

        /** Ends at once while waiting or paused, by closing an open exposure, or after a plain release. */
        public fun stop(now: Double): Action? =
            when (phase) {
                is Phase.Delay, is Phase.Waiting, Phase.Paused -> finish(Outcome.Reason.STOPPED)
                is Phase.Exposing ->
                    if (isStopRequested) {
                        null
                    } else {
                        isStopRequested = true
                        if (settings.shutter.isOpenExposure) Action.Close else null
                    }
                else -> null
            }

        private fun expose(now: Double): Action {
            if (deadline == null && settings.finish == Finish.DURATION) {
                deadline = now + settings.durationSeconds
            }
            lastStart = now
            val frame = framesTaken + 1
            phase = Phase.Exposing(frame, now)
            return Action.Expose(frame, if (settings.shutter.isOpenExposure) settings.openSeconds else null)
        }

        private fun finish(reason: Outcome.Reason): Action {
            val outcome = Outcome(reason, framesTaken, failedReleases)
            phase = Phase.Finished(outcome)
            isPauseRequested = false
            return Action.Finished(outcome)
        }
    }

    /** A named set of sequence settings. */
    public data class Preset private constructor(val name: String, val settings: Settings) {
        public companion object {
            public const val MAX_NAME_LENGTH: Int = 40

            /** Null when the name is empty once tabs, line breaks and outer spaces are gone. */
            public fun of(name: String, settings: Settings): Preset? {
                val cleaned = name.replace(Regex("[\\r\\n\\t]"), " ").trim()
                if (cleaned.isEmpty()) return null
                return Preset(cleaned.take(MAX_NAME_LENGTH), settings)
            }
        }
    }

    /** Saved presets as one text value: a `name<TAB>spec` line per preset. */
    public fun encodePresets(presets: List<Preset>): String =
        presets.joinToString("\n") { "${it.name}\t${it.settings.spec}" }

    /** Lines that do not parse are skipped. */
    public fun decodePresets(text: String): List<Preset> =
        text.split("\n").filter { it.isNotEmpty() }.mapNotNull { line ->
            val parts = line.split("\t", limit = 2)
            if (parts.size == 2) Preset.of(parts[0], Settings.fromSpec(parts[1])) else null
        }

    /** The list with [preset] saved: it replaces one of the same name, else joins the end. */
    public fun savingPreset(preset: Preset, presets: List<Preset>): List<Preset> {
        val index = presets.indexOfFirst { it.name == preset.name }
        if (index < 0) return presets + preset
        return presets.toMutableList().also { it[index] = preset }
    }

    public fun removingPreset(name: String, presets: List<Preset>): List<Preset> = presets.filter { it.name != name }

    /** Swift's `rounded()` for the non-negative values here: halves round up. */
    internal fun roundHalfUp(value: Double): Double = floor(value + 0.5)
}

/** Time as the sequence shows it. Twin of Swift `NikonClockText`. */
public object NikonClockText {
    /**
     * "0.5 s", "38.1 s", "1 min 30 s", "1 h", "1 d 12 h": tenths under a minute, else whole
     * seconds in the largest unit and the next one when it is not zero.
     */
    public fun duration(seconds: Double): String {
        val tenths = NikonIntervalSequence.roundHalfUp(maxOf(0.0, seconds) * 10) / 10
        if (tenths < 60) {
            return if (tenths == floor(tenths)) "${tenths.toLong()} s" else "$tenths s"
        }
        val whole = NikonIntervalSequence.roundHalfUp(tenths).toLong()
        val units =
            listOf(
                whole / 86_400 to "d",
                whole % 86_400 / 3600 to "h",
                whole % 3600 / 60 to "min",
                whole % 60 to "s",
            )
        val first = units.indexOfFirst { it.first > 0 }
        if (first < 0) return "0 s"
        val parts = mutableListOf("${units[first].first} ${units[first].second}")
        if (first + 1 < units.size && units[first + 1].first > 0) {
            parts += "${units[first + 1].first} ${units[first + 1].second}"
        }
        return parts.joinToString(" ")
    }

    /** "0:05", "12:34", "1:02:05": a running clock. */
    public fun clock(seconds: Int): String {
        val total = maxOf(0, seconds)
        val hours = total / 3600
        val minutes = total % 3600 / 60
        val rest = total % 60
        val padded = rest.toString().padStart(2, '0')
        if (hours == 0) return "$minutes:$padded"
        return "$hours:${minutes.toString().padStart(2, '0')}:$padded"
    }

    /** A countdown shows the next whole second up, so it reads 0:01 until the moment arrives. */
    public fun countdown(seconds: Double): String = clock(ceil(maxOf(0.0, seconds)).toInt())

    /** Elapsed time shows the whole seconds passed. */
    public fun elapsed(seconds: Double): String = clock(floor(maxOf(0.0, seconds)).toInt())
}
