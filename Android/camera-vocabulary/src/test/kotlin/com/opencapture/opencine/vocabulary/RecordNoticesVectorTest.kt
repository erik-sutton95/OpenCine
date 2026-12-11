package com.opencapture.opencine.vocabulary

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * The Kotlin half of `Fixtures/record-notices.tsv`. Swift reads the same rows
 * (`RecordNoticesVectorTests`), so a blocked or stopped take reads the same on both platforms.
 */
class RecordNoticesVectorTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "record-notices.tsv")
            .readLines()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    /** The fixture names cases the Swift way (`cardFull`); Kotlin constants are `CARD_FULL`. */
    private fun constant(swiftCase: String): String =
        swiftCase.replace(Regex("([a-z])([A-Z])"), "$1_$2").uppercase()

    @Test
    fun everyBlockReadsTheSharedNotice() {
        val blocks = rows.filter { it.first() == "block" }
        assertEquals(RecordBlock.entries.map { it.name }, blocks.map { constant(it[1]) }, "priority order")
        for (row in blocks) {
            val block = RecordBlock.valueOf(constant(row[1]))
            assertEquals(row[2], block.notice, "$row")
            assertEquals(row[3] == "true", block.isAnnounced, "$row")
        }
    }

    @Test
    fun everyInterruptionReadsTheSharedNotice() {
        val interruptions = rows.filter { it.first() == "interruption" }
        assertEquals(RecordInterruption.entries.map { it.name }.toSet(), interruptions.map { constant(it[1]) }.toSet())
        for (row in interruptions) {
            assertEquals(row[2], RecordInterruption.valueOf(constant(row[1])).notice, "$row")
        }
    }

    @Test
    fun aNoticeCarriesItsSeverity() {
        val severities = rows.filter { it.first() == "severity" }
        assertTrue(severities.isNotEmpty())
        for (row in severities) {
            assertEquals(row[2].uppercase(), NoticeSeverity.of(row[1]).name, "$row")
        }
    }

    @Test
    fun theMostActionableReasonLeads() {
        assertEquals(
            RecordBlock.CARD_FULL,
            RecordBlock.primary(listOf(RecordBlock.STILL_WRITING, RecordBlock.CARD_FULL, RecordBlock.LENS_ERROR)),
        )
        assertNull(RecordBlock.primary(emptyList()))
    }
}
