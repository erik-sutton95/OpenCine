package com.opencapture.opencine.cameracontrols

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** Twin of Swift `MonitorFocusPullPanelStateTests`. */
class MonitorFocusPullPanelStateTest {
    private fun state(marks: Int, running: Boolean = false, unavailable: String? = null) =
        MonitorFocusPullPanelState(
            modes = listOf("PULL", "SEQ"), mode = 1,
            marks = List(marks) { MonitorFocusPullPanelState.Mark(it, "2 s") },
            holds = listOf("0.5 s", "1 s", "2 s"), newHold = "2 s", addingPoints = false, running = running,
            status = "", unavailable = unavailable, capacity = 6,
        )

    @Test
    fun `run needs marks, an idle pull and an AF mode`() {
        assertFalse(state(0).canRun)
        assertTrue(state(2).canRun)
        assertFalse(state(2, running = true).canRun)
        assertFalse(state(2, unavailable = "MF").canRun)
    }

    @Test
    fun `marks are editable only while idle`() {
        assertTrue(state(1).editable)
        assertFalse(state(1, running = true).editable)
    }
}
