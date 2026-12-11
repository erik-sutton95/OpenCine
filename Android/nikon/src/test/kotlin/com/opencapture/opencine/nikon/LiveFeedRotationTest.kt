package com.opencapture.opencine.nikon

import com.opencapture.opencine.media.MonitorQuarterTurn
import com.opencapture.opencine.media.MonitorRotationOverride
import kotlin.test.Test
import kotlin.test.assertEquals

/** Pins the display-rotation helper to the shared Swift `PTPLiveViewRotation.displayed`. */
class LiveFeedRotationTest {

    @Test
    fun `auto-rotate off keeps every body orientation as landscape`() {
        for (rotation in LiveFeedRotation.entries) {
            assertEquals(rotation, rotation.displayed(autoRotateEnabled = true))
            assertEquals(LiveFeedRotation.LANDSCAPE, rotation.displayed(autoRotateEnabled = false))
        }
    }

    /** #468: a held override wins over the body's report and the auto-rotate switch; Auto keeps the old behavior. */
    @Test
    fun `a rotation override holds the turn whatever the body reports`() {
        assertEquals(listOf(MonitorQuarterTurn.UPRIGHT, MonitorQuarterTurn.COUNTER_CLOCKWISE, MonitorQuarterTurn.CLOCKWISE,
            MonitorQuarterTurn.UPSIDE_DOWN), LiveFeedRotation.entries.map { it.turn })
        for (rotation in LiveFeedRotation.entries) {
            assertEquals(rotation, LiveFeedRotation.of(rotation.turn))
            assertEquals(MonitorQuarterTurn.of(rotation.displayDegreesClockwise.toDouble()), rotation.turn)
            for (auto in listOf(true, false)) {
                assertEquals(rotation.displayed(auto), rotation.displayed(auto, MonitorRotationOverride.AUTO))
                assertEquals(LiveFeedRotation.UPSIDE_DOWN, rotation.displayed(auto, MonitorRotationOverride.UPSIDE_DOWN))
                assertEquals(LiveFeedRotation.PORTRAIT_GRIP_DOWN, rotation.displayed(auto, MonitorRotationOverride.CLOCKWISE))
                assertEquals(LiveFeedRotation.PORTRAIT_GRIP_UP, rotation.displayed(auto, MonitorRotationOverride.COUNTER_CLOCKWISE))
                assertEquals(LiveFeedRotation.LANDSCAPE, rotation.displayed(auto, MonitorRotationOverride.UPRIGHT))
            }
        }
    }
}
