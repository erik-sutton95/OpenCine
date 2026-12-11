package com.opencapture.opencine.media

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse

class MonitorTimelapseTest {
    @Test fun settingsDefaultAndStayInRange() {
        val defaults = MonitorTimelapseSettings()
        assertFalse(defaults.createAfterCapture)
        assertEquals(listOf(24, 1920, 20), listOf(defaults.frameRate, defaults.longEdge, defaults.bitrateMbps))
        assertEquals(MonitorTimelapseGeometry.Size(1920, 1080), defaults.outputSize)
        val clamped = MonitorTimelapseSettings(frameRate = 500, longEdge = 2000, bitrateMbps = 0)
        assertEquals(listOf(120, 1920, 1), listOf(clamped.frameRate, clamped.longEdge, clamped.bitrateMbps))
        val copied = clamped.copy(frameRate = 0, longEdge = 4000, bitrateMbps = 900)
        assertEquals(listOf(1, 3840, 200), listOf(copied.frameRate, copied.longEdge, copied.bitrateMbps))
        assertEquals(200_000_000, copied.bitsPerSecond)
    }

    @Test fun outputSizesAreEvenForEveryEdgeAndAspect() {
        assertEquals(MonitorTimelapseGeometry.Size(720, 406), MonitorTimelapseGeometry.outputSize(720, MonitorTimelapseAspect.LANDSCAPE))
        assertEquals(MonitorTimelapseGeometry.Size(3840, 2160), MonitorTimelapseGeometry.outputSize(3840, MonitorTimelapseAspect.LANDSCAPE))
        assertEquals(MonitorTimelapseGeometry.Size(608, 1080), MonitorTimelapseGeometry.outputSize(1080, MonitorTimelapseAspect.PORTRAIT))
        assertEquals(MonitorTimelapseGeometry.Size(1920, 1920), MonitorTimelapseGeometry.outputSize(1920, MonitorTimelapseAspect.SQUARE))
    }

    @Test fun fitShowsTheWholeImageAndFillCoversTheFrame() {
        val source = MonitorTimelapseGeometry.Size(6000, 4000)
        val output = MonitorTimelapseGeometry.Size(1920, 1080)
        assertEquals(MonitorTimelapseGeometry.Rect(150.0, 0.0, 1620.0, 1080.0),
            MonitorTimelapseGeometry.placement(source, output, MonitorTimelapseFraming.FIT))
        assertEquals(MonitorTimelapseGeometry.Rect(0.0, -100.0, 1920.0, 1280.0),
            MonitorTimelapseGeometry.placement(source, output, MonitorTimelapseFraming.FILL))
        assertEquals(2.0, MonitorTimelapseGeometry.duration(48, 24))
        assertEquals(41_666L, MonitorTimelapseGeometry.presentationMicros(1, 24))
    }

    @Test fun eachSourceTriesItsOwnFileFirstThenTheOthers() {
        val preview = File("p.jpg"); val jpeg = File("j.jpg"); val raw = File("r.nef")
        val frame = MonitorTimelapseFrame(preview, jpeg, raw)
        assertEquals(listOf(preview, jpeg, raw), MonitorTimelapseSource.QUICK_STITCH.candidates(frame))
        assertEquals(listOf(jpeg, raw, preview), MonitorTimelapseSource.ORIGINAL_JPEG.candidates(frame))
        assertEquals(listOf(raw, jpeg, preview), MonitorTimelapseSource.RAW_ORIGINALS.candidates(frame))
        assertEquals(listOf(preview), MonitorTimelapseSource.RAW_ORIGINALS.candidates(MonitorTimelapseFrame(preview = preview)))
    }
}
