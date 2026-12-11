package com.opencapture.opencine.nikon

import com.opencapture.opencine.vocabulary.RecordBlock
import com.opencapture.opencine.vocabulary.RecordInterruption
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * The Kotlin half of `Fixtures/nikon-record-prohibition.tsv`. Swift decodes the prohibition bits
 * (`NikonRecordProhibitionVectorTests`); Kotlin reads the decoded names off the wire and names an
 * interrupted take itself, so both read the interruption rows.
 */
class NikonRecordProhibitionVectorTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "nikon-record-prohibition.tsv")
            .readLines()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    private fun constant(swiftCase: String): String =
        swiftCase.replace(Regex("([a-z])([A-Z])"), "$1_$2").uppercase()

    @Test
    fun anInterruptedTakeNamesTheDocumentedCause() {
        val interruptions = rows.filter { it.first() == "interruption" }
        assertTrue(interruptions.size >= 3)
        for (row in interruptions) {
            val event = CameraSessionEvent.RecordingInterrupted(
                rawEventCode = 0xC105,
                transactionId = 1,
                rawParameters = emptyList(),
                errorCode = row[1].takeUnless { it == "-" }?.toLong(),
            )
            assertEquals(RecordInterruption.valueOf(constant(row[2])), event.interruption, "$row")
        }
    }

    @Test
    fun everyDecodedReasonCrossesTheWire() {
        val reasons = rows.filter { it.first() == "prohibition" || it.first() == "start" }.map { it.last() }
        for (wire in reasons.filter { it.isNotEmpty() }) {
            assertEquals(
                wire.split(',').map { RecordBlock.valueOf(constant(it)) },
                CameraPropertySnapshotWire.recordBlocks(wire),
                wire,
            )
        }
        assertEquals(emptyList(), CameraPropertySnapshotWire.recordBlocks("none"))
    }

    @Test
    fun aReasonFromANewerCoreStillReadsAsARefusal() {
        assertEquals(
            listOf(RecordBlock.CARD_FULL, RecordBlock.REFUSED),
            CameraPropertySnapshotWire.recordBlocks("cardFull,somethingNew"),
        )
    }

    @Test
    fun theSnapshotCarriesTheBlocksOnlyWhenTheBodyReported() {
        val reported = CameraPropertySnapshotWire.decode("result\taccepted\nrecordBlocks\tcardFull,stillWriting")
        assertEquals(listOf(RecordBlock.CARD_FULL, RecordBlock.STILL_WRITING), reported.snapshot.recordBlocks)
        val clear = CameraPropertySnapshotWire.decode("result\taccepted\nrecordBlocks\tnone")
        assertEquals(emptyList(), clear.snapshot.recordBlocks)
        assertNull(CameraPropertySnapshotWire.decode("result\taccepted").snapshot.recordBlocks)
    }
}
