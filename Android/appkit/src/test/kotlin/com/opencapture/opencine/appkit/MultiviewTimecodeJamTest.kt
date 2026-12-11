package com.opencapture.opencine.appkit

import com.opencapture.opencine.core.CameraTimecode
import com.opencapture.opencine.core.MonotonicInstant
import com.opencapture.opencine.multicam.TimecodeJam
import com.opencapture.opencine.multicam.TimecodeJamCamera
import com.opencapture.opencine.multicam.TimecodeJamMode
import com.opencapture.opencine.multicam.TimecodeJamReadBack
import com.opencapture.opencine.multicam.TimecodeJamReadiness
import com.opencapture.opencine.multicam.TimecodeJamStart
import com.opencapture.opencine.multicam.TimecodeJamTarget
import java.util.Calendar
import java.util.TimeZone
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration
import kotlinx.coroutines.test.runTest

/** The Multiview TC tool and its Timecode Jam panel (#454). Swift twin: `MultiviewTimecodeJamTests`. */
class MultiviewTimecodeJamTest {
    @Test
    fun theTCToolIsOfferedOnlyWhereTheHostJamsAnOccupiedSlot() {
        assertEquals(MultiviewTool.TIMECODE, MultiviewTool.SCREEN.last())
        val none = MultiviewToolAvailability()
        assertEquals(listOf(MultiviewTool.LAYOUT, MultiviewTool.FIT), none.offeredTools(MultiviewTool.SCREEN, setOf(0)))
        val jams = MultiviewToolAvailability(timecodeSlots = setOf(0, 1))
        assertEquals(
            listOf(MultiviewTool.LAYOUT, MultiviewTool.FIT, MultiviewTool.TIMECODE),
            jams.offeredTools(MultiviewTool.SCREEN, setOf(1)),
        )
        assertEquals(listOf(MultiviewTool.LAYOUT, MultiviewTool.FIT), jams.offeredTools(MultiviewTool.SCREEN, setOf(2)))
    }

    @Test
    fun thePanelListsEachCameraWithItsReadinessAndCountsTheReadyOnes() = runTest {
        val targets = listOf(
            PanelJamTarget(0, "A", TimecodeJamReadiness.READY),
            PanelJamTarget(1, "B", TimecodeJamReadiness.RECORDING),
            PanelJamTarget(2, "C", TimecodeJamReadiness.TIMECODE_OFF),
        )
        val jam = MultiviewTimecodeJam(phoneSecondsOfDay = { 0.0 }) { targets }
        assertTrue(jam.cameras.isEmpty())
        assertEquals("No camera ready", jam.jamTitle)
        assertFalse(jam.canJam)
        jam.refresh()
        assertEquals(listOf("A", "B", "C"), jam.cameras.map { it.name })
        assertEquals(listOf("Ready", "Recording", "Rec TC is off"), jam.cameras.map(jam::status))
        assertEquals(1, jam.readyCount)
        assertEquals("Jam 1 camera", jam.jamTitle)
        assertTrue(jam.canJam)
        targets[1].readiness = TimecodeJamReadiness.READY
        jam.refresh()
        assertEquals("Jam 2 cameras", jam.jamTitle)
    }

    @Test
    fun theStartIsAPresetOrAValidManualEntry() {
        val jam = MultiviewTimecodeJam { emptyList() }
        assertEquals(TimecodeJamMode.FREE_RUN, jam.mode)
        assertEquals(TimecodeJamStart.CurrentTime, jam.start)
        assertEquals(
            listOf("00:00:00:00", "01:00:00:00", "10:00:00:00", "Current Time"),
            MultiviewTimecodeJam.PRESETS.map { it.label },
        )
        jam.select(MultiviewTimecodeJam.PRESETS[1])
        assertEquals("01:00:00:00", jam.start.label)
        assertEquals("01:00:00:00", jam.manualEntry)
        jam.manualEntry = "25:00:00:00"
        assertFalse(jam.manualEntryValid)
        assertFalse(jam.applyManualEntry())
        assertEquals("01:00:00:00", jam.start.label)
        jam.manualEntry = "Current Time"
        assertFalse(jam.manualEntryValid, "the entry is for a manual value only")
        jam.manualEntry = "02:30:15:12"
        assertTrue(jam.manualEntryValid)
        assertTrue(jam.applyManualEntry())
        assertEquals("02:30:15:12", jam.start.label)
        jam.select(TimecodeJamStart.CurrentTime)
        assertEquals(TimecodeJamStart.CurrentTime, jam.start)
        assertEquals("02:30:15:12", jam.manualEntry, "the typed value stays for the next manual jam")
    }

    @Test
    fun aJamWritesTheReadyCamerasReportsEachAndClearsOnAChange() = runTest {
        val a = PanelJamTarget(0, "A", TimecodeJamReadiness.READY, fps = 25)
        val b = PanelJamTarget(1, "B", TimecodeJamReadiness.RECORDING)
        a.running = CameraTimecode(1, 0, 0, 0)
        var elapsed = Duration.ZERO
        lateinit var jam: MultiviewTimecodeJam
        var jammingAtSettle = false
        var titleAtSettle = ""
        jam = MultiviewTimecodeJam(
            now = { MonotonicInstant(elapsed) },
            sleep = {
                jammingAtSettle = jam.jamming
                titleAtSettle = jam.jamTitle
                elapsed += it
            },
            phoneSecondsOfDay = { 0.0 },
        ) { listOf(a, b) }
        jam.select(TimecodeJamMode.REC_RUN)
        jam.select(MultiviewTimecodeJam.PRESETS[1])
        jam.jam()
        assertTrue(jammingAtSettle)
        assertEquals("Jamming…", titleAtSettle)
        assertFalse(jam.jamming)
        assertEquals(listOf(TimecodeJamMode.REC_RUN), a.writes.map { it.first })
        assertEquals(listOf("01:00:00:00"), a.writes.map { TimecodeJam.label(it.second) })
        assertTrue(b.writes.isEmpty())
        assertEquals(listOf("Verified, on time", "Skipped: recording"), jam.cameras.map(jam::status))
        assertEquals("Jammed 1 of 2 cameras", jam.report?.summary)
        jam.select(TimecodeJamMode.FREE_RUN)
        assertNull(jam.report)
        assertEquals(listOf("Ready", "Recording"), jam.cameras.map(jam::status))
    }

    @Test
    fun currentTimeIsThePhonesLocalTimeOfDay() {
        val calendar = Calendar.getInstance(TimeZone.getTimeZone("Europe/Stockholm"))
        calendar.set(2026, Calendar.DECEMBER, 11, 10, 20, 30)
        calendar.set(Calendar.MILLISECOND, 500)
        assertEquals(37_230.5, MultiviewTimecodeJam.secondsOfDay(calendar))
    }
}

private class PanelJamTarget(
    val slot: Int,
    val name: String,
    var readiness: TimecodeJamReadiness,
    val fps: Int? = null,
) : TimecodeJamTarget {
    var running: CameraTimecode? = null
    val writes = mutableListOf<Pair<TimecodeJamMode, CameraTimecode>>()

    override suspend fun prepare(): TimecodeJamCamera = TimecodeJamCamera(slot, name, readiness, fps)

    override suspend fun write(mode: TimecodeJamMode, origin: CameraTimecode) {
        writes += mode to origin
    }

    override suspend fun readBack(origin: CameraTimecode): TimecodeJamReadBack = TimecodeJamReadBack(running, null)
}
