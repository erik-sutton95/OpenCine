package com.opencapture.opencine.media

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class MonitorPictureTurnTest {
    @Test
    fun `a quarter turn normalizes any angle and steps clockwise`() {
        assertEquals(MonitorQuarterTurn.COUNTER_CLOCKWISE, MonitorQuarterTurn.of(-90.0))
        assertEquals(MonitorQuarterTurn.CLOCKWISE, MonitorQuarterTurn.of(90.0))
        assertEquals(MonitorQuarterTurn.UPSIDE_DOWN, MonitorQuarterTurn.of(540.0))
        assertEquals(MonitorQuarterTurn.UPRIGHT, MonitorQuarterTurn.of(44.0))
        assertEquals(MonitorQuarterTurn.UPRIGHT, MonitorQuarterTurn.of(Double.NaN))
        assertEquals(listOf(MonitorQuarterTurn.CLOCKWISE, MonitorQuarterTurn.UPSIDE_DOWN,
            MonitorQuarterTurn.COUNTER_CLOCKWISE, MonitorQuarterTurn.UPRIGHT), MonitorQuarterTurn.entries.map { it.next })
        assertEquals(listOf("0°", "90°", "180°", "270°"), MonitorQuarterTurn.entries.map { it.label })
    }

    @Test
    fun `a sideways turn swaps the drawn aspect`() {
        assertTrue(MonitorQuarterTurn.CLOCKWISE.isSideways && MonitorQuarterTurn.COUNTER_CLOCKWISE.isSideways)
        assertTrue(!MonitorQuarterTurn.UPRIGHT.isSideways && !MonitorQuarterTurn.UPSIDE_DOWN.isSideways)
        assertEquals(9f / 16f, MonitorQuarterTurn.CLOCKWISE.displayAspect(16f / 9f), 1e-6f)
        assertEquals(16f / 9f, MonitorQuarterTurn.UPSIDE_DOWN.displayAspect(16f / 9f))
        assertEquals(0f, MonitorQuarterTurn.COUNTER_CLOCKWISE.displayAspect(0f))
    }

    /** A pan to the right on screen moves a clockwise-turned picture along its own up axis. */
    @Test
    fun `a screen pan maps into the turned pictures axes`() {
        assertEquals(10f to 4f, MonitorQuarterTurn.UPRIGHT.sourceOffset(10f, 4f))
        assertEquals(4f to -10f, MonitorQuarterTurn.CLOCKWISE.sourceOffset(10f, 4f))
        assertEquals(-10f to -4f, MonitorQuarterTurn.UPSIDE_DOWN.sourceOffset(10f, 4f))
        assertEquals(-4f to 10f, MonitorQuarterTurn.COUNTER_CLOCKWISE.sourceOffset(10f, 4f))
    }

    @Test
    fun `the override holds a turn or follows the camera`() {
        assertEquals(MonitorQuarterTurn.CLOCKWISE, MonitorRotationOverride.AUTO.resolved(MonitorQuarterTurn.CLOCKWISE))
        assertEquals(MonitorQuarterTurn.UPSIDE_DOWN, MonitorRotationOverride.UPSIDE_DOWN.resolved(MonitorQuarterTurn.CLOCKWISE))
        assertEquals(MonitorQuarterTurn.UPRIGHT, MonitorRotationOverride.UPRIGHT.resolved(MonitorQuarterTurn.COUNTER_CLOCKWISE))
        MonitorRotationOverride.entries.forEach { assertEquals(it, MonitorRotationOverride.of(it.turn)) }
    }

    /** The tray chip steps Auto, 0, 90, 180, 270 and back to Auto; the stored values are the Swift twin's. */
    @Test
    fun `the chip steps through every hold back to auto`() {
        assertEquals(listOf(MonitorRotationOverride.UPRIGHT, MonitorRotationOverride.CLOCKWISE,
            MonitorRotationOverride.UPSIDE_DOWN, MonitorRotationOverride.COUNTER_CLOCKWISE, MonitorRotationOverride.AUTO),
            MonitorRotationOverride.entries.map { it.next })
        assertEquals(listOf("AUTO", "0°", "90°", "180°", "270°"), MonitorRotationOverride.entries.map { it.label })
        assertEquals(listOf("auto", "upright", "clockwise", "upsideDown", "counterClockwise"),
            MonitorRotationOverride.entries.map { it.storedValue })
        assertEquals(MonitorRotationOverride.AUTO, MonitorRotationOverride.fromStored("sideways"))
        assertEquals(MonitorRotationOverride.UPSIDE_DOWN, MonitorRotationOverride.fromStored("upsideDown"))
        assertTrue(MonitorRotationOverride.UPSIDE_DOWN.spokenValue.contains("inverted rig"))
    }
}
