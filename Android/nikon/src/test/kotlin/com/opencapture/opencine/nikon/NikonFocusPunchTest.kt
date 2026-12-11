package com.opencapture.opencine.nikon

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class NikonFocusPunchTest {
    @Test fun `a readback other than Off is punched in`() {
        assertTrue(NikonFocusPunch.isPunched("200%"))
        assertTrue(NikonFocusPunch.isPunched(NikonFocusPunch.UNKNOWN_LABEL))
        assertFalse(NikonFocusPunch.isPunched(NikonFocusPunch.OFF_LABEL))
        assertFalse(NikonFocusPunch.isPunched(null))
    }

    @Test fun `punch is a standby tool`() {
        assertNull(NikonFocusPunch.unavailableReason(isRecording = false))
        assertEquals(NikonFocusPunch.RECORDING_REASON, NikonFocusPunch.unavailableReason(isRecording = true))
    }
}
