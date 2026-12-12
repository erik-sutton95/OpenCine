package com.opencapture.opencine.appkit

import java.nio.ByteBuffer
import kotlin.test.Test
import kotlin.test.assertEquals

class TimelapseYuvTest {
    @Test fun whiteBlackAndGreyLandOnTheLimitedRange() {
        assertEquals(235, TimelapseYuv.luma(255, 255, 255))
        assertEquals(16, TimelapseYuv.luma(0, 0, 0))
        assertEquals(128, TimelapseYuv.blueDifference(128, 128, 128))
        assertEquals(128, TimelapseYuv.redDifference(128, 128, 128))
        assertEquals(240, TimelapseYuv.blueDifference(0, 0, 255))
        assertEquals(240, TimelapseYuv.redDifference(255, 0, 0))
    }

    @Test fun writesThroughStridedAndInterleavedPlanes() {
        // 2x2 white over black rows: one chroma sample, luma per pixel, a padded row stride.
        val argb = intArrayOf(0xFFFFFFFF.toInt(), 0xFFFFFFFF.toInt(), 0xFF000000.toInt(), 0xFF000000.toInt())
        val y = ByteBuffer.allocate(8)
        val chroma = ByteBuffer.allocate(2)
        TimelapseYuv.write(argb, 2, 2, TimelapseYuv.Plane(y, 4, 1),
            TimelapseYuv.Plane(chroma, 2, 2), TimelapseYuv.Plane(chroma.duplicate().apply { position(1) }.slice(), 2, 2))
        assertEquals(listOf(235, 235, 0, 0, 16, 16), (0 until 6).map { y.get(it).toInt() and 0xFF })
        assertEquals(listOf(128, 128), (0 until 2).map { chroma.get(it).toInt() and 0xFF })
    }
}
