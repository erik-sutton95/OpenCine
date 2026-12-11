package com.opencapture.opencine.nikon

import com.opencapture.opencine.vocabulary.ControlUnavailability
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The Kotlin half of `Fixtures/nikon-exposure-program.tsv` (Swift `NikonExposureProgramVectorTests`):
 * what the exposure program decides on a Nikon body.
 */
class NikonExposureProgramVectorTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "nikon-exposure-program.tsv")
            .readLines()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    private fun value(text: String): String? = text.takeUnless { it == "-" }

    private fun reason(text: String): ControlUnavailability? =
        value(text)?.let { ControlUnavailability.valueOf(it.replace(Regex("([a-z])([A-Z])"), "$1_$2").uppercase()) }

    @Test
    fun aUserBankRunsItsOwnProgram() {
        val effective = rows.filter { it.first() == "effective" }
        assertTrue(effective.size >= 5)
        for (row in effective) {
            assertEquals(value(row[3]), NikonExposureProgram.effective(value(row[1]), value(row[2])), "$row")
        }
    }

    @Test
    fun theVideoModeChipHidesInR3DNE() {
        val readouts = rows.filter { it.first() == "videoReadout" }
        assertTrue(readouts.size >= 4)
        for (row in readouts) {
            assertEquals(row[2] == "true", NikonExposureProgram.showsVideoReadout(value(row[1]).orEmpty()), "$row")
        }
    }

    @Test
    fun r3dNEInAutoLeavesNoISOToSet() {
        val iso = rows.filter { it.first() == "iso" }
        assertTrue(iso.size >= 5)
        for (row in iso) {
            assertEquals(
                reason(row[4]),
                NikonExposureProgram.isoUnavailability(value(row[1]).orEmpty(), value(row[2]), value(row[3])),
                "$row",
            )
        }
    }

    @Test
    fun noBodyChangesItsProgramDuringATake() {
        val mode = rows.filter { it.first() == "mode" }
        assertEquals(2, mode.size)
        for (row in mode) {
            assertEquals(reason(row[2]), NikonExposureProgram.modeUnavailability(row[1] == "true"), "$row")
        }
    }
}
