package com.opencapture.monitorui

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class MonitorFocusAccessoryLayoutTest {
    private val metrics = LiveChromeMetrics.FOCUS_ACCESSORY

    /** A stored centre is a canvas fraction, so its round trip may differ in the last bits. */
    private fun assertSame(expected: MonitorRect, actual: MonitorRect) {
        assertEquals(expected.x, actual.x, 0.01f)
        assertEquals(expected.y, actual.y, 0.01f)
        assertEquals(expected.width, actual.width)
        assertEquals(expected.height, actual.height)
    }

    @Test fun accessoryClearsPictureEdgesReadoutsAndSystemRail() {
        for ((width, height) in listOf(667f to 375f, 852f to 393f, 956f to 440f,
            393f to 852f, 1194f to 834f)) {
            val leading = if (width > height) 59f else 0f
            val layout = MonitorLayoutPolicy.fieldMonitor(width, height,
                safeTop = if (width < height) 59f else 0f, safeLeading = leading, safeBottom = 34f)
            for (expanded in listOf(true, false)) {
                val placement = MonitorFocusAccessoryLayout.resolve(layout, leading, 0f, 34f, expanded)
                val frame = placement.frame
                assertTrue(frame.width <= metrics.width)
                assertTrue(frame.x >= layout.picture.x + metrics.inset)
                if (layout.portrait && expanded) {
                    assertTrue(!placement.compact)
                    assertTrue(frame.height >= 300f)
                    assertTrue(frame.y >= layout.status.maxY + metrics.topGap)
                } else {
                    assertTrue(frame.y >= layout.picture.y + metrics.topGap)
                    assertTrue(frame.maxY <= layout.picture.maxY - metrics.inset)
                }
                assertTrue(frame.maxY <= height - 34f - metrics.inset)
                assertTrue(frame.maxX <= layout.picture.maxX - metrics.inset)
                assertTrue(frame.maxY <= layout.values.y - metrics.inset || layout.values.height == 0f)
                if (!layout.portrait) assertTrue(frame.maxX <= layout.settings.x - metrics.inset)
                if (!expanded) assertTrue(placement.compact)
                // Nothing stored rests it in the top trailing corner of its bounds.
                assertTrue(frame.maxX == placement.bounds.maxX && frame.y == placement.bounds.y)
            }
        }
    }

    @Test fun draggedPanelClampsStoresOnTheCanvasAndScopesAvoidIt() {
        val layout = MonitorLayoutPolicy.fieldMonitor(956f, 440f)
        val original = MonitorFocusAccessoryLayout.resolve(layout, 0f, 0f, 0f, false)
        val far = MonitorScopePoint(-10_000f, -10_000f)
        // A drag preview never leaves the bounds, and what it stores is the centre it showed.
        assertEquals(original.bounds.x, original.frame(far).x)
        val stored = original.stored(far)
        val left = MonitorFocusAccessoryLayout.resolve(layout, 0f, 0f, 0f, false, stored)
        assertSame(original.frame(far), left.frame)
        assertEquals(layout.picture.x + metrics.inset, left.frame.x, 0.01f)
        assertTrue(left.frame.y >= layout.status.maxY + metrics.topGap)
        assertEquals((left.frame.midX / layout.viewport.width).toDouble(), stored.xFraction, 1e-6)
        assertTrue(!left.portrait)
        val right = MonitorFocusAccessoryLayout.resolve(layout, 0f, 0f, 0f, false,
            left.stored(MonitorScopePoint(10_000f, 10_000f)))
        assertEquals(original.frame.maxX, right.frame.maxX, 0.01f)
        assertTrue(right.frame.maxY <= layout.values.y - metrics.inset)
        for (accessory in listOf(left, original)) {
            val frame = accessory.frame
            val center = MonitorScopeChromeAvoidance.resolve(
                MonitorScopePoint(frame.midX, frame.midY), 100f, 60f, 0f,
                listOf(MonitorScopeRect(frame.x, frame.y, frame.width, frame.height)), 8f,
            ) { MonitorScopePoint(it.x.coerceIn(50f, 906f), it.y.coerceIn(30f, 410f)) }
            assertTrue(center.x + 50f <= frame.x - 8f || center.x - 50f >= frame.maxX + 8f ||
                center.y + 30f <= frame.y - 8f || center.y - 30f >= frame.maxY + 8f)
        }
    }

    @Test fun expandingCollapsingAndRotatingFitTheStoredCentre() {
        val stored = MonitorScopeStoredCenter(0.4, 0.5)
        for ((width, height) in listOf(956f to 440f, 393f to 852f)) {
            val layout = MonitorLayoutPolicy.fieldMonitor(width, height)
            for (expanded in listOf(true, false)) {
                val placement = MonitorFocusAccessoryLayout.resolve(layout, 0f, 0f, 0f, expanded, stored)
                assertEquals(height > width, placement.portrait)
                // The stored centre on this canvas, fitted into the current bounds.
                val wanted = MonitorScopePoint(width * stored.xFraction.toFloat(), height * stored.yFraction.toFloat())
                assertSame(placement.frame(wanted), placement.frame)
            }
        }
    }
}
