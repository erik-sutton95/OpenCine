package com.opencapture.opencine.media

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.time.Duration.Companion.seconds

/** Mirrors Swift `MediaLinkSpeedTests` (#464); named apart from the `MediaLinkSpeedTest` object. */
class MediaLinkSpeedTests {
    @Test fun linkClassSplitsUsbAndWiFiAtTheSharedFloors() {
        assertEquals(MediaLinkClass.USB3, MediaLinkClass.classify(45_000_000L, overUsb = true))
        assertEquals(MediaLinkClass.USB2, MediaLinkClass.classify(44_999_999L, overUsb = true))
        assertEquals(MediaLinkClass.FAST_WIFI, MediaLinkClass.classify(8_000_000L, overUsb = false))
        assertEquals(MediaLinkClass.TYPICAL_WIFI, MediaLinkClass.classify(7_999_999L, overUsb = false))
        assertEquals(MediaLinkClass.TYPICAL_WIFI, MediaLinkClass.classify(3_000_000L, overUsb = false))
        assertEquals(MediaLinkClass.CONSTRAINED_WIFI, MediaLinkClass.classify(2_999_999L, overUsb = false))
        assertEquals(MediaLinkClass.FAST_WIFI, MediaLinkClass.classify(200_000_000L, overUsb = false))
        assertEquals(listOf("USB 3", "USB 2", "Fast Wi-Fi", "Typical Wi-Fi", "Constrained Wi-Fi"),
            MediaLinkClass.entries.map { it.label })
    }

    @Test fun readSpeedLogKeepsTheLatestReadAndTheSessionPeak() {
        val log = MediaReadSpeedLog()
        assertNull(log.readout)
        assertEquals(42_000_000L, log.record(84_000_000L, 2.0, overUsb = true))
        assertEquals("42 MB/s · USB 2", log.readout)
        log.record(122_000_000L, 2.0, overUsb = true)
        log.record(40_000_000L, 1.0, overUsb = true)
        assertEquals(40_000_000L, log.latest)
        assertEquals(61_000_000L, log.peak)
        assertEquals(MediaLinkClass.USB2, log.linkClass)
        assertEquals("40 MB/s · USB 2 · peak 61 MB/s", log.readout)
    }

    @Test fun readSpeedLogIgnoresReadsTooSmallOrShortToMeasureTheLink() {
        val log = MediaReadSpeedLog()
        assertNull(log.record(3_999_999L, 1.0, overUsb = false))
        assertNull(log.record(8_000_000L, 0.2, overUsb = false))
        assertNull(log.record(8_000_000L, Double.NaN, overUsb = false))
        assertNull(log.readout)
        assertEquals(16_000_000L, log.record(4_000_000L, 0.25, overUsb = false))
        assertEquals("16 MB/s · Fast Wi-Fi", log.readout)
    }

    @Test fun readSpeedLogStartsOverOnAnotherTransportOrAReset() {
        val log = MediaReadSpeedLog()
        log.record(300_000_000L, 1.0, overUsb = true)
        log.record(10_000_000L, 2.0, overUsb = false)
        assertEquals(5_000_000L, log.peak)
        assertEquals("5.0 MB/s · Typical Wi-Fi", log.readout)
        log.reset()
        assertNull(log.latest); assertNull(log.peak); assertNull(log.readout)
    }

    @Test fun speedTestReadsALargeEnoughObjectWithinItsBudget() {
        assertEquals(64_000_000L, MediaLinkSpeedTest.sampleBytes(overUsb = true))
        assertEquals(16_000_000L, MediaLinkSpeedTest.sampleBytes(overUsb = false))
        assertEquals(6.seconds, MediaLinkSpeedTest.TIME_LIMIT)
        assertEquals(1, MediaLinkSpeedTest.sourceIndex(listOf(1_000L, 90_000_000L, 20_000_000L)))
        assertNull(MediaLinkSpeedTest.sourceIndex(listOf(3_999_999L, 12L)))
        assertNull(MediaLinkSpeedTest.sourceIndex(emptyList()))
        assertEquals(20_000_000L, MediaLinkSpeedTest.readLength(20_000_000L, overUsb = true))
        assertEquals(16_000_000L, MediaLinkSpeedTest.readLength(20_000_000L, overUsb = false))
    }

    @Test fun speedTestStatusCopyIsShared() {
        assertEquals("Open Media to list the card, then test.", MediaLinkSpeedTest.NEEDS_LISTING)
        kotlin.test.assertTrue(MediaLinkSpeedTest.READ_FAILED.startsWith("The test read failed."))
    }
}
