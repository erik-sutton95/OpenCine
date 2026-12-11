package com.opencapture.opencine.media

import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** #474: the LUT split's draggable divider. Swift twin: `MonitorSplitComparisonTests`. */
class MonitorSplitComparisonTest {
    @Test fun theBoundaryStaysInsideThePicture() {
        assertEquals(0.5, MonitorSplitComparison.clamped(0.5))
        assertEquals(0.05, MonitorSplitComparison.clamped(0.0))
        assertEquals(0.95, MonitorSplitComparison.clamped(1.2))
        assertEquals(0.5, MonitorSplitComparison.clamped(Double.NaN))
    }

    @Test fun theGradedSideFollowsTheDivider() {
        assertTrue(MonitorSplitComparison.isGradedSide(0.5, 0.0, vertical = true, boundary = 0.5))
        assertFalse(MonitorSplitComparison.isGradedSide(0.49, 0.0, vertical = true, boundary = 0.5))
        assertTrue(MonitorSplitComparison.isGradedSide(0.3, 0.0, vertical = true, boundary = 0.25))
        assertFalse(MonitorSplitComparison.isGradedSide(0.9, 0.2, vertical = false, boundary = 0.3))
        assertTrue(MonitorSplitComparison.isGradedSide(0.1, 0.31, vertical = false, boundary = 0.3))
    }

    @Test fun aDragMapsOntoTheBoundary() {
        assertEquals(0.25, MonitorSplitComparison.boundary(150.0, 100.0, 200.0))
        assertEquals(0.05, MonitorSplitComparison.boundary(0.0, 100.0, 200.0))
        assertEquals(0.5, MonitorSplitComparison.boundary(400.0, 100.0, 0.0))
    }

    @Test fun theShaderValueCarriesOnAndWhere() {
        assertEquals(0f, MonitorSplitComparison.shaderValue(false, 0.3))
        assertEquals(0.3f, MonitorSplitComparison.shaderValue(true, 0.3))
        assertEquals(0.05f, MonitorSplitComparison.shaderValue(true, 0.0))
    }

    @Test fun spokenValueNamesTheEdge() {
        assertEquals("25 percent from the left", MonitorSplitComparison.spokenValue(0.25, vertical = true))
        assertEquals("50 percent from the top", MonitorSplitComparison.spokenValue(0.5, vertical = false))
    }
}
