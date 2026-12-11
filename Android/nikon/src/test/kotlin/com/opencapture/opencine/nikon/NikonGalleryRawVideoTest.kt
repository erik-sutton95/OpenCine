package com.opencapture.opencine.nikon

import com.opencapture.opencine.media.MediaAssetID
import com.opencapture.opencine.media.MonitorMediaProjection
import com.opencapture.opencine.media.MonitorMediaProjectionCategory
import com.opencapture.opencine.media.MonitorMediaProjectionRequest
import java.time.LocalDate
import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * #440: unpaired RAW video masters (R3D and N-RAW, both the master kind) list in All and Videos as
 * cards that cannot play. Masters behind a proxy never reach the projection on Android: the Nikon
 * browse drops them.
 */
class NikonGalleryRawVideoTest {
    private fun item(name: String, kind: NikonMediaContentKind) = NikonGallerySourceItem(MediaAssetID(name), name, "bucket",
        NikonMediaClipRecord(handle = name.hashCode().toLong(), storageId = 1, sizeBytes = 4, captureDate = "20261201T100000",
            pixelWidth = 6_048, pixelHeight = 3_402, filename = name, contentKind = kind, stillPhoto = null), false)

    private val items = listOf(
        item("A001.MOV", NikonMediaContentKind.PLAYABLE_PROXY),
        item("A002.NEV", NikonMediaContentKind.R3D_MASTER),
        item("A003.R3D", NikonMediaContentKind.R3D_MASTER),
    )

    private fun shown(category: MonitorMediaProjectionCategory): List<String> {
        val policy = NikonAndroidGalleryProjectionPolicy(items, LocalDate.of(2026, 12, 11))
        return MonitorMediaProjection.project(items.map { it.id }, MonitorMediaProjectionRequest(category = category), policy)
            .displayIDs.map { it.rawValue }.sorted()
    }

    @Test fun unpairedMastersListInAllAndVideos() {
        for (category in listOf(MonitorMediaProjectionCategory.ALL, MonitorMediaProjectionCategory.VIDEOS)) {
            assertEquals(listOf("A001.MOV", "A002.NEV", "A003.R3D"), shown(category))
        }
        assertEquals(emptyList(), shown(MonitorMediaProjectionCategory.PHOTOS))
    }
}
