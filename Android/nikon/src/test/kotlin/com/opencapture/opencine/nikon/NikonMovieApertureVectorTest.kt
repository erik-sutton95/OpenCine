package com.opencapture.opencine.nikon

import com.opencapture.opencine.core.Availability
import com.opencapture.opencine.core.SettingKey
import com.opencapture.opencine.core.UnavailableReason
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The Kotlin half of `Fixtures/nikon-movie-aperture.tsv` (Swift: `NikonMovieApertureVectorTests`). */
class NikonMovieApertureVectorTest {
    private val rows: List<List<String>> =
        File(System.getProperty("opencine.fixtures"), "nikon-movie-aperture.tsv")
            .takeIf { it.isFile }
            ?.readLines()
            .orEmpty()
            .filter { it.isNotBlank() && !it.startsWith("#") }
            .map { it.split("\t") }

    @Test
    fun cameraOwnsTheMovieApertureOutsideAAndM() {
        assertTrue(rows.size > 8)
        for (row in rows) {
            val mode = row[0].takeIf { it != "-" }
            val bank = row[1].takeIf { it != "-" }
            assertEquals(row[2] == "true", NikonMovieAperture.isCameraOwned(mode, bank), "$row")
        }
    }

    /** Twin of Swift `movieApertureDescriptorIsUnavailableWhereTheCameraOwnsIt`. */
    @Test
    fun movieApertureDescriptorIsUnavailableWhereTheCameraOwnsIt() {
        val wire = listOf("result\taccepted", "captureSelector\tvideo", "iris\tf/4",
            "options.advertisedIris\tf/2.8\u001Ff/4").joinToString("\n")
        val base = CameraPropertySnapshotWire.decode(wire).snapshot
        fun availability(mode: String?) = NikonExposureSettings.descriptors(base.copy(exposureMode = mode))
            .single { it.key == SettingKey.APERTURE }.availability
        assertEquals(Availability.Unavailable(UnavailableReason.Mode), availability("P"))
        assertEquals(Availability.Available, availability("M"))
        assertEquals(Availability.Available, availability(null))
    }
}
