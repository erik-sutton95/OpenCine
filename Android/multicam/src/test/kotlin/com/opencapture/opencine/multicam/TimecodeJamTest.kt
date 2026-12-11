package com.opencapture.opencine.multicam

import com.opencapture.opencine.core.CameraTimecode
import com.opencapture.opencine.core.MonotonicInstant
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.runBlocking

/**
 * The Kotlin half of `Fixtures/multicam-timecode-jam.tsv`. Swift owns the same rules in
 * `Sources/OpenCineMulticam/TimecodeJam.swift` and reads the same rows (`TimecodeJamTests`), so a
 * rule edited on one side only fails a test.
 */
class TimecodeJamTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "multicam-timecode-jam.tsv")
            .takeIf { it.isFile }
            ?.readLines()
            .orEmpty()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    private fun rows(kind: String) = rows.filter { it[0] == kind }

    /** `key=value,key=value`; a value may hold colons but no commas. */
    private fun fields(text: String): Map<String, String> =
        text.split(",").filter { it.isNotEmpty() }.associate { pair ->
            val parts = pair.split("=", limit = 2)
            parts[0] to parts.getOrElse(1) { "" }
        }

    private fun timecode(label: String): CameraTimecode? = (TimecodeJamStart.of(label) as? TimecodeJamStart.Manual)?.value

    private fun flag(text: String?): Boolean? = when (text) {
        "yes" -> true
        "no" -> false
        else -> null
    }

    private val zero = CameraTimecode(0, 0, 0, 0)

    private fun outcome(text: String): TimecodeJamOutcome {
        val parts = text.split(":")
        return when (parts[0]) {
            "verified" -> TimecodeJamOutcome.Verified(zero, parts[1].toInt())
            "skipped" -> TimecodeJamOutcome.Skipped(TimecodeJamReadiness.of(parts[1])!!)
            "stored" -> TimecodeJamOutcome.Stored(zero)
            "written" -> TimecodeJamOutcome.Written(zero)
            "mismatch" -> TimecodeJamOutcome.Mismatch(zero, zero)
            else -> TimecodeJamOutcome.Refused(TimecodeJamRefusal.GENERIC)
        }
    }

    /** The fixture's short form of an outcome. */
    private fun short(outcome: TimecodeJamOutcome): String = when (outcome) {
        is TimecodeJamOutcome.Verified -> "verified ${outcome.offset}"
        is TimecodeJamOutcome.Mismatch -> "mismatch ${TimecodeJam.label(outcome.expected)}"
        is TimecodeJamOutcome.Stored -> "stored"
        is TimecodeJamOutcome.Written -> "written"
        is TimecodeJamOutcome.Refused -> "refused"
        is TimecodeJamOutcome.Skipped -> "skipped ${outcome.readiness.rawValue}"
    }

    @Test
    fun startsParseAndLabelAsTheFixtureSays() {
        val rows = rows("start")
        assertTrue(rows.size >= 10, "fixture missing")
        for (row in rows) assertEquals(row[2], TimecodeJamStart.of(row[1])?.label ?: "invalid", "$row")
        assertEquals(rows("presets").single()[2], TimecodeJamStart.PRESETS.joinToString("|") { it.label })
        assertEquals(rows("mode").single()[2], TimecodeJamMode.entries.joinToString("|") { it.label })
        assertEquals(TimecodeJamRequest(TimecodeJamMode.FREE_RUN, TimecodeJamStart.CurrentTime), TimecodeJamRequest())
    }

    @Test
    fun eachCameraIsWrittenItsRatesValue() {
        val rows = rows("value")
        assertTrue(rows.size >= 8, "fixture missing")
        for (row in rows) {
            val input = fields(row[2])
            val value = TimecodeJam.value(TimecodeJamStart.of(row[1])!!, input["fps"]?.toIntOrNull(), input.getValue("phone").toDouble())
            assertEquals(row[3], TimecodeJam.label(value), "$row")
        }
    }

    @Test
    fun readBacksVerifyAsTheFixtureSays() {
        val rows = rows("verify")
        assertTrue(rows.size >= 12, "fixture missing")
        for (row in rows) {
            val input = fields(row[1])
            val outcome = TimecodeJam.verify(
                written = timecode(input.getValue("written"))!!,
                mode = TimecodeJamMode.of(input.getValue("mode"))!!,
                framesPerSecond = input["fps"]?.toIntOrNull(),
                elapsed = (input.getValue("elapsed").toDouble() * 1000).toLong().milliseconds,
                observed = timecode(input.getValue("observed")),
                stored = flag(input["stored"]),
            )
            assertEquals(row[2], short(outcome), "$row")
        }
    }

    @Test
    fun readinessAndOutcomesReadAsTheFixtureSays() {
        for (row in rows("readiness")) {
            assertEquals(row.getOrElse(2) { "" }, TimecodeJamReadiness.of(row[1])!!.reason.orEmpty(), "$row")
        }
        val rows = rows("outcome")
        assertTrue(rows.size >= 10, "fixture missing")
        for (row in rows) {
            val parts = row[1].split(",", limit = 2)
            val input = if (parts.size > 1) fields(parts[1]) else emptyMap()
            val outcome = when (parts[0]) {
                "verified" -> TimecodeJamOutcome.Verified(zero, input.getValue("offset").toInt())
                "mismatch" -> TimecodeJamOutcome.Mismatch(timecode(input.getValue("expected"))!!, timecode(input.getValue("observed"))!!)
                "stored" -> TimecodeJamOutcome.Stored(timecode(input.getValue("written"))!!)
                "written" -> TimecodeJamOutcome.Written(timecode(input.getValue("written"))!!)
                "refused" -> TimecodeJamOutcome.Refused(input.getValue("message"))
                else -> TimecodeJamOutcome.Skipped(TimecodeJamReadiness.of(input.getValue("readiness"))!!)
            }
            assertEquals(row[2], outcome.label, "$row")
        }
    }

    @Test
    fun summariesReadAsTheFixtureSays() {
        val rows = rows("summary")
        assertTrue(rows.size >= 7, "fixture missing")
        for (row in rows) {
            val outcomes = if (row[1].isEmpty()) emptyList() else row[1].split("|").map(::outcome)
            assertEquals(row[2], TimecodeJam.summary(outcomes), "$row")
        }
    }

    @Test
    fun jamsRunOverScriptedCamerasAsTheFixtureSays() = runBlocking {
        val rows = rows("run")
        assertTrue(rows.size >= 4, "fixture missing")
        for (row in rows) {
            val input = fields(row[1])
            val request = TimecodeJamRequest(TimecodeJamMode.of(input.getValue("mode"))!!, TimecodeJamStart.of(input.getValue("start"))!!)
            val phone = input.getValue("phone").toDouble()
            val targets = row[2].split("|").mapIndexed { slot, text -> ScriptedJamTarget(slot, text) }
            val clock = VirtualClock()
            val report = TimecodeJam.run(request, targets, clock::now, clock::sleep) { phone }
            assertEquals(row[3], targets.joinToString("|") { "${it.name}=" + short(report.outcomes.getValue(it.slot)) }, "$row")
            assertEquals(row[4], report.summary, "$row")
            targets.filter { it.readiness != TimecodeJamReadiness.READY }.forEach { assertTrue(it.writes.isEmpty(), "$row") }
            targets.filter { it.readiness == TimecodeJamReadiness.READY }.forEach { assertEquals(listOf(request.mode), it.writes.map { w -> w.first }, "$row") }
        }
    }

    @Test
    fun aJamWritesEveryReadyCameraBeforeItWaitsAndReadsBack() = runBlocking {
        val a = ScriptedJamTarget(0, "A:ready:24:ok:01:00:01:12:none")
        val b = ScriptedJamTarget(1, "B:ready:25:ok:01:00:01:12:none")
        val clock = VirtualClock()
        var readsAtSettle = -1
        var writesAtSettle = -1
        val report = TimecodeJam.run(
            TimecodeJamRequest(TimecodeJamMode.FREE_RUN, TimecodeJamStart.of("01:00:00:00")!!),
            listOf(a, b),
            clock::now,
            { duration ->
                writesAtSettle = a.writes.size + b.writes.size
                readsAtSettle = a.readBacks + b.readBacks
                clock.sleep(duration)
            },
        ) { 0.0 }
        // Both writes went out before the settle; neither camera was read yet.
        assertEquals(2, writesAtSettle)
        assertEquals(0, readsAtSettle)
        assertEquals(listOf(1, 1), listOf(a.readBacks, b.readBacks))
        assertEquals(listOf("A", "B"), report.cameras.map { it.name })
        assertTrue(report.ordered.all { it.isJammed })
    }
}

/** Time that moves only when the code under test sleeps. */
private class VirtualClock {
    private var elapsed = Duration.ZERO

    fun now(): MonotonicInstant = MonotonicInstant(elapsed)

    @Suppress("RedundantSuspendModifier")
    suspend fun sleep(duration: Duration) {
        elapsed += duration
    }
}

/** One scripted camera: `<name>:<readiness>[:<fps>:<ok or refuse>[:<running tc or none>:<stored>]]`. */
private class ScriptedJamTarget(val slot: Int, script: String) : TimecodeJamTarget {
    private val parts = script.split(":")
    val name: String = parts[0]
    val readiness: TimecodeJamReadiness = TimecodeJamReadiness.of(parts[1])!!
    private val framesPerSecond = parts.getOrNull(2)?.toIntOrNull()
    private val refuses = parts.getOrNull(3) == "refuse"
    private val running: CameraTimecode? =
        if (parts.size > 4 && parts[4] != "none") (TimecodeJamStart.of(parts.subList(4, 8).joinToString(":")) as TimecodeJamStart.Manual).value else null
    private val stored: Boolean? = when (if (running != null) parts.getOrNull(8) else parts.getOrNull(5)) {
        "yes" -> true
        "no" -> false
        else -> null
    }
    val writes = mutableListOf<Pair<TimecodeJamMode, CameraTimecode>>()
    var readBacks = 0
        private set

    override suspend fun prepare(): TimecodeJamCamera = TimecodeJamCamera(slot, name, readiness, framesPerSecond)

    override suspend fun write(mode: TimecodeJamMode, origin: CameraTimecode) {
        writes += mode to origin
        if (refuses) throw TimecodeJamRefusal("The camera refused the timecode.")
    }

    override suspend fun readBack(origin: CameraTimecode): TimecodeJamReadBack {
        readBacks += 1
        return TimecodeJamReadBack(running, stored)
    }
}
