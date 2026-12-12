package com.opencapture.opencine.cameracontrols

import com.opencapture.monitorui.MonitorFieldLayout
import com.opencapture.monitorui.MonitorLayoutPolicy
import com.opencapture.monitorui.MonitorRect
import com.opencapture.monitorui.MonitorScopeChrome
import com.opencapture.monitorui.TeleprompterOverlayLayout
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class TeleprompterDriveLayoutTest {
    @Test fun playbackKeepsItsFrameThroughFocusAndStreamChangesUntilPauseOrRotation() {
        val portrait = MonitorLayoutPolicy.fieldMonitor(440f, 956f)
        fun plate(previous: TeleprompterPlate?, playing: Boolean, layout: MonitorFieldLayout,
            obstacles: List<MonitorRect> = emptyList()) = layout.teleprompterPlate(previous, playing) {
            TeleprompterOverlayLayout.frame(layout, 0f, 0f, 0f, 0f, setOf(MonitorScopeChrome.STATUS,
                MonitorScopeChrome.TOOLS, MonitorScopeChrome.VALUES, MonitorScopeChrome.RECORD), false, obstacles)
        }
        val start = plate(null, true, portrait)
        val notice = MonitorRect(start.frame.maxX - 156f, start.frame.y, 156f, 64f)
        val controls = listOf(portrait.focusReset(false), portrait.aeUnlock(false), notice)
        val reading = plate(start, true, portrait, controls)
        assertEquals(start.frame, reading.frame)
        val paused = plate(reading, false, portrait, controls)
        assertTrue(paused.frame.y >= notice.maxY + 8f || paused.frame.maxX <= notice.x - 8f)

        val landscape = MonitorLayoutPolicy.fieldMonitor(956f, 440f)
        val rotated = plate(reading, true, landscape)
        assertTrue(rotated.frame != start.frame)
        assertTrue(rotated.frame.height > 0f && rotated.frame.maxY <= landscape.viewport.height)
    }

    @Test fun portraitReaderUsesSpaceAboveVisibleControls() {
        val layout = MonitorLayoutPolicy.fieldMonitor(440f, 956f, 62f, 0f, 34f, 0f, valueCount = 7)
        val dock = requireNotNull(layout.teleprompterDriveDock)
        val shown = setOf(MonitorScopeChrome.STATUS, MonitorScopeChrome.TOOLS, MonitorScopeChrome.ASPECT_TOGGLE,
            MonitorScopeChrome.VALUES, MonitorScopeChrome.RECORD)
        for (height in listOf(42f, 280f)) {
            val drive = dock.copy(y = dock.maxY - height, height = height)
            val frame = TeleprompterOverlayLayout.frame(layout, 0f, 62f, 34f, 0f, shown, false, listOf(drive))

            assertTrue(drive.x >= layout.assists.maxX + 8f)
            assertTrue(drive.maxX <= layout.aspectToggle.x - 8f)
            assertTrue(drive.maxY <= layout.values.y - 8f)
            assertEquals(416f, frame.width)
            assertEquals(minOf(layout.assists.y, drive.y) - 8f, frame.maxY)
            assertTrue(frame.height >= if (height == 42f) 490f else 300f)
        }
    }

    @Test fun driveStaysInPlaceInLandscapeOrWithoutSpaceBetweenControls() {
        assertNull(MonitorLayoutPolicy.fieldMonitor(956f, 440f).teleprompterDriveDock)
        assertNull(MonitorLayoutPolicy.fieldMonitor(300f, 720f).teleprompterDriveDock)
    }
}
