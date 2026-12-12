package com.opencapture.opencine.media

import java.time.ZoneId
import java.time.ZonedDateTime
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class MonitorMediaTetherSessionTest {
    private val utc = ZoneId.of("UTC")
    private val a = MediaAssetID("a")
    private val b = MediaAssetID("b")
    private val c = MediaAssetID("c")
    private val d = MediaAssetID("d")

    @Test fun captureStampsReadTheCameraClockAndRejectAnythingElse() {
        assertEquals("20261211T143205", MonitorMediaCaptureStamp.normalized("20261211T143205"))
        assertEquals("20261211T143205", MonitorMediaCaptureStamp.normalized("20261211T143205.3"))
        assertEquals("20261211T143205", MonitorMediaCaptureStamp.normalized("20261211T143205+0100"))
        assertNull(MonitorMediaCaptureStamp.normalized(""))
        assertNull(MonitorMediaCaptureStamp.normalized("2026-12-11 14:32"))
        assertNull(MonitorMediaCaptureStamp.normalized("20261211"))
    }

    @Test fun theSessionStartsAFewSecondsBeforeItsClockReadingAndIsNamedByDateAndTime() {
        val started = ZonedDateTime.of(2026, 12, 11, 14, 32, 10, 0, utc).toInstant().toEpochMilli()
        assertEquals(1_796_999_530_000L, started)
        val session = MonitorMediaTetherSession(started, utc)
        assertEquals("20261211T143205", session.capturedSince)
        assertEquals("11 DEC 14:32", session.name)
        assertEquals(listOf("session", "all"), session.scopeChoices.map { it.first })
        assertEquals(listOf("SESSION 11 DEC 14:32", "ALL MEDIA"), session.scopeChoices.map { it.second })
    }

    @Test fun theSessionScopeKeepsOnlyCapturesOnOrAfterTheSessionStart() {
        val policy = StampPolicy(listOf(
            MonitorMediaProjectionFacts(a, captureStamp = "20261211T120000"),
            MonitorMediaProjectionFacts(b, captureStamp = "20261211T143205"),
            MonitorMediaProjectionFacts(c, captureStamp = "20261211T150000"),
            MonitorMediaProjectionFacts(d),
        ))
        assertEquals(listOf(a, b, c, d),
            MonitorMediaProjection.project(listOf(a, b, c, d), MonitorMediaProjectionRequest(), policy).gridIDs)
        // A capture with no readable date cannot be shown to belong to the session.
        assertEquals(listOf(b, c), MonitorMediaProjection.project(listOf(a, b, c, d),
            MonitorMediaProjectionRequest(capturedSince = "20261211T143205"), policy).gridIDs)
    }

    @Test fun followLatestOpensTheNewestArrivalAndNeverTheCardItAlreadyListed() {
        val follow = MonitorMediaFollowLatest()
        val policy = StampPolicy(listOf(
            MonitorMediaProjectionFacts(a, captureStamp = "20261211T120000"),
            MonitorMediaProjectionFacts(b, captureStamp = "20261211T120100"),
            MonitorMediaProjectionFacts(c, captureStamp = "20261211T120200"),
        ))
        val first = MonitorMediaProjection.project(listOf(a), MonitorMediaProjectionRequest(), policy)
        // Off: listings are still learned, so turning it on later never reopens old captures.
        assertNull(follow.observe(listOf(MonitorMediaFollowLatest.Entry(a, "20261211T120000")), first))
        follow.isOn = true
        val second = MonitorMediaProjection.project(listOf(a, b, c), MonitorMediaProjectionRequest(), policy)
        val listing = listOf(
            MonitorMediaFollowLatest.Entry(a, "20261211T120000"),
            MonitorMediaFollowLatest.Entry(b, "20261211T120100"),
            MonitorMediaFollowLatest.Entry(c, "20261211T120200"),
        )
        assertEquals(c, follow.observe(listing, second))
        // The same listing again holds no arrival.
        assertNull(follow.observe(listing, second))
    }

    @Test fun followLatestSkipsArrivalsTheFiltersHideAndOpensABurstThroughItsCover() {
        val follow = MonitorMediaFollowLatest(isOn = true)
        val empty = MonitorMediaProjection.project(emptyList(), MonitorMediaProjectionRequest(), StampPolicy(emptyList()))
        assertNull(follow.observe(emptyList(), empty))
        // c is the newest arrival but the request filters it out; b is a burst frame shown through
        // its cover a.
        val policy = StampPolicy(listOf(
            MonitorMediaProjectionFacts(a, format = "JPEG", captureStamp = "20261211T120000"),
            MonitorMediaProjectionFacts(b, format = "JPEG", captureStamp = "20261211T120001"),
            MonitorMediaProjectionFacts(c, format = "MOV", captureStamp = "20261211T120200"),
        ), listOf(MonitorMediaProjectionGroup(a, listOf(a, b))))
        val result = MonitorMediaProjection.project(listOf(a, b, c),
            MonitorMediaProjectionRequest(formats = setOf("JPEG")), policy)
        assertEquals(listOf(a), result.gridIDs)
        assertEquals(a, follow.observe(listOf(
            MonitorMediaFollowLatest.Entry(a, "20261211T120000"),
            MonitorMediaFollowLatest.Entry(b, "20261211T120001"),
            MonitorMediaFollowLatest.Entry(c, "20261211T120200"),
        ), result))
    }

    private class StampPolicy(
        val rows: List<MonitorMediaProjectionFacts>,
        val groupList: List<MonitorMediaProjectionGroup> = emptyList(),
    ) : MonitorMediaProjectionPolicy {
        override val groupStage = MonitorMediaProjectionGroupStage.BEFORE_SORT
        override fun prepareCategory(ids: List<MediaAssetID>, category: MonitorMediaProjectionCategory) =
            MonitorMediaProjectionCategoryFacts(rows.filter { it.id in ids })
        override fun compare(lhs: MediaAssetID, rhs: MediaAssetID, sort: MonitorMediaProjectionSort): Int = 0
        override fun groups(ids: List<MediaAssetID>): List<MonitorMediaProjectionGroup> = groupList
    }
}
