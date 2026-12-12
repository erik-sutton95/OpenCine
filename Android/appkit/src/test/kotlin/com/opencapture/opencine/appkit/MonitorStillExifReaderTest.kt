package com.opencapture.opencine.appkit

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class MonitorStillExifReaderTest {
    @Test fun readsTheAttributeStringsExifInterfaceGives() {
        val attributes = mapOf("Make" to "NIKON CORPORATION", "Model" to "NIKON Z 6_3",
            "LensModel" to "NIKKOR Z 35mm f/1.8 S", "PhotographicSensitivity" to "800",
            "ExposureTime" to "1/250", "FNumber" to "28/10", "ExposureBiasValue" to "-2/3", "FocalLength" to "350/10")
        val exif = MonitorStillExifReader.attributes { attributes[it] }!!
        assertEquals(listOf("NIKON Z 6_3", "NIKKOR Z 35mm f/1.8 S", "800", "1/250 s", "f/2.8", "-0.7 EV", "35 mm"),
            exif.rows.map { it.value })
        assertNull(MonitorStillExifReader.attributes { null })
    }

    @Test fun rationalsParseAndAZeroDenominatorIsNoNumber() {
        assertEquals(0.004, MonitorStillExifReader.rational("1/250"))
        assertEquals(2.8, MonitorStillExifReader.rational("2.8"))
        assertNull(MonitorStillExifReader.rational("1/0"))
        assertNull(MonitorStillExifReader.rational("abc"))
    }

    @Test fun aFullPageKeepsA24MegapixelFrameWholeAndHalvesA45MegapixelOne() {
        assertEquals(1, MonitorBitmapDecoder.pixelSampleSize(6_048, 4_032, MonitorBitmapDecoder.FULL_PAGE_PIXELS))
        assertEquals(2, MonitorBitmapDecoder.pixelSampleSize(8_256, 5_504, MonitorBitmapDecoder.FULL_PAGE_PIXELS))
        assertEquals(1, MonitorBitmapDecoder.pixelSampleSize(0, 10, MonitorBitmapDecoder.FULL_PAGE_PIXELS))
    }
}
