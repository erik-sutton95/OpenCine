package com.opencapture.opencine.media

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class MonitorStillReviewTest {
    @Test fun shootingDataListsOnlyWhatTheFileRecords() {
        val exif = MonitorStillExif(
            camera = MonitorStillExif.cameraName("NIKON CORPORATION", "NIKON Z 8"),
            lens = "NIKKOR Z 24-120mm f/4 S", iso = 400, exposureSeconds = 1.0 / 250, aperture = 5.6,
            exposureBias = -0.66, focalLength = 50.0)
        assertEquals(listOf("Camera", "Lens", "ISO", "Shutter", "Aperture", "Bias", "Focal length"), exif.rows.map { it.title })
        assertEquals(listOf("NIKON Z 8", "NIKKOR Z 24-120mm f/4 S", "400", "1/250 s", "f/5.6", "-0.7 EV", "50 mm"),
            exif.rows.map { it.value })
        assertEquals(listOf("Aperture"), MonitorStillExif(camera = "  ", iso = 0, aperture = 2.0).rows.map { it.title })
        assertTrue(MonitorStillExif().isEmpty)
    }

    @Test fun labelsReadTheWayACameraShowsThem() {
        assertEquals("1/8000 s", MonitorStillExif.shutterLabel(1.0 / 8000))
        assertEquals("0.5 s", MonitorStillExif.shutterLabel(0.5))
        assertEquals("30 s", MonitorStillExif.shutterLabel(30.0))
        assertEquals("f/11", MonitorStillExif.apertureLabel(11.0))
        assertEquals("+0.3 EV", MonitorStillExif.biasLabel(0.333))
        assertEquals("0 EV", MonitorStillExif.biasLabel(0.02))
        assertEquals("24.5 mm", MonitorStillExif.focalLengthLabel(24.5))
        assertEquals("Canon EOS R5", MonitorStillExif.cameraName("Canon", "EOS R5"))
        assertEquals("Z f", MonitorStillExif.cameraName(null, "Z f"))
    }

    @Test fun codecAndBitRateLabels() {
        assertEquals("H.265 10-bit", MonitorVideoCodec.label("hvc1", 10))
        assertEquals("H.264", MonitorVideoCodec.label("avc1", 8))
        assertEquals("ProRes 422 HQ", MonitorVideoCodec.label("apch", 10))
        assertNull(MonitorVideoCodec.label("xxxx"))
        assertEquals("H.265 10-bit", MonitorVideoCodec.trackLabel("video/hevc", "hvc1.2.4.L153.B0"))
        assertEquals("H.265", MonitorVideoCodec.trackLabel("video/hevc", "hvc1.1.6.L120.90"))
        assertEquals("H.264 10-bit", MonitorVideoCodec.trackLabel("video/avc", "avc1.6E0033"))
        assertEquals("H.264", MonitorVideoCodec.trackLabel("video/avc", "avc1.640033"))
        assertEquals("H.265 10-bit", MonitorVideoCodec.trackLabel("video/hevc", null, lumaBitDepth = 10))
        assertEquals("AV1 10-bit", MonitorVideoCodec.trackLabel("video/av01", "av01.0.08M.10"))
        assertNull(MonitorVideoCodec.trackLabel("video/x-unknown", null))
        assertEquals("150 Mbps", MonitorVideoCodec.bitRateLabel(1_200_000_000, 64.0))
        assertEquals("9.6 Mbps", MonitorVideoCodec.bitRateLabel(12_000_000, 10.0))
        assertEquals("800 kbps", MonitorVideoCodec.bitRateLabel(100_000, 1.0))
        assertNull(MonitorVideoCodec.bitRateLabel(100, 0.0))
    }
}
