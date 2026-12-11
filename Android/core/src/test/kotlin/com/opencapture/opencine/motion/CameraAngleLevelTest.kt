package com.opencapture.opencine.motion

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlin.test.fail

/**
 * Issue #467: a camera that reports its own roll and look-up tilt (a body's own virtual horizon) feeds
 * the same world level, bubble and hysteresis as a gimbal attitude. Swift mirror:
 * `CameraAngleLevelTests`.
 */
class CameraAngleLevelTest {
    private fun close(a: Double, b: Double, tolerance: Double = 1e-6) = abs(a - b) <= tolerance

    private fun axisAngle(x: Double, y: Double, z: Double, deg: Double): WorldLevel.Quat {
        val half = Math.toRadians(deg) / 2
        return WorldLevel.Quat(cos(half), x * sin(half), y * sin(half), z * sin(half))
    }

    @Test
    fun anglesGiveTheSameGravityAsTheMatchingAttitude() {
        for ((tilt, roll) in listOf(0.0 to 0.0, 20.0 to 10.0, -35.0 to -25.0, -80.0 to 30.0, 75.0 to -120.0)) {
            val q = axisAngle(1.0, 0.0, 0.0, -roll) * axisAngle(0.0, 0.0, 1.0, -tilt)
            val attitude = WorldLevel.gravity(q)
            val angles = WorldLevel.gravity(rollDeg = roll, tiltDeg = tilt)
            assertTrue(close(attitude.x, angles.x) && close(attitude.y, angles.y) && close(attitude.z, angles.z),
                "$tilt/$roll: $attitude vs $angles")
        }
    }

    @Test
    fun aLevelCameraReadsItsOwnRollAndTilt() {
        val reading = LevelReading()
        reading.ingest(rollDeg = 12.0, tiltDeg = -20.0, now = 0.0)
        val mode = reading.mode(0.0, viewFlip = false) as? LevelMode.Gauges ?: fail("expected gauges")
        assertTrue(close(mode.rollDeg, 12.0) && close(mode.tiltDeg, -20.0))
    }

    @Test
    fun nearPlumbTheBubbleShowsTheLensOffsetInPictureAxes() {
        val down = LevelReading().apply { ingest(rollDeg = 0.0, tiltDeg = -80.0, now = 0.0) }
        val straight = down.mode(0.0, viewFlip = false) as? LevelMode.Bubble ?: fail("expected the bubble")
        assertTrue(close(straight.xDeg, 0.0) && close(straight.yDeg, 10.0))
        val turned = LevelReading().apply { ingest(rollDeg = 90.0, tiltDeg = -80.0, now = 0.0) }
        val bubble = turned.mode(0.0, viewFlip = false) as? LevelMode.Bubble ?: fail("expected the bubble")
        assertTrue(close(bubble.xDeg, -10.0) && close(bubble.yDeg, 0.0))
    }

    @Test
    fun theBubbleEntersAtSixtyFiveAndLeavesBelowSixty() {
        val reading = LevelReading()
        var now = 0.0
        fun hold(tilt: Double): Boolean {
            repeat(40) {
                reading.ingest(rollDeg = 0.0, tiltDeg = tilt, now = now)
                now += 0.1
            }
            return reading.mode(now - 0.1, viewFlip = false) is LevelMode.Bubble
        }
        assertFalse(hold(-63.0))
        assertTrue(hold(-70.0))
        assertTrue(hold(-62.0))
        assertFalse(hold(-58.0))
    }

    @Test
    fun nonFiniteAnglesAreIgnored() {
        val reading = LevelReading()
        reading.ingest(rollDeg = Double.NaN, tiltDeg = 0.0, now = 0.0)
        reading.ingest(rollDeg = 0.0, tiltDeg = Double.POSITIVE_INFINITY, now = 0.0)
        assertEquals(LevelMode.Unavailable, reading.mode(0.0, viewFlip = false))
    }
}
