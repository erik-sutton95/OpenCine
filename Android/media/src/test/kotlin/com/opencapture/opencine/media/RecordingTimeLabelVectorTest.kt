package com.opencapture.opencine.media

import com.opencapture.opencine.core.ObservationOrigin
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The Kotlin half of `Fixtures/recording-time.tsv`; Swift reads the same rows. */
class RecordingTimeLabelVectorTest {
    private val rows: List<List<String>> =
        File(requireNotNull(System.getProperty("opencine.fixtures")), "recording-time.tsv")
            .readLines()
            .filter { it.isNotEmpty() && !it.startsWith("#") }
            .map { it.split('\t') }

    @Test fun labelsReadTheSharedText() {
        assertTrue(rows.size > 8)
        for (row in rows) {
            val origin = if (row[1] == "estimated") ObservationOrigin.ESTIMATED else ObservationOrigin.CAMERA_REPORTED
            assertEquals(row[2], RecordingTimeLabel.label(row[0].toLongOrNull(), origin) ?: "-", row.toString())
        }
    }
}
