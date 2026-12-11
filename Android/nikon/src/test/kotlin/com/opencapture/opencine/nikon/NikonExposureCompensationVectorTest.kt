package com.opencapture.opencine.nikon

import com.opencapture.opencine.vocabulary.ControlUnavailability
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The Kotlin half of `Fixtures/nikon-exposure-compensation.tsv` (Swift
 * `NikonExposureCompensationVectorTests`): the stops and unavailable rows. The raw, label and ladder
 * rows belong to the Swift encoder.
 */
class NikonExposureCompensationVectorTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "nikon-exposure-compensation.tsv")
            .readLines()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    private fun value(text: String): String? = text.takeUnless { it == "-" }

    private fun reason(text: String): ControlUnavailability? =
        value(text)?.let { ControlUnavailability.valueOf(it.replace(Regex("([a-z])([A-Z])"), "$1_$2").uppercase()) }

    @Test
    fun aLabelIsAnExactCommonValue() {
        val stops = rows.filter { it.first() == "stops" }
        assertTrue(stops.size >= 5)
        for (row in stops) {
            val parsed = NikonExposureCompensation.stops(row[1])
            assertEquals(value(row[2]), parsed?.let { "${it.numerator}/${it.denominator}" }, "$row")
            if (parsed != null) assertEquals(row[1], NikonExposureCompensation.label(parsed), "$row")
        }
    }

    @Test
    fun onlyMWithManualIsoGreysIt() {
        val unavailable = rows.filter { it.first() == "unavailable" }
        assertTrue(unavailable.size >= 6)
        for (row in unavailable) {
            val input = row[1].split(",")
            assertEquals(
                reason(row[2]),
                NikonExposureCompensation.unavailability(
                    value(input[0]), value(input[1]), value(input[2])?.let { it == "true" },
                ),
                "$row",
            )
        }
    }
}
