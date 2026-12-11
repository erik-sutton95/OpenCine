package com.opencapture.opencine.nikon

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class NikonPowerZoomTest {
    @Test fun speedsAreTheBodyMenuSteps() {
        assertEquals(11, NikonPowerZoom.SPEEDS.size)
        assertTrue(NikonPowerZoom.DEFAULT_SPEED in NikonPowerZoom.SPEEDS)
        assertEquals("-5", NikonPowerZoom.speedLabel(-5))
        assertEquals("0", NikonPowerZoom.speedLabel(0))
        assertEquals("+3", NikonPowerZoom.speedLabel(3))
        assertEquals(5, NikonPowerZoom.clampedSpeed(12))
        assertEquals(-5, NikonPowerZoom.clampedSpeed(-12))
        // The shared Swift core's direction selectors (0 is stop).
        assertEquals(listOf(1, 2), PowerZoomDirection.entries.map { it.parameter })
    }

    @Test fun hiResZoomTogglesAndExplainsItsLocks() {
        assertEquals("On", NikonHiResZoom.toggled(null))
        assertEquals("Off", NikonHiResZoom.toggled("On"))
        assertTrue(NikonHiResZoom.isOn("On"))
        assertFalse(NikonHiResZoom.isOn("Off"))
        assertEquals(NikonHiResZoom.RECORDING_REASON, NikonHiResZoom.unavailableReason(isRecording = true))
        assertNull(NikonHiResZoom.unavailableReason(isRecording = false))
        assertTrue(NikonHiResZoom.lockedReason(CameraControl.FOCUS_AREA, "On")!!.contains("AF-area"))
        assertTrue(NikonHiResZoom.lockedReason(CameraControl.ELECTRONIC_VR, "On")!!.contains("electronic VR"))
        assertNull(NikonHiResZoom.lockedReason(CameraControl.FOCUS_AREA, "Off"))
        assertNull(NikonHiResZoom.lockedReason(CameraControl.FOCUS_MODE, "On"))
    }
}
