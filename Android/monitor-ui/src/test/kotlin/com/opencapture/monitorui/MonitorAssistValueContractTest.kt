package com.opencapture.monitorui

import kotlin.test.Test
import kotlin.test.assertEquals

class MonitorAssistValueContractTest {
    @Test fun existingPreferenceIdentifiersDecodeOutsideNativeUI() {
        assertEquals(MonitorParadeMode.YRGB, MonitorParadeMode.fromPersisted("YRGB"))
        assertEquals(MonitorGuideFamily.SOCIAL, MonitorGuideFamily.fromPersisted("Social"))
        assertEquals(MonitorGuideAspect.CINEMA, MonitorGuideAspect.fromPersisted("2.39:1"))
        assertEquals("Horizontal", MonitorAudioOrientation.HORIZONTAL.label)
        assertEquals(listOf("9:16", "4:5", "1:1", "2:3", "16:9", "1.91:1"),
            MonitorGuideAspect.ratios(MonitorGuideFamily.SOCIAL).map { it.label })
        assertEquals(2.39f, MonitorGuideAspect.CINEMA.ratio)
    }

    @Test fun storedCenterSchemaRoundTripsWithoutNativeCoordinates() {
        val landscape = MonitorScopeRect(0f, 0f, 800f, 400f)
        val value = MonitorScopeStoredCenter(MonitorScopePoint(200f, 300f), landscape)
        assertEquals(.25, value.xFraction)
        assertEquals(.75, value.yFraction)
        assertEquals(MonitorScopePoint(200f, 300f), value.center(landscape))
        assertEquals(MonitorScopePoint(100f, 600f), value.center(MonitorScopeRect(0f, 0f, 400f, 800f)))
    }

    @Test fun audioReadoutKeepsTheExistingFiniteAndAbsentDisplayPolicy() {
        assertEquals(0f, MonitorAudioReadout.fraction(Double.NaN))
        assertEquals(0f, MonitorAudioReadout.fraction(-120.0))
        assertEquals(1f, MonitorAudioReadout.fraction(12.0))
        assertEquals("\u2014", MonitorAudioReadout.label(Double.POSITIVE_INFINITY))
        assertEquals("−∞", MonitorAudioReadout.label(-60.0))
        assertEquals("−12", MonitorAudioReadout.label(-12.0))
    }

    /** #469. Swift mirror: MonitorScopeOptionsDecodingTests `testScopeOpacityChoicesAndPersistedValues`. */
    @Test fun scopeOpacityChoicesAndPersistedValues() {
        assertEquals(listOf(100, 75, 50, 35), MonitorScopeOpacity.entries.map { it.percent })
        assertEquals(listOf(1f, 0.75f, 0.5f, 0.35f), MonitorScopeOpacity.entries.map { it.fraction })
        assertEquals(listOf("100%", "75%", "50%", "35%"), MonitorScopeOpacity.entries.map { it.label })
        assertEquals(MonitorScopeOpacity.PERCENT_100, MonitorScopeOpacity.DEFAULT)
        assertEquals(MonitorScopeOpacity.PERCENT_100, MonitorScopeOpacity.fromPersisted(null))
        assertEquals(MonitorScopeOpacity.PERCENT_100, MonitorScopeOpacity.fromPersisted(42))
        assertEquals(MonitorScopeOpacity.PERCENT_35, MonitorScopeOpacity.fromPersisted(35))
    }

    /** #469. Swift mirror: MonitorScopeCalibrationBandTests. */
    @Test fun histogramCalibrationBandsFollowTheWaveformGuides() {
        assertEquals(5.0, MonitorScopeGuides.SAFE_BORDER_IRE)
        val bands = MonitorScopeGuides().calibrationBands(40.9)
        assertEquals(listOf(MonitorScopeCalibrationBand.Kind.CRUSH, MonitorScopeCalibrationBand.Kind.CLIP,
            MonitorScopeCalibrationBand.Kind.MIDDLE), bands.map { it.kind })
        assertEquals(0.0 to 5.0, bands[0].lowerIre to bands[0].upperIre)
        assertEquals(95.0 to 100.0, bands[1].lowerIre to bands[1].upperIre)
        assertEquals(39.4, bands[2].lowerIre, 1e-9)
        assertEquals(42.4, bands[2].upperIre, 1e-9)

        assertEquals(listOf(MonitorScopeCalibrationBand.Kind.CRUSH, MonitorScopeCalibrationBand.Kind.MIDDLE),
            MonitorScopeGuides(clip = false).calibrationBands(30.5).map { it.kind })
        assertEquals(listOf(MonitorScopeCalibrationBand.Kind.MIDDLE),
            MonitorScopeGuides(clip = false, crush = false).calibrationBands(30.5).map { it.kind })
        assertEquals(emptyList(), MonitorScopeGuides(false, false, false).calibrationBands(30.5))

        val low = MonitorScopeGuides().calibrationBands(0.5).last()
        assertEquals(0.0 to 2.0, low.lowerIre to low.upperIre)
        val high = MonitorScopeGuides().calibrationBands(99.5).last()
        assertEquals(98.0 to 100.0, high.lowerIre to high.upperIre)
    }
}
