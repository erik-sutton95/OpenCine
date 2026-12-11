package com.opencapture.monitorui

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class MonitorPhotoPageSwipeTest {
    @Test fun aSidewaysSwipePagesAndAShortOrSteepOneDoesNot() {
        assertEquals(MonitorPhotoPageSwipe.NEXT, MonitorPhotoPageSwipe.classify(-120f, 10f))
        assertEquals(MonitorPhotoPageSwipe.PREVIOUS, MonitorPhotoPageSwipe.classify(120f, -20f))
        assertEquals(MonitorPhotoPageSwipe.NONE, MonitorPhotoPageSwipe.classify(-40f, 0f))
        assertEquals(MonitorPhotoPageSwipe.NONE, MonitorPhotoPageSwipe.classify(-100f, 80f))
        assertEquals(8f, MonitorPlaybackZoom(maximumScale = MonitorPlaybackZoom.STILL_MAX_SCALE).maximumScale)
    }

    @Test fun theNeighbourStopsAtEitherEndAndABurstPagesAsItsGalleryItem() {
        val list = listOf("a", "b", "c")
        assertEquals("b", MonitorPhotoPageSwipe.NEXT.neighbour(list, listOf("a")))
        assertEquals("a", MonitorPhotoPageSwipe.PREVIOUS.neighbour(list, listOf("b")))
        assertNull(MonitorPhotoPageSwipe.NEXT.neighbour(list, listOf("c")))
        assertNull(MonitorPhotoPageSwipe.PREVIOUS.neighbour(list, listOf("a")))
        assertNull(MonitorPhotoPageSwipe.NONE.neighbour(list, listOf("a")))
        assertEquals("c", MonitorPhotoPageSwipe.NEXT.neighbour(list, listOf("b2", "b1", "b")))
        assertNull(MonitorPhotoPageSwipe.NEXT.neighbour(list, listOf("z")))
    }
}
