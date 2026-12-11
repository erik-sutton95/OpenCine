package com.opencapture.monitorui

import com.opencapture.opencine.media.MonitorRotationOverride
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** #474: the live tray's operator switches. Swift twin: `MonitorLiveSwitchToolTests`. */
class MonitorLiveSwitchToolTest {
    @Test fun theTrayOffersOnlyTheSwitchesTheHostCanKeep() {
        assertEquals(listOf(MonitorLiveSwitchTool.TOUCH_FOCUS, MonitorLiveSwitchTool.ROTATION_LOCK),
            MonitorLiveSwitchTool.offered(touchFocus = true, rotationLock = true))
        assertEquals(listOf(MonitorLiveSwitchTool.ROTATION_LOCK), MonitorLiveSwitchTool.offered(false, true))
        assertEquals(listOf(MonitorLiveSwitchTool.TOUCH_FOCUS), MonitorLiveSwitchTool.offered(true, false))
        assertTrue(MonitorLiveSwitchTool.offered(false, false).isEmpty())
    }

    @Test fun chipIdsStayApartFromTheAssistTools() {
        val assists = listOf("LUT", "PEAK", "FALSE", "ZEBRA", "WAVE", "PARADE", "HISTO", "VECTOR", "LIGHTS",
            "ND", "EV", "AUDIO", "GUIDES", "GRID", "CROSS", "LEVEL", "DE-SQ", "MIRROR", "REF")
        for (tool in MonitorLiveSwitchTool.entries) {
            assertTrue(tool.id !in assists)
            assertEquals(tool, MonitorLiveSwitchTool.fromId(tool.id))
        }
        assertNull(MonitorLiveSwitchTool.fromId("LUT"))
        assertEquals("AF", MonitorLiveSwitchTool.TOUCH_FOCUS.chipLabel)
        assertEquals("ROT", MonitorLiveSwitchTool.ROTATION_LOCK.chipLabel)
        assertEquals("Touch AF", MonitorLiveSwitchTool.TOUCH_FOCUS.title)
        assertEquals("Rotation Lock", MonitorLiveSwitchTool.ROTATION_LOCK.title)
    }

    /** #468: TURN joins after AF and ROT where the app stores the rotation override. */
    @Test fun theTurnChipShowsTheHeldAngle() {
        assertEquals(listOf(MonitorLiveSwitchTool.TOUCH_FOCUS, MonitorLiveSwitchTool.ROTATION_LOCK, MonitorLiveSwitchTool.PICTURE_TURN),
            MonitorLiveSwitchTool.offered(touchFocus = true, rotationLock = true, pictureTurn = true))
        assertEquals(listOf(MonitorLiveSwitchTool.PICTURE_TURN), MonitorLiveSwitchTool.offered(false, false, true))
        assertEquals("Picture Rotation", MonitorLiveSwitchTool.PICTURE_TURN.title)
        assertEquals("monitor.tool.pictureTurn", MonitorLiveSwitchTool.PICTURE_TURN.accessibilityIdentifier)
        assertEquals("TURN", MonitorLiveSwitchTool.turnLabel(MonitorRotationOverride.AUTO))
        assertEquals("180°", MonitorLiveSwitchTool.turnLabel(MonitorRotationOverride.UPSIDE_DOWN))
        assertEquals("270°", MonitorLiveSwitchTool.turnLabel(MonitorRotationOverride.COUNTER_CLOCKWISE))
    }

    @Test fun spokenValueSaysWhatTheSwitchDoes() {
        assertEquals("On, tapping the picture moves focus", MonitorLiveSwitchTool.TOUCH_FOCUS.spokenValue(true))
        assertEquals("Off, the picture ignores focus taps", MonitorLiveSwitchTool.TOUCH_FOCUS.spokenValue(false))
        assertEquals("On, the screen keeps its rotation", MonitorLiveSwitchTool.ROTATION_LOCK.spokenValue(true))
        assertEquals("Off, the screen turns with the device", MonitorLiveSwitchTool.ROTATION_LOCK.spokenValue(false))
    }
}
