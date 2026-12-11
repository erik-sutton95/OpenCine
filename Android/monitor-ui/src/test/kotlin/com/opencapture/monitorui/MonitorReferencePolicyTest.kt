package com.opencapture.monitorui

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Issue #466: what a tap on REF does, and the A/B blink's timing. Swift mirror:
 * `MonitorReferencePolicyTests`.
 */
class MonitorReferencePolicyTest {
    @Test
    fun aFirstTapCapturesThenTapsShowOrHideAndAMismatchOpensOptions() {
        fun tap(reference: Boolean, compatible: Boolean, capture: Boolean, saving: Boolean = false) =
            monitorReferenceTapAction(reference, compatible, capture, saving)
        assertEquals(MonitorReferenceTapAction.CAPTURE, tap(false, false, true))
        assertEquals(MonitorReferenceTapAction.OPTIONS, tap(false, false, false))
        assertEquals(MonitorReferenceTapAction.OPTIONS, tap(false, false, true, true))
        assertEquals(MonitorReferenceTapAction.TOGGLE, tap(true, true, true))
        assertEquals(MonitorReferenceTapAction.OPTIONS, tap(true, false, true))
        assertEquals(MonitorReferenceTapAction.OPTIONS, tap(true, true, false))
    }

    @Test
    fun blinkIntervalStaysInTenthsFromATenthToTenSeconds() {
        assertEquals(0.1, MonitorReferenceBlink.MIN)
        assertEquals(10.0, MonitorReferenceBlink.MAX)
        assertEquals(1.0, MonitorReferenceBlink.STANDARD)
        assertEquals(0.1, MonitorReferenceBlink.clamped(0.04))
        assertEquals(2.5, MonitorReferenceBlink.clamped(2.46))
        assertEquals(10.0, MonitorReferenceBlink.clamped(12.0))
        assertEquals(1.0, MonitorReferenceBlink.clamped(Double.NaN))
        assertEquals(10, MonitorReferenceBlink.tenths(1.0))
        assertEquals(2.5, MonitorReferenceBlink.seconds(25))
        assertEquals(0.1, MonitorReferenceBlink.seconds(0))
        assertEquals(10.0, MonitorReferenceBlink.seconds(400))
    }

    @Test
    fun blinkShowsTheReferenceFirstThenTheLivePictureEachForOneInterval() {
        val shown = listOf(0.0, 0.45, 0.55, 1.05, 1.49, 1.51).map { MonitorReferenceBlink.showsReference(it, 0.5) }
        assertEquals(listOf(true, true, false, true, true, false), shown)
        assertTrue(MonitorReferenceBlink.showsReference(2.5, 1.0))
        assertFalse(MonitorReferenceBlink.showsReference(1.5, 1.0))
        assertTrue(MonitorReferenceBlink.showsReference(-1.0, 1.0))
        assertTrue(MonitorReferenceBlink.showsReference(Double.NaN, 1.0))
    }
}
