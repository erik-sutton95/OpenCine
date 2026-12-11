package com.opencapture.opencine.vocabulary

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * The Kotlin half of `Fixtures/control-notices.tsv`. Swift reads the same rows
 * (`ControlNoticesVectorTests`), so a refused change reads the same on both platforms.
 */
class ControlNoticesVectorTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "control-notices.tsv")
            .readLines()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    /** The fixture names cases the Swift way (`cameraBusy`); Kotlin constants are `CAMERA_BUSY`. */
    private fun constant(swiftCase: String): String =
        swiftCase.replace(Regex("([a-z])([A-Z])"), "$1_$2").uppercase()

    @Test
    fun everyRefusalReadsTheSharedNotice() {
        val refusals = rows.filter { it.first() == "refusal" }
        assertEquals(ControlRefusal.entries.map { it.name }.toSet(), refusals.map { constant(it[1]) }.toSet())
        for (row in refusals) {
            val refusal = ControlRefusal.valueOf(constant(row[1]))
            assertEquals(row[3], refusal.notice(row[2]), "$row")
            assertEquals(row[4] == "true", refusal.isTransient, "$row")
        }
    }

    @Test
    fun everyGreyTileReasonReadsTheSharedNotice() {
        val reasons = rows.filter { it.first() == "unavailable" }
        assertEquals(
            ControlUnavailability.entries.map { it.name }.toSet(),
            reasons.map { constant(it[1]) }.toSet(),
        )
        for (row in reasons) {
            assertEquals(row[3], ControlUnavailability.valueOf(constant(row[1])).notice(row[2]), "$row")
        }
    }
}
