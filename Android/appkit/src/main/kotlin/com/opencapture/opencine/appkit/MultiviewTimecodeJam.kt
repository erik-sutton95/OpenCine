package com.opencapture.opencine.appkit

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.opencapture.opencine.core.MonotonicInstant
import com.opencapture.opencine.multicam.TimecodeJam
import com.opencapture.opencine.multicam.TimecodeJamCamera
import com.opencapture.opencine.multicam.TimecodeJamMode
import com.opencapture.opencine.multicam.TimecodeJamReadiness
import com.opencapture.opencine.multicam.TimecodeJamReport
import com.opencapture.opencine.multicam.TimecodeJamRequest
import com.opencapture.opencine.multicam.TimecodeJamStart
import com.opencapture.opencine.multicam.TimecodeJamTarget
import java.util.Calendar
import kotlin.time.Duration
import kotlinx.coroutines.delay

/**
 * The Multiview timecode jam panel (#454): the run mode, the start, the cameras and the last jam.
 *
 * The app builds one over its integration's targets ([TimecodeJamTarget], one per camera it can
 * jam) and returns it as [MultiviewHost.timecodeJam]; the stage then offers the TC tool, which
 * opens the panel. The jam itself is [TimecodeJam.run], the same for every app. Swift twin:
 * `MultiviewTimecodeJam`.
 *
 * [targets] lists the cameras to jam now, in slot order (read on every refresh and jam);
 * [phoneSecondsOfDay] is the phone's local time of day (Current Time).
 */
public class MultiviewTimecodeJam(
    private val now: () -> MonotonicInstant = MonotonicInstant::now,
    private val sleep: suspend (Duration) -> Unit = { delay(it) },
    private val phoneSecondsOfDay: () -> Double = { secondsOfDay(Calendar.getInstance()) },
    private val targets: () -> List<TimecodeJamTarget>,
) {
    /** Rec Run or Free Run; Free Run by default (the count runs between takes). */
    public var mode: TimecodeJamMode by mutableStateOf(TimecodeJamMode.FREE_RUN)
        private set

    /** The start the next jam writes; the phone's time of day by default. */
    public var start: TimecodeJamStart by mutableStateOf(TimecodeJamStart.CurrentTime)
        private set

    /** The manual `HH:MM:SS:FF` entry as typed. */
    public var manualEntry: String by mutableStateOf("")

    /** The cameras as the last refresh or jam read them. */
    public var cameras: List<TimecodeJamCamera> by mutableStateOf(emptyList())
        private set

    /** The last jam, cleared when the mode or start changes. */
    public var report: TimecodeJamReport? by mutableStateOf(null)
        private set

    public var jamming: Boolean by mutableStateOf(false)
        private set

    public fun select(mode: TimecodeJamMode) {
        if (mode == this.mode) return
        this.mode = mode
        report = null
    }

    /** Picks a start; a manual one also fills the entry. */
    public fun select(start: TimecodeJamStart) {
        if (start is TimecodeJamStart.Manual) manualEntry = start.label
        if (start == this.start) return
        this.start = start
        report = null
    }

    /** Whether the entry is a manual `HH:MM:SS:FF`. */
    public val manualEntryValid: Boolean get() = TimecodeJamStart.of(manualEntry) is TimecodeJamStart.Manual

    /** Makes the entry the start; false (the start unchanged) when it is not a valid value. */
    public fun applyManualEntry(): Boolean {
        val start = TimecodeJamStart.of(manualEntry) as? TimecodeJamStart.Manual ?: return false
        select(start)
        return true
    }

    /** Reads every camera's readiness again (the panel opens with it). */
    public suspend fun refresh() {
        if (jamming) return
        val next = targets().map { it.prepare() }
        if (jamming) return
        cameras = next
    }

    public val readyCount: Int get() = cameras.count { it.readiness == TimecodeJamReadiness.READY }

    public val canJam: Boolean get() = !jamming && readyCount > 0

    /** The jam button's title. */
    public val jamTitle: String
        get() = when {
            jamming -> "Jamming…"
            readyCount == 0 -> "No camera ready"
            readyCount == 1 -> "Jam 1 camera"
            else -> "Jam $readyCount cameras"
        }

    /** A camera row's line: its last jam's outcome, else why it is skipped, else Ready. */
    public fun status(camera: TimecodeJamCamera): String =
        report?.outcomes?.get(camera.slot)?.label ?: camera.readiness.reason ?: "Ready"

    /** Writes the start to every ready camera and verifies each ([TimecodeJam.run]). */
    public suspend fun jam() {
        if (jamming) return
        jamming = true
        try {
            val report = TimecodeJam.run(TimecodeJamRequest(mode, start), targets(), now, sleep, phoneSecondsOfDay = phoneSecondsOfDay)
            cameras = report.cameras
            this.report = report
        } finally {
            jamming = false
        }
    }

    public companion object {
        /** The start presets: 00:00:00:00, 01:00:00:00, 10:00:00:00 and Current Time. */
        public val PRESETS: List<TimecodeJamStart> = TimecodeJamStart.PRESETS

        /** Seconds since local midnight at [calendar]'s time in its zone, with the fraction. */
        public fun secondsOfDay(calendar: Calendar): Double =
            (calendar.get(Calendar.HOUR_OF_DAY) * 3600 + calendar.get(Calendar.MINUTE) * 60 + calendar.get(Calendar.SECOND)) +
                calendar.get(Calendar.MILLISECOND) / 1000.0
    }
}
