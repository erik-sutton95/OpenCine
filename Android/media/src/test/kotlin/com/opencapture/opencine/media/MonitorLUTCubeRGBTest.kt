package com.opencapture.opencine.media

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals

class MonitorLUTCubeRGBTest {
    @Test fun toRGBIsTheInverseOfFromRGBAtEightBitPrecision() {
        val size = 3
        val rgb = FloatArray(size * size * size * 3) { (it % 256) / 255f }
        val cube = MonitorLUTCube.fromRGB(size, rgb)
        assertContentEquals(rgb, cube.toRGB())
        assertContentEquals(cube.rgba, MonitorLUTCube.fromRGB(size, cube.toRGB()).rgba)
    }

    @Test fun toRGBIsRedFastest() {
        val size = 2
        val rgba = ByteArray(size * size * size * 4) { 0 }
        // Lattice (r=1, g=0, b=1) sits at dst = (g·n² + b·n + r)·4 = 12.
        rgba[12] = 255.toByte()
        val rgb = MonitorLUTCube(size, rgba).toRGB()
        // Red-fastest index (r + g·n + b·n²)·3 = 15.
        assertEquals(1f, rgb[15])
        assertEquals(1f, rgb.sum())
    }
}
