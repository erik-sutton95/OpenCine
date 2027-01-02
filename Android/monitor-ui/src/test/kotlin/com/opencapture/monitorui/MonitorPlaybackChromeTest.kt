package com.opencapture.monitorui

import org.junit.Test
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue

class MonitorPlaybackChromeTest {
    // These existing consumer forms must compile without binding to the new composable slot.
    private val legacyTrailingSlots = MonitorPlaybackPageSlots { _: Boolean -> }
    private val legacySingleSlot = MonitorPlaybackPageSlots({})
    private val legacyPositionalSlots = MonitorPlaybackPageSlots({}, {}, {}, {})

    @Test fun landscapePreservesEveryTapTargetIncludingFullscreen() {
        for (width in listOf(320, 370, 400, 421, 422, 500, 630, 860)) {
            for (loop in listOf(false, true)) {
                val actions = listOfNotNull("conform", "mute", "loop".takeIf { loop }, "rotate", "fullscreen")
                val measured = actions.size * 44 + (actions.size - 1) * 8
                val layout = playbackFooterPositions(width, 160, measured, 10, portrait = false)
                assertEquals(width < (if (loop) 422 else 370), layout.stacked)
                assertTrue(layout.transportX >= 0 && layout.transportX + 160 <= width)
                if (!layout.stacked) assertTrue(layout.transportX + 170 <= layout.optionsX)
                actions.forEachIndexed { index, label ->
                    val left = layout.optionsX + index * 52
                    assertTrue("$label at $width", left >= 0 && left + 44 <= width)
                }
            }
        }
        assertTrue(playbackFooterPositions(630, 160, 252, 10, portrait = true).stacked)
    }

    @Test fun wideLandscapeCentersTransport() {
        assertEquals(350f, MonitorPlaybackLayout.transportStart(860f), 0.01f)
        assertEquals(350, playbackFooterPositions(860, 160, 252, 10, portrait = false).transportX)
    }
}
