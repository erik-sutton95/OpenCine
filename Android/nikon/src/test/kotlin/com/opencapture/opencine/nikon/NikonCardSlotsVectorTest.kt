package com.opencapture.opencine.nikon

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The Kotlin half of `Fixtures/nikon-card-slots.tsv`; Swift reads the same rows. */
class NikonCardSlotsVectorTest {
    private val rows: List<List<String>> =
        File(requireNotNull(System.getProperty("opencine.fixtures")), "nikon-card-slots.tsv")
            .readLines()
            .filter { it.isNotEmpty() && !it.startsWith("#") }
            .map { it.split('\t') }

    @Test fun rawValuesNameSlotsOneAndTwo() {
        val raw = rows.filter { it[0] == "raw" }
        assertTrue(raw.size >= 4)
        for (row in raw) {
            assertEquals(row[2], NikonCardSlots.movieRecordSlot(row[1].toInt())?.toString() ?: "-", row.toString())
        }
    }

    @Test fun labelsWriteTheirSlot() {
        val labels = rows.filter { it[0] == "label" }
        assertTrue(labels.size >= 4)
        for (row in labels) {
            assertEquals(row[2], NikonCardSlots.movieRecordSlot(row[1])?.toString() ?: "-", row.toString())
        }
        assertEquals("Slot 2", NikonCardSlots.label(2))
    }

    @Test fun cardsShowFreeSpaceAndTheSwitchIsGated() {
        val slotRows = rows.filter { it[0] == "slots" }
        assertTrue(slotRows.size >= 6)
        for (row in slotRows) {
            val cards =
                if (row[1] == "-") emptyList()
                else row[1].split(',').map { pair ->
                    val (slot, free) = pair.split(':')
                    NikonCardSlots.Card(slot.toInt(), free.toLongOrNull())
                }
            val slots = NikonCardSlots(cards, row[2].toIntOrNull())
            val shown = slots.entries.joinToString(" ") { "${it.slot}${if (it.isActive) "*" else ""}:${it.free}" }
            assertEquals(row[5], shown.ifEmpty { "-" }, row.toString())
            val target = slots.switchTarget(recording = row[3] == "1", settable = row[4] == "1")
            assertEquals(row[6], target?.toString() ?: "-", row.toString())
        }
    }
}
