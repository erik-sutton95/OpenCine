package com.opencapture.opencine.media

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** #461: SHAPE and RATING filters, and one DATE choice per capture day. */
class MonitorMediaReviewFiltersTest {
    private val a = MediaAssetID("a")
    private val b = MediaAssetID("b")
    private val c = MediaAssetID("c")
    private val d = MediaAssetID("d")

    @Test fun shapesReadTheUprightFrame() {
        assertEquals(MonitorMediaShape.WIDE, MonitorMediaShape.classify(6048, 4032))
        assertEquals(MonitorMediaShape.TALL, MonitorMediaShape.classify(6048, 4032, exifOrientation = 6))
        assertEquals(MonitorMediaShape.TALL, MonitorMediaShape.classify(2160, 3840))
        assertEquals(MonitorMediaShape.SQUARE, MonitorMediaShape.classify(4032, 4032))
        assertEquals(MonitorMediaShape.SQUARE, MonitorMediaShape.classify(4040, 4000))
        assertEquals(MonitorMediaShape.UNKNOWN, MonitorMediaShape.classify(null, 4000))
        assertEquals(MonitorMediaShape.UNKNOWN, MonitorMediaShape.classify(0, 0))
    }

    @Test fun captureDaysAreTheCameraDateWithAShortLabel() {
        assertEquals("20261211", MonitorMediaCaptureStamp.day("20261211T143210"))
        assertEquals("20261211", MonitorMediaCaptureStamp.day("20261211"))
        assertNull(MonitorMediaCaptureStamp.day("20261311T143210"))
        assertNull(MonitorMediaCaptureStamp.day("2026121"))
        assertNull(MonitorMediaCaptureStamp.day(""))
        assertEquals("11 DEC", MonitorMediaCaptureStamp.dayLabel("20261211", currentYear = 2026))
        assertEquals("2 JAN 2025", MonitorMediaCaptureStamp.dayLabel("20250102", currentYear = 2026))
        assertEquals("3+", MonitorMediaRatingThreshold.label(3))
    }

    @Test fun shapeAndRatingChoicesAreOfferedOnlyWhenTheySplitTheListing() {
        val policy = FactsPolicy(listing())
        val all = MonitorMediaProjection.project(listOf(a, b, c, d), MonitorMediaProjectionRequest(), policy)
        assertEquals(listOf("WIDE", "TALL", "UNKNOWN"), all.offered.shapes)
        assertEquals(listOf(1, 2, 3, 4, 5), all.offered.ratings)
        val same = MonitorMediaProjection.project(listOf(a, b), MonitorMediaProjectionRequest(), FactsPolicy(listOf(
            MonitorMediaProjectionFacts(a, rating = 2, shape = "WIDE"), MonitorMediaProjectionFacts(b, rating = 2, shape = "WIDE"))))
        assertTrue(same.offered.shapes.isEmpty())
        assertTrue(same.offered.ratings.isEmpty())
    }

    @Test fun shapeAndMinimumRatingFilterTheGrid() {
        val policy = FactsPolicy(listing())
        fun grid(request: MonitorMediaProjectionRequest) =
            MonitorMediaProjection.project(listOf(a, b, c, d), request, policy).gridIDs
        assertEquals(listOf(a, c), grid(MonitorMediaProjectionRequest(shapes = setOf("WIDE"))))
        assertEquals(listOf(b, d), grid(MonitorMediaProjectionRequest(shapes = setOf("TALL", "UNKNOWN"))))
        assertEquals(listOf(a, b), grid(MonitorMediaProjectionRequest(minimumRating = 3)))
        assertEquals(listOf(a), grid(MonitorMediaProjectionRequest(minimumRating = 4)))
        assertEquals(listOf(a), grid(MonitorMediaProjectionRequest(shapes = setOf("WIDE"), minimumRating = 1)))
        // Choices come from the category, so a narrowed grid keeps offering the way back.
        assertEquals(listOf(1, 2, 3, 4, 5), MonitorMediaProjection.project(listOf(a, b, c, d),
            MonitorMediaProjectionRequest(minimumRating = 4), policy).offered.ratings)
    }

    private fun listing() = listOf(
        MonitorMediaProjectionFacts(a, rating = 5, shape = "WIDE"),
        MonitorMediaProjectionFacts(b, rating = 3, shape = "TALL"),
        MonitorMediaProjectionFacts(c, rating = null, shape = "WIDE"),
        MonitorMediaProjectionFacts(d, rating = 0, shape = "UNKNOWN"),
    )

    private class FactsPolicy(val rows: List<MonitorMediaProjectionFacts>) : MonitorMediaProjectionPolicy {
        override val groupStage = MonitorMediaProjectionGroupStage.BEFORE_SORT
        override fun prepareCategory(ids: List<MediaAssetID>, category: MonitorMediaProjectionCategory) =
            MonitorMediaProjectionCategoryFacts(rows.filter { it.id in ids })
        override fun compare(lhs: MediaAssetID, rhs: MediaAssetID, sort: MonitorMediaProjectionSort): Int = 0
        override fun groups(ids: List<MediaAssetID>): List<MonitorMediaProjectionGroup> = emptyList()
    }
}
