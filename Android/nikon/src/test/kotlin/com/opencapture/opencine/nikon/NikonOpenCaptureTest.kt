package com.opencapture.opencine.nikon

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * The Kotlin half of `Fixtures/nikon-open-capture.tsv`: the messages and the completion event of
 * the body's focus shift and interval timer runs. Swift reads the same rows
 * (`NikonOpenCaptureTests`). The status dataset itself is decoded in Swift; Kotlin reads the
 * native `"<condition> <shots> <seconds>"` wire.
 */
class NikonOpenCaptureTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "nikon-open-capture.tsv")
            .takeIf { it.isFile }
            ?.readLines()
            .orEmpty()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    private fun rows(kind: String) = rows.filter { it[0] == kind }

    private fun sort(name: String) =
        if (name == "focusShift") NikonOpenCaptureSort.FOCUS_SHIFT else NikonOpenCaptureSort.INTERVAL_TIMER

    @Test fun sortsCarryTheCaptureSortValues() {
        assertEquals(1, NikonOpenCaptureSort.INTERVAL_TIMER.rawValue)
        assertEquals(2, NikonOpenCaptureSort.FOCUS_SHIFT.rawValue)
        assertEquals(0xC10F, NikonOpenCaptureCompletion.EVENT_CODE)
    }

    @Test fun startedRunsReadAsTheFixtureSays() {
        val rows = rows("started")
        assertTrue(rows.size >= 2)
        rows.forEach {
            val start = NikonOpenCaptureStart(sort(it[1]), it[2].toLong(), it[3].toLong())
            assertEquals(it[4], start.message, "$it")
        }
    }

    @Test fun completionEventsReadAsTheFixtureSays() {
        val rows = rows("complete")
        assertTrue(rows.size >= 4)
        rows.forEach {
            val event =
                CameraSessionEvent.Unknown(0xC10F, 0L, listOf(it[2].toLong(), it[3].toLong(16)))
            val completion = NikonOpenCaptureCompletion.from(event) ?: error("no completion: $it")
            assertEquals(it[4] == "1", completion.startedOnCamera, "$it")
            assertEquals(it[5], completion.message(sort(it[1])), "$it")
        }
        assertNull(NikonOpenCaptureCompletion.from(CameraSessionEvent.Unknown(0x4002, 0L, listOf(1L))))
    }

    @Test fun captureSkipEventsReadAsTheFixtureSays() {
        val rows = rows("skip")
        assertTrue(rows.size >= 2)
        rows.forEach {
            val event = CameraSessionEvent.Unknown(0xC103, 0L, listOf(it[1].toLong()))
            val skip = NikonCaptureSkip.from(event) ?: error("no skip: $it")
            assertEquals(it[2], skip.message, "$it")
        }
        assertNull(NikonCaptureSkip.from(CameraSessionEvent.Unknown(0xC10F, 0L, listOf(1L))))
    }

    @Test fun refusalsReadAsTheFixtureSays() {
        val rows = rows("refusal")
        assertTrue(rows.size >= 8)
        rows.forEach { assertEquals(it[3], sort(it[1]).refusalMessage(it[2].toInt(16)), "$it") }
        assertEquals(
            "Camera focus shift: the camera did not answer.",
            NikonOpenCaptureRefusal(null).message(NikonOpenCaptureSort.FOCUS_SHIFT),
        )
    }

    @Test fun theNativeInfoWireDecodes() {
        val rows = rows("info").filter { it[2] != "-" }
        assertTrue(rows.size >= 3)
        rows.forEach {
            val condition =
                when (it[2]) {
                    "stopped" -> 0
                    "intervalTimer" -> 1
                    "focusShift" -> 2
                    else -> it[1].substring(4, 6).toInt(16)
                }
            val info = NikonOpenCaptureInfo.fromWire("$condition ${it[3]} ${it[4]}") ?: error("$it")
            assertEquals(NikonSpecialShootingMode.of(condition), info.condition, "$it")
            assertEquals(it[3].toLong(), info.shots)
            assertEquals(it[4].toLong(), info.seconds)
        }
        assertTrue(NikonOpenCaptureInfo.fromWire("2 20 0")!!.isRunning(NikonOpenCaptureSort.FOCUS_SHIFT))
        assertNull(NikonOpenCaptureInfo.fromWire("2 20"))
        assertNull(NikonOpenCaptureInfo.fromWire(null))
    }
}
