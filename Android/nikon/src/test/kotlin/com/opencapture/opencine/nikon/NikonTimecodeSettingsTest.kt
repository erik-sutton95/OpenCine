package com.opencapture.opencine.nikon

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The Kotlin half of `Fixtures/nikon-timecode.tsv`. Swift owns the same choices and rules in
 * `Sources/OpenCineNikon/NikonTimecode.swift` and reads the same rows (`NikonTimecodeTests`), so a
 * rule edited on one side only fails a test.
 */
class NikonTimecodeSettingsTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "nikon-timecode.tsv")
            .takeIf { it.isFile }
            ?.readLines()
            .orEmpty()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    private val controls =
        mapOf(
            "recording" to CameraControl.RECORD_TIMECODE,
            "countUp" to CameraControl.TIMECODE_COUNT_UP,
            "dropFrame" to CameraControl.TIMECODE_DROP_FRAME,
            "origin" to CameraControl.TIMECODE_ORIGIN,
        )

    @Test fun choicesAndDefaultsMatchTheSharedFixture() {
        val options =
            mapOf(
                "recording" to NikonTimecodeSettings.recordingOptions,
                "countUp" to NikonTimecodeSettings.countUpOptions,
                "dropFrame" to NikonTimecodeSettings.dropFrameOptions,
                "origin" to NikonTimecodeSettings.originPresets,
            )
        val bases =
            mapOf(
                "recording" to NikonTimecodeSettings.RECORDING_BASE,
                "countUp" to NikonTimecodeSettings.COUNT_UP_BASE,
                "dropFrame" to NikonTimecodeSettings.DROP_FRAME_BASE,
                "origin" to NikonTimecodeSettings.ORIGIN_BASE,
            )
        val optionRows = rows.filter { it[0] == "options" }
        assertEquals(options.size, optionRows.size, "fixture missing")
        optionRows.forEach { assertEquals(it.drop(2), options[it[1]], it[1]) }
        val baseRows = rows.filter { it[0] == "base" }
        assertEquals(bases.size, baseRows.size)
        baseRows.forEach { assertEquals(it[2], bases[it[1]], it[1]) }
        // The session offers the same choices for every timecode control.
        val capabilities = CameraControlCapabilities()
        controls.forEach { (setting, control) -> assertEquals(options[setting], capabilities.options(control)) }
    }

    @Test fun locksFollowTheFixture() {
        val lockRows = rows.filter { it[0] == "lock" }
        assertTrue(lockRows.isNotEmpty())
        lockRows.forEach { row ->
            val locked =
                !NikonTimecodeSettings.isWritable(
                    controls.getValue(row[3]),
                    isRecording = row[1] == "1",
                    recording = row[2].takeUnless { it == "-" },
                )
            assertEquals(row[4] == "1", locked, row.toString())
        }
    }

    @Test fun manualFrameRangeFollowsTheFixture() {
        val frameRows = rows.filter { it[0] == "maxFrame" }
        assertTrue(frameRows.isNotEmpty())
        frameRows.forEach { row ->
            assertEquals(row[2].takeUnless { it == "-" }?.toInt(), NikonTimecodeSettings.maxFrame(row[1].toDouble()), row.toString())
        }
        assertEquals(null, NikonTimecodeSettings.maxFrame(null))
    }

    @Test fun originLabelsFollowTheFixture() {
        val originRows = rows.filter { it[0] == "origin" }
        assertTrue(originRows.isNotEmpty())
        originRows.forEach { row ->
            assertEquals(row[2].takeUnless { it == "-" }, NikonTimecodeSettings.originLabel(row[1]), row.toString())
        }
    }

    @Test fun originPickerKeepsTheBodysManualValueBesideThePresets() {
        assertEquals(NikonTimecodeSettings.originPresets, NikonTimecodeSettings.originOptions(null))
        assertEquals(NikonTimecodeSettings.originPresets, NikonTimecodeSettings.originOptions("01:00:00:00"))
        assertEquals(
            listOf("00:00:00:00", "01:00:00:00", "10:00:00:00", "02:30:00:05", "Current time"),
            NikonTimecodeSettings.originOptions("02:30:00:05"),
        )
    }
}
