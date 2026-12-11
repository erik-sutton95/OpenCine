package com.opencapture.opencine.nikon

import com.opencapture.opencine.media.MediaAssetID
import com.opencapture.opencine.media.MonitorMediaProjection
import com.opencapture.opencine.media.MonitorMediaProjectionRequest
import com.opencapture.opencine.media.MonitorMediaProjectionSort
import java.time.LocalDate
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** #461: the Nikon gallery offers one DATE choice per capture day and an upright SHAPE. */
class NikonGalleryReviewFiltersTest {
    private fun item(name: String, date: String, width: Int = 6_048, height: Int = 4_032,
        rating: Int? = null, orientation: Int? = null) = NikonGallerySourceItem(MediaAssetID(name), name, "bucket",
        NikonMediaClipRecord(handle = name.hashCode().toLong(), storageId = 1, sizeBytes = 4, captureDate = date,
            pixelWidth = width, pixelHeight = height, filename = "$name.MOV",
            contentKind = NikonMediaContentKind.PLAYABLE_PROXY, stillPhoto = null), false,
        rating = rating, exifOrientation = orientation)

    private val oldest = MonitorMediaProjectionRequest(sort = MonitorMediaProjectionSort.OLDEST)
    private val today = LocalDate.of(2026, 12, 11)

    @Test fun eachCaptureDayIsADateChoiceNewestFirst() {
        val items = listOf(item("tuesday", "20261209T090000"), item("first", "20261211T143206"),
            item("later", "20261211T150000"), item("undated", ""))
        val policy = NikonAndroidGalleryProjectionPolicy(items, today)
        val all = MonitorMediaProjection.project(items.map { it.id }, oldest, policy)
        assertEquals(listOf("20261211", "20261209"), all.offered.dateWindows)
        val day = MonitorMediaProjection.project(items.map { it.id }, oldest.copy(dateWindow = "20261211"), policy)
        assertEquals(listOf("first", "later"), day.gridIDs.map { it.rawValue })
    }

    @Test fun aSingleDayCardOffersNoDateChoice() {
        val items = listOf(item("first", "20261211T090000"), item("second", "20261211T143206"))
        val all = MonitorMediaProjection.project(items.map { it.id }, oldest,
            NikonAndroidGalleryProjectionPolicy(items, today))
        assertTrue(all.offered.dateWindows.isEmpty())
    }

    @Test fun shapeReadsTheLearnedOrientationAndRatingKeepsRatedShots() {
        val items = listOf(item("rated", "20261211T090000", rating = 4),
            item("portrait", "20261211T090001", orientation = 8),
            item("unsized", "20261211T090002", width = 0, height = 0))
        val policy = NikonAndroidGalleryProjectionPolicy(items, today)
        val all = MonitorMediaProjection.project(items.map { it.id }, oldest, policy)
        assertEquals(listOf("WIDE", "TALL", "UNKNOWN"), all.offered.shapes)
        assertEquals(listOf(1, 2, 3, 4), all.offered.ratings)
        assertEquals(listOf("portrait"), MonitorMediaProjection.project(items.map { it.id },
            oldest.copy(shapes = setOf("TALL")), policy).gridIDs.map { it.rawValue })
        assertEquals(listOf("rated"), MonitorMediaProjection.project(items.map { it.id },
            oldest.copy(minimumRating = 3), policy).gridIDs.map { it.rawValue })
    }
}
