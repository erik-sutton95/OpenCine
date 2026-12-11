package com.opencapture.opencine.nikon

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * The Kotlin half of `Fixtures/nikon-control-refusals.tsv`: which controls each body keeps on its
 * dial in PC camera mode, and the Remote Mode text. Swift reads the same file
 * (`NikonControlRefusalVectorTests`), keyed on property codes.
 */
class NikonControlRefusalVectorTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "nikon-control-refusals.tsv")
            .readLines()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    @Test
    fun eachBodyKeepsItsDocumentedControlsOnTheDial() {
        val controls = rows.filter { it.first() == "control" }
        assertTrue(controls.size > 20)
        for (row in controls) {
            val name = row[1].takeUnless { it == "-" }
            assertEquals(
                row[3] == "true",
                NikonPcCameraMode.isDialOwned(CameraControl.valueOf(row[2]), name),
                "$row",
            )
        }
    }

    @Test
    fun remoteModeTextIsShared() {
        val text = rows.filter { it.first() == "remote" }.associate { it[1] to it[2] }
        assertEquals(text["offer"], NikonRemoteModeText.OFFER)
        assertEquals(text["action"], NikonRemoteModeText.ACTION)
        assertEquals(text["held"], NikonRemoteModeText.HELD)
        assertEquals(text["refused"], NikonRemoteModeText.REFUSED)
    }
}
