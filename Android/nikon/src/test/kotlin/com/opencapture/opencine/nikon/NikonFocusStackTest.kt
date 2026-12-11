package com.opencapture.opencine.nikon

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.test.fail

/**
 * The Kotlin half of `Fixtures/nikon-focus-stack.tsv`. Swift owns the same rules in
 * `Sources/OpenCineNikon/NikonFocusStack.swift` and reads the same rows (`NikonFocusStackTests`),
 * so a rule edited on one side only fails a test.
 */
class NikonFocusStackTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "nikon-focus-stack.tsv")
            .takeIf { it.isFile }
            ?.readLines()
            .orEmpty()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    private fun rows(kind: String) = rows.filter { it[0] == kind }

    @Test fun defaultsMatchTheSharedFixture() {
        val row = rows("default").firstOrNull() ?: fail("fixture missing")
        val settings = NikonFocusStack.Settings()
        assertEquals(row[1].toInt(), settings.frames)
        assertEquals(row[2].toInt(), settings.step)
        assertEquals(row[3], settings.direction.label)
        assertEquals(listOf(1, 2, 4, 8, 16, 32), NikonFocusStack.stepOptions)
        assertEquals(2..100, NikonFocusStack.FRAME_RANGE)
        assertEquals(listOf("Near", "Infinity"), NikonFocusStack.Direction.entries.map { it.label })
    }

    @Test fun framesAndStepStayOnTheirLadders() {
        val frames = rows("frames")
        val steps = rows("step")
        val walks = rows("stepBy")
        assertTrue(frames.isNotEmpty() && steps.isNotEmpty() && walks.isNotEmpty())
        frames.forEach {
            assertEquals(it[2].toInt(), NikonFocusStack.Settings(frames = it[1].toInt()).frames, "$it")
        }
        steps.forEach {
            val settings = NikonFocusStack.Settings(step = it[1].toInt())
            assertEquals(it[2].toInt(), settings.step, "$it")
            assertEquals(it[3].toInt(), settings.pulses, "$it")
        }
        walks.forEach {
            assertEquals(it[3].toInt(), NikonFocusStack.stepAfter(it[1].toInt(), it[2].toInt()), "$it")
        }
    }

    @Test fun aStackStartsOnlyInPhotoModeWithADrivableFocusMode() {
        val rows = rows("block")
        assertTrue(rows.size >= 5)
        rows.forEach {
            val reason =
                NikonFocusStack.blockedReason(it[1] == "1", it[2].takeUnless { mode -> mode == "-" })
            assertEquals(it[3].takeUnless { text -> text == "-" }, reason, "$it")
        }
    }

    @Test fun outcomesReadAsTheFixtureSays() {
        val rows = rows("message")
        assertTrue(rows.size >= 6)
        rows.forEach { assertEquals(it[3], outcome(it[1], it[2].toInt()).message, "$it") }
    }

    @Test fun runsFollowTheFixtureScripts() {
        val runs = rows("run")
        assertTrue(runs.size >= 10)
        runs.forEach { row ->
            val direction = NikonFocusStack.Direction.entries.first { it.label == row[4] }
            val run =
                NikonFocusStack.Run(
                    NikonFocusStack.Settings(row[2].toInt(), row[3].toInt(), direction),
                )
            val events = row[5].split(" ")
            val expected = row[6].split(" ")
            assertEquals(expected.size, events.size, row[1])
            assertEquals(expected, events.map { describe(feed(it, run)) }, row[1])
        }
    }

    @Test fun progressCountsTakenFramesAndEndsWithTheOutcome() {
        val run = NikonFocusStack.Run(NikonFocusStack.Settings(frames = 2))
        assertEquals("0/2", run.progressLabel)
        assertFalse(run.isRunning)
        run.start()
        assertTrue(run.isRunning)
        run.shotEnded(true)
        assertEquals("1/2", run.progressLabel)
        run.driveEnded(NikonFocusStack.Drive.MOVED)
        run.shotEnded(true)
        assertFalse(run.isRunning)
        assertEquals(NikonFocusStack.Outcome.Completed(2), run.outcome)
        assertNull(run.start())
    }

    @Test fun driveOutcomesMapFromTheSessionsMFDriveOutcome() {
        assertEquals(NikonFocusStack.Drive.MOVED, NikonFocusStack.Drive.of(MFDriveOutcome.Complete))
        assertEquals(NikonFocusStack.Drive.REACHED_LIMIT, NikonFocusStack.Drive.of(MFDriveOutcome.EndOfTravel))
        assertEquals(NikonFocusStack.Drive.STEP_TOO_SMALL, NikonFocusStack.Drive.of(MFDriveOutcome.StepTooSmall))
        assertEquals(NikonFocusStack.Drive.REFUSED, NikonFocusStack.Drive.of(MFDriveOutcome.Refused(0x2019)))
    }

    private fun feed(event: String, run: NikonFocusStack.Run): NikonFocusStack.Action? =
        when (event) {
            "start" -> run.start()
            "shot" -> run.shotEnded(true)
            "shotFailed" -> run.shotEnded(false)
            "moved" -> run.driveEnded(NikonFocusStack.Drive.MOVED)
            "limit" -> run.driveEnded(NikonFocusStack.Drive.REACHED_LIMIT)
            "tooSmall" -> run.driveEnded(NikonFocusStack.Drive.STEP_TOO_SMALL)
            "refused" -> run.driveEnded(NikonFocusStack.Drive.REFUSED)
            "paused" -> run.pauseEnded()
            "cancel" -> {
                run.cancel()
                null
            }
            else -> fail("unknown event $event")
        }

    private fun describe(action: NikonFocusStack.Action?): String =
        when (action) {
            null -> "-"
            is NikonFocusStack.Action.Shoot -> "shoot:${action.frame}"
            is NikonFocusStack.Action.Drive ->
                "drive:${if (action.towardNear) "near" else "infinity"}:${action.pulses}"
            NikonFocusStack.Action.Pause -> "pause"
            is NikonFocusStack.Action.Finished ->
                "done:${name(action.outcome)}:${action.outcome.frames}"
        }

    private fun name(outcome: NikonFocusStack.Outcome): String =
        when (outcome) {
            is NikonFocusStack.Outcome.Completed -> "completed"
            is NikonFocusStack.Outcome.ReachedFocusLimit -> "limit"
            is NikonFocusStack.Outcome.Cancelled -> "cancelled"
            is NikonFocusStack.Outcome.Failed ->
                when (outcome.reason) {
                    NikonFocusStack.Outcome.Failure.RELEASE_FAILED -> "release"
                    NikonFocusStack.Outcome.Failure.LENS_DID_NOT_MOVE -> "lens"
                    NikonFocusStack.Outcome.Failure.STEP_TOO_SMALL -> "step"
                }
        }

    private fun outcome(name: String, frames: Int): NikonFocusStack.Outcome =
        when (name) {
            "completed" -> NikonFocusStack.Outcome.Completed(frames)
            "limit" -> NikonFocusStack.Outcome.ReachedFocusLimit(frames)
            "cancelled" -> NikonFocusStack.Outcome.Cancelled(frames)
            "release" -> NikonFocusStack.Outcome.Failed(frames, NikonFocusStack.Outcome.Failure.RELEASE_FAILED)
            "lens" -> NikonFocusStack.Outcome.Failed(frames, NikonFocusStack.Outcome.Failure.LENS_DID_NOT_MOVE)
            "step" -> NikonFocusStack.Outcome.Failed(frames, NikonFocusStack.Outcome.Failure.STEP_TOO_SMALL)
            else -> fail("unknown outcome $name")
        }
}
