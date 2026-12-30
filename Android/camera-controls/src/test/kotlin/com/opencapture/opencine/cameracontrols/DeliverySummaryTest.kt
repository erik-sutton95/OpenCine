package com.opencapture.opencine.cameracontrols

import com.opencapture.opencine.appkit.MonitorDeliveryExportConfiguration
import com.opencapture.opencine.appkit.MonitorDeliveryFileFacts
import com.opencapture.opencine.appkit.MonitorDeliverySelectionFacts
import com.opencapture.opencine.vocabulary.MediaClipFormatting
import kotlin.test.Test
import kotlin.test.assertEquals

/** The share options footer's summary line, the twin of Swift's `MonitorOperatorDeliveryScreen.summary`. */
class DeliverySummaryTest {
    private fun selection(vararg sizes: Long?) =
        MonitorDeliverySelectionFacts(sizes.mapIndexed { i, size -> MonitorDeliveryFileFacts("C$i.MP4", size) }, sizes.size, false)

    private val original = MonitorDeliveryExportConfiguration(logTransform = 0, exportFormat = 0, bakeLUT = false)

    @Test fun oneCachedOriginalNamesItsSizeAndTheOriginal() {
        assertEquals("1 clip · ${MediaClipFormatting.byteLabel(8_906)} · As shot",
            deliverySummary(selection(8_906), original, null))
    }

    @Test fun partlyKnownSizesAreALowerBound() {
        assertEquals("2 clips · At least ${MediaClipFormatting.byteLabel(2_000_000)} · As shot",
            deliverySummary(selection(2_000_000, null), original, null))
    }

    /** The camera file's size says nothing about a file with another picture in it. */
    @Test fun aChangedPictureNamesItsLookAndNoSize() {
        assertEquals("1 clip · LUT baked in", deliverySummary(selection(8_906), original.copy(bakeLUT = true), null))
        assertEquals("2 clips · Convert log", deliverySummary(selection(null, null), original.copy(convertLog = true), null))
    }

    @Test fun unknownSizesAndNoExporterSayWhatTheyAre() {
        assertEquals("2 clips · Size unavailable · As shot", deliverySummary(selection(null, null), original, null))
        assertEquals("1 clip · ${MediaClipFormatting.byteLabel(8_906)} · As shot", deliverySummary<Int, Int>(selection(8_906), null, null))
    }

    @Test fun zeroBytesReadsZero() {
        assertEquals("1 clip · 0 B · As shot", deliverySummary(selection(0), original, null))
    }
}
