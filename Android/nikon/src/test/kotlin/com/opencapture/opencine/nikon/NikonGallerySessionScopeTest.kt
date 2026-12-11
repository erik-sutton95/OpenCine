package com.opencapture.opencine.nikon

import com.opencapture.opencine.media.MediaAssetID
import com.opencapture.opencine.media.MonitorMediaProjection
import com.opencapture.opencine.media.MonitorMediaProjectionRequest
import com.opencapture.opencine.media.MonitorMediaProjectionSort
import java.time.LocalDate
import kotlin.test.Test
import kotlin.test.assertEquals

/** #439: the tethered review session scope reads each listed object's card capture date. */
class NikonGallerySessionScopeTest {
    private fun item(name: String, date: String) = NikonGallerySourceItem(MediaAssetID(name), name, "bucket",
        NikonMediaClipRecord(handle = name.hashCode().toLong(), storageId = 1, sizeBytes = 4, captureDate = date,
            pixelWidth = 1_920, pixelHeight = 1_080, filename = "$name.MOV",
            contentKind = NikonMediaContentKind.PLAYABLE_PROXY, stillPhoto = null), false)

    @Test fun theSessionScopeKeepsCapturesFromTheSessionStartOnward() {
        val items = listOf(item("morning", "20261211T090000"), item("first", "20261211T143206"),
            item("later", "20261211T150000.5"), item("undated", ""))
        val policy = NikonAndroidGalleryProjectionPolicy(items, LocalDate.of(2026, 12, 11))
        val session = MonitorMediaProjection.project(items.map { it.id },
            MonitorMediaProjectionRequest(sort = MonitorMediaProjectionSort.OLDEST, capturedSince = "20261211T143205"), policy)
        assertEquals(listOf("first", "later"), session.gridIDs.map { it.rawValue })
        val all = MonitorMediaProjection.project(items.map { it.id },
            MonitorMediaProjectionRequest(sort = MonitorMediaProjectionSort.OLDEST), policy)
        assertEquals(4, all.gridIDs.size)
    }
}
