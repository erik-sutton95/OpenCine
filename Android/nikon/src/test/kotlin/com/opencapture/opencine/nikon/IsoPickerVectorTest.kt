package com.opencapture.opencine.nikon

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The Kotlin half of `Fixtures/nikon-iso-picker.tsv` (Swift `ISOPickerVectorTests`): the movie ISO
 * drum is the body's own list for the codec, the ladders stand in only when it lists none, and
 * only a ZR marks native bases.
 */
class IsoPickerVectorTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "nikon-iso-picker.tsv")
            .readLines()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    private fun list(text: String): List<String>? =
        when (text) {
            "-" -> null
            "unified" -> IsoPickerPolicy.unifiedOptions
            "low" -> IsoPickerPolicy.lowBaseOptions
            "high" -> IsoPickerPolicy.highBaseOptions
            else -> text.split(",")
        }

    @Test
    fun theDrumIsTheBodysListForTheCodec() {
        val options = rows.filter { it.first() == "options" }
        assertTrue(options.size >= 10)
        for (row in options) {
            assertEquals(
                list(row[4]),
                IsoPickerPolicy.options(codec = row[1], modeIndex = row[2].toInt(), advertised = list(row[3])),
                "$row",
            )
        }
    }

    @Test
    fun onlyAZRMarksNativeBases() {
        val marks = rows.filter { it.first() == "marks" }
        assertTrue(marks.size >= 8)
        for (row in marks) {
            assertEquals(
                list(row[4]).orEmpty().toSet(),
                IsoPickerPolicy.markedValues(row[1], row[2].toInt(), row[3].takeUnless { it == "-" }),
                "$row",
            )
        }
    }
}
