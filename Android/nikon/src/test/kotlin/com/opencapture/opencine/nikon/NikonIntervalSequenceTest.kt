package com.opencapture.opencine.nikon

import com.opencapture.opencine.nikon.NikonIntervalSequence.Action
import com.opencapture.opencine.nikon.NikonIntervalSequence.Field
import com.opencapture.opencine.nikon.NikonIntervalSequence.Settings
import java.io.File
import kotlin.math.abs
import kotlin.math.floor
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.test.fail

/**
 * The Kotlin half of `Fixtures/nikon-interval-sequence.tsv`. Swift owns the same rules in
 * `Sources/OpenCineNikon/NikonIntervalSequence.swift` and reads the same rows
 * (`NikonIntervalSequenceTests`), so a rule edited on one side only fails a test.
 */
class NikonIntervalSequenceTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "nikon-interval-sequence.tsv")
            .takeIf { it.isFile }
            ?.readLines()
            .orEmpty()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    private fun rows(kind: String) = rows.filter { it[0] == kind }

    private fun field(name: String) = Field.entries.first { it.key == name }

    private fun close(a: Double, b: Double) = abs(a - b) < 1e-9

    @Test fun defaultsMatchTheSharedFixture() {
        val row = rows("default").firstOrNull() ?: fail("fixture missing")
        assertEquals(row[1], Settings().spec)
        assertEquals(Settings(), Settings.fromSpec(row[1]))
        assertEquals(listOf("Camera", "Bulb", "Time"), NikonIntervalSequence.Shutter.entries.map { it.label })
        assertEquals(
            listOf("Shots", "Duration", "Until stopped"),
            NikonIntervalSequence.Finish.entries.map { it.label },
        )
        assertEquals(listOf("Gap", "Interval"), NikonIntervalSequence.Spacing.entries.map { it.label })
    }

    @Test fun settingsStayInsideTheirRanges() {
        val rows = rows("clamp")
        assertTrue(rows.size >= 10)
        rows.forEach {
            val settings = Settings().setting(field(it[1]), it[2].toDouble())
            assertTrue(close(it[3].toDouble(), settings.value(field(it[1]))), "$it")
        }
    }

    @Test fun steppersWalkTheirLadders() {
        val rows = rows("stepBy")
        assertTrue(rows.size >= 10)
        rows.forEach {
            val field = field(it[1])
            val next = Settings().setting(field, it[2].toDouble()).stepping(field, it[3].toInt())
            assertTrue(close(it[4].toDouble(), next.value(field)), "$it: ${next.value(field)}")
        }
    }

    @Test fun timesReadAsTheFixtureSays() {
        val durations = rows("duration")
        val clocks = rows("clock")
        assertTrue(durations.size >= 10 && clocks.size >= 5)
        durations.forEach { assertEquals(it[2], NikonClockText.duration(it[1].toDouble()), "$it") }
        clocks.forEach { assertEquals(it[2], NikonClockText.clock(it[1].toInt()), "$it") }
        assertEquals("2 s", Settings(gapSeconds = 2.0).label(Field.GAP))
        assertEquals("50", Settings(shots = 50).label(Field.SHOTS))
    }

    @Test fun shutterLabelsGiveTheirExposure() {
        val rows = rows("exposure")
        assertTrue(rows.size >= 6)
        rows.forEach {
            val seconds = NikonIntervalSequence.exposureSeconds(it[1])
            if (it[2] == "-") {
                assertNull(seconds, "$it")
            } else {
                assertTrue(seconds != null && close(it[2].toDouble(), seconds), "$it")
            }
        }
    }

    @Test fun estimatesFollowTheSettings() {
        val rows = rows("estimate")
        assertTrue(rows.size >= 6)
        rows.forEach {
            val settings = Settings.fromSpec(it[1])
            val exposure = it[2].toDoubleOrNull()
            assertEquals(it[3], settings.plannedFrames(exposure)?.toString() ?: "-", "$it")
            assertEquals(it[4], settings.estimatedSeconds(exposure)?.let(NikonClockText::duration) ?: "-", "$it")
            assertEquals(it[5], settings.clipSeconds(exposure)?.let(NikonClockText::duration) ?: "-", "$it")
        }
    }

    @Test fun presetsAreNamedAfterTheirSettingsAndReadBack() {
        val rows = rows("summary")
        assertTrue(rows.size >= 3)
        rows.forEach {
            val settings = Settings.fromSpec(it[1])
            assertEquals(it[2], settings.summary, "$it")
            assertEquals(settings, Settings.fromSpec(settings.spec), "$it")
        }
        val bulb = Settings.fromSpec("shutter=bulb,open=30,gap=0.5")
        val first = NikonIntervalSequence.Preset.of(" Stars\tnorth ", bulb) ?: fail("no preset")
        assertEquals("Stars north", first.name)
        assertNull(NikonIntervalSequence.Preset.of(" \n ", bulb))
        val second = NikonIntervalSequence.Preset.of("Clouds", Settings()) ?: fail("no preset")
        val saved = NikonIntervalSequence.savingPreset(second, NikonIntervalSequence.savingPreset(first, emptyList()))
        val text = NikonIntervalSequence.encodePresets(saved)
        assertEquals(saved, NikonIntervalSequence.decodePresets(text))
        assertEquals(saved, NikonIntervalSequence.decodePresets(text + "\nbroken line"))
        val replaced = NikonIntervalSequence.Preset.of("Stars north", Settings(shots = 5)) ?: fail("no preset")
        val updated = NikonIntervalSequence.savingPreset(replaced, saved)
        assertEquals(listOf("Stars north", "Clouds"), updated.map { it.name })
        assertEquals(5, updated[0].settings.shots)
        assertEquals(1, NikonIntervalSequence.removingPreset("Clouds", updated).size)
    }

    @Test fun aSequenceStartsOnlyWhereItsShutterWorks() {
        val rows = rows("block")
        assertTrue(rows.size >= 6)
        rows.forEach {
            val shutter = NikonIntervalSequence.Shutter.entries.first { s -> s.key == it[4] }
            val reason =
                Settings(shutter = shutter).blockedReason(
                    isPhotography = it[1] == "1",
                    exposureMode = it[2].takeIf { mode -> mode != "-" },
                    offersTime = it[3] == "1",
                )
            assertEquals(it[5].takeIf { text -> text != "-" }, reason, "$it")
        }
    }

    @Test fun outcomesReadAsTheFixtureSays() {
        val rows = rows("message")
        assertTrue(rows.size >= 5)
        rows.forEach {
            val reason = NikonIntervalSequence.Outcome.Reason.entries.first { r -> r.key == it[1] }
            val outcome = NikonIntervalSequence.Outcome(reason, it[2].toInt(), it[3].toInt())
            assertEquals(it[4], outcome.message, "$it")
        }
    }

    @Test fun runsFollowTheFixtureScripts() {
        val runs = rows("run")
        assertTrue(runs.size >= 12)
        runs.forEach { row ->
            val run = NikonIntervalSequence.Run(Settings.fromSpec(row[2]))
            val events = row[3].split(" ")
            val expected = row[4].split(" ")
            assertEquals(expected.size, events.size, row[1])
            events.zip(expected).forEach { (event, want) ->
                assertEquals(want, describe(feed(event, run)), "${row[1]}: $event")
            }
        }
    }

    @Test fun statusAndOverlayLabelsFollowTheRun() {
        val statuses = rows("status")
        val overlays = rows("overlay")
        assertTrue(statuses.size >= 6 && overlays.size >= 6)
        statuses.forEach {
            val run = replay(it[1], it[2])
            assertEquals(it[4], run.statusLabel(it[3].toDouble()), "$it")
        }
        overlays.forEach {
            val run = replay(it[1], it[2])
            val label = run.overlayLabel(it[3].toDouble(), showCountdown = it[4] == "1", showProgress = it[5] == "1")
            assertEquals(it[6], label ?: "-", "$it")
        }
    }

    private fun replay(spec: String, events: String): NikonIntervalSequence.Run {
        val run = NikonIntervalSequence.Run(Settings.fromSpec(spec))
        events.split(" ").forEach { feed(it, run) }
        return run
    }

    private fun feed(event: String, run: NikonIntervalSequence.Run): Action? {
        val (name, time) = event.split("@")
        val at = time.toDouble()
        return when (name) {
            "start" -> run.start(at)
            "done" -> run.exposureEnded(succeeded = true, now = at)
            "fail" -> run.exposureEnded(succeeded = false, now = at)
            "waited" -> run.waitEnded(at)
            "pause" -> run.pause(at)
            "resume" -> run.resume(at)
            "stop" -> run.stop(at)
            else -> fail("unknown event $event")
        }
    }

    private fun describe(action: Action?): String =
        when (action) {
            null -> "-"
            is Action.Expose -> action.openSeconds?.let { "expose:${action.frame}:${number(it)}" } ?: "expose:${action.frame}"
            is Action.Wait -> "wait:${number(action.until)}"
            Action.Close -> "close"
            Action.Paused -> "paused"
            is Action.Finished ->
                "done:${action.outcome.reason.key}:${action.outcome.frames}:${action.outcome.failedReleases}"
        }

    private fun number(value: Double): String {
        val tenths = floor(value * 10 + 0.5) / 10
        return if (tenths == floor(tenths)) tenths.toLong().toString() else tenths.toString()
    }
}
